import Foundation
import Network
import UniformTypeIdentifiers

public final class MediaFileRegistry: @unchecked Sendable {
    private let lock = NSLock()
    private var files: [UUID: URL] = [:]

    public init() {}

    public func set(_ url: URL, for id: UUID) {
        lock.lock()
        files[id] = url
        lock.unlock()
    }

    public func url(for id: UUID) -> URL? {
        lock.lock()
        defer { lock.unlock() }
        return files[id]
    }

    public func remove(_ id: UUID) {
        lock.lock()
        files.removeValue(forKey: id)
        lock.unlock()
    }
}

public final class MediaStreamingServer: @unchecked Sendable {
    public typealias FileResolver = @Sendable (UUID) -> URL?

    private let queue = DispatchQueue(label: "SwiftLoad.MediaStreaming")
    private var listener: NWListener?
    private let fileResolver: FileResolver
    private(set) public var port: Int?

    public init(fileResolver: @escaping FileResolver) {
        self.fileResolver = fileResolver
    }

    public func start(port: UInt16) throws {
        stop()
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        let endpointPort = NWEndpoint.Port(rawValue: port) ?? .any
        let listener = try NWListener(using: parameters, on: endpointPort)
        listener.newConnectionHandler = { [weak self] connection in
            self?.handle(connection: connection)
        }
        listener.start(queue: queue)
        self.listener = listener
        self.port = Int(endpointPort.rawValue)
    }

    public func stop() {
        listener?.cancel()
        listener = nil
    }

    public func streamingURL(for id: UUID) -> URL? {
        guard let port else { return nil }
        return URL(string: "http://127.0.0.1:\(port)/stream/\(id.uuidString)")
    }

    private func handle(connection: NWConnection) {
        connection.start(queue: queue)
        receiveRequest(on: connection, buffer: Data())
    }

    private func receiveRequest(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { connection.cancel(); return }
            var buffer = buffer
            if let data { buffer.append(data) }
            if let request = self.parseHTTPRequest(buffer) {
                self.respond(to: request, connection: connection)
            } else if isComplete || error != nil || buffer.count > 64 * 1024 {
                self.sendSimpleResponse(connection: connection, status: 400, body: Data())
            } else {
                self.receiveRequest(on: connection, buffer: buffer)
            }
        }
    }

    private struct HTTPRequest {
        var method: String
        var path: String
        var headers: [String: String]
    }

    private func parseHTTPRequest(_ data: Data) -> HTTPRequest? {
        guard let headerRange = data.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let headerData = data[..<headerRange.lowerBound]
        guard let headerText = String(data: headerData, encoding: .utf8) else { return nil }
        var lines = headerText.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return nil }
        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else { return nil }
        lines.removeFirst()
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[String(line[..<colon]).lowercased()] = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
        }
        return HTTPRequest(method: String(parts[0]).uppercased(), path: String(parts[1]), headers: headers)
    }

    private func respond(to request: HTTPRequest, connection: NWConnection) {
        guard request.method == "GET" || request.method == "HEAD" else {
            sendSimpleResponse(connection: connection, status: 405, body: Data())
            return
        }
        let components = request.path.split(separator: "/").map(String.init)
        guard components.count == 2,
              components[0] == "stream",
              let id = UUID(uuidString: components[1]),
              let fileURL = fileResolver(id),
              FileManager.default.fileExists(atPath: fileURL.path) else {
            sendSimpleResponse(connection: connection, status: 404, body: Data("not found".utf8))
            return
        }

        let fileSize = Int64((try? FileManager.default.attributesOfItem(atPath: fileURL.path)[.size] as? NSNumber)?.int64Value ?? 0)
        var start: Int64 = 0
        var end = max(-1, fileSize - 1)
        var partial = false
        var invalidRange = false

        if let range = request.headers["range"], range.hasPrefix("bytes=") {
            let spec = String(range.dropFirst("bytes=".count)).split(separator: ",").first.map(String.init) ?? ""
            let bounds = spec.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
            var parsedRange = false
            if bounds.count == 2 {
                if bounds[0].isEmpty {
                    if let suffixLength = Int64(bounds[1]), suffixLength > 0 {
                        start = max(0, fileSize - suffixLength)
                        end = max(-1, fileSize - 1)
                        partial = true
                        parsedRange = true
                    }
                } else if let requestedStart = Int64(bounds[0]) {
                    start = requestedStart
                    if bounds[1].isEmpty {
                        parsedRange = true
                    } else if let requestedEnd = Int64(bounds[1]) {
                        end = min(requestedEnd, max(-1, fileSize - 1))
                        parsedRange = true
                    }
                    partial = parsedRange
                }
            }
            if !parsedRange || fileSize == 0 || start < 0 || start >= fileSize || end < start {
                invalidRange = true
            }
        }

        if invalidRange {
            var headers = baseHeaders(contentType: mimeType(for: fileURL), contentLength: 0)
            headers["Content-Range"] = "bytes */\(fileSize)"
            sendHeaders(connection: connection, status: 416, headers: headers) {
                connection.cancel()
            }
            return
        }

        let length = fileSize == 0 ? 0 : max(0, end - start + 1)
        var headers = baseHeaders(contentType: mimeType(for: fileURL), contentLength: length)
        if partial {
            headers["Content-Range"] = "bytes \(start)-\(max(start, end))/\(fileSize)"
        }
        let bodyStart = start
        sendHeaders(connection: connection, status: partial ? 206 : 200, headers: headers) { [weak self] in
            guard let self else { connection.cancel(); return }
            if request.method == "HEAD" || length == 0 {
                connection.cancel()
                return
            }
            do {
                let handle = try FileHandle(forReadingFrom: fileURL)
                try handle.seek(toOffset: UInt64(bodyStart))
                self.sendBody(connection: connection, handle: handle, remaining: length)
            } catch {
                connection.cancel()
            }
        }
    }

    private func baseHeaders(contentType: String, contentLength: Int64) -> [String: String] {
        [
            "Content-Type": contentType,
            "Content-Length": "\(contentLength)",
            "Accept-Ranges": "bytes",
            "Cache-Control": "no-cache",
            "Connection": "close"
        ]
    }

    private func mimeType(for url: URL) -> String {
        if let type = UTType(filenameExtension: url.pathExtension.lowercased()),
           let mime = type.preferredMIMEType {
            return mime
        }
        return "application/octet-stream"
    }

    private func statusReason(_ status: Int) -> String {
        switch status {
        case 200: return "OK"
        case 206: return "Partial Content"
        case 400: return "Bad Request"
        case 404: return "Not Found"
        case 405: return "Method Not Allowed"
        case 416: return "Range Not Satisfiable"
        default: return "Internal Server Error"
        }
    }

    private func sendSimpleResponse(connection: NWConnection, status: Int, body: Data) {
        let headers = [
            "Content-Type": "text/plain; charset=utf-8",
            "Content-Length": "\(body.count)",
            "Connection": "close"
        ]
        sendHeaders(connection: connection, status: status, headers: headers, extraBody: body) {
            connection.cancel()
        }
    }

    private func sendHeaders(connection: NWConnection, status: Int, headers: [String: String], extraBody: Data = Data(), completion: @escaping @Sendable () -> Void) {
        var response = "HTTP/1.1 \(status) \(statusReason(status))\r\n"
        for (name, value) in headers.sorted(by: { $0.key < $1.key }) {
            response += "\(name): \(value)\r\n"
        }
        response += "\r\n"
        var data = Data(response.utf8)
        data.append(extraBody)
        connection.send(content: data, completion: .contentProcessed { _ in
            completion()
        })
    }

    private func sendBody(connection: NWConnection, handle: FileHandle, remaining: Int64) {
        guard remaining > 0 else {
            try? handle.close()
            connection.cancel()
            return
        }
        let chunkLength = Int(min(256 * 1024, remaining))
        let data = handle.readData(ofLength: chunkLength)
        guard !data.isEmpty else {
            try? handle.close()
            connection.cancel()
            return
        }
        connection.send(content: data, completion: .contentProcessed { [weak self] error in
            guard error == nil, let self else {
                try? handle.close()
                connection.cancel()
                return
            }
            self.sendBody(connection: connection, handle: handle, remaining: remaining - Int64(data.count))
        })
    }
}
