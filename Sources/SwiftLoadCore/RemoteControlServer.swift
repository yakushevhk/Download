import Foundation
import Network

public struct RemoteDownloadOptions: Sendable {
    public var url: String
    public var referrer: String?
    public var fileName: String?
    public var category: String?
    public var parts: Int?
    public var checksumSHA256: String?
    public var speedLimitBytesPerSecond: Int64?
    public var headers: [String: String]

    public init(url: String, referrer: String? = nil, fileName: String? = nil, category: String? = nil, parts: Int? = nil, checksumSHA256: String? = nil, speedLimitBytesPerSecond: Int64? = nil, headers: [String: String] = [:]) {
        self.url = url
        self.referrer = referrer
        self.fileName = fileName
        self.category = category
        self.parts = parts
        self.checksumSHA256 = checksumSHA256
        self.speedLimitBytesPerSecond = speedLimitBytesPerSecond
        self.headers = headers
    }
}

public enum RemoteControlServerError: LocalizedError {
    case listenerDidNotStart(String)

    public var errorDescription: String? {
        switch self {
        case .listenerDidNotStart(let message): return "Локальный API не запустился: \(message)"
        }
    }
}

public final class RemoteControlServer: @unchecked Sendable {
    public typealias AddDownloadHandler = @Sendable (RemoteDownloadOptions) async throws -> UUID
    public typealias ListDownloadsHandler = @Sendable () async throws -> String
    public typealias DownloadActionHandler = @Sendable (UUID, String) async throws -> Void
    public typealias StatisticsHandler = @Sendable () async throws -> String
    public typealias DiagnosticsHandler = @Sendable () async throws -> String
    public typealias StreamURLHandler = @Sendable (UUID) async throws -> URL?

    private let queue = DispatchQueue(label: "SwiftLoad.RemoteControl")
    private var listener: NWListener?
    private let addDownload: AddDownloadHandler
    private let listDownloads: ListDownloadsHandler?
    private let performAction: DownloadActionHandler?
    private let getStatistics: StatisticsHandler?
    private let getDiagnostics: DiagnosticsHandler?
    private let getStreamURL: StreamURLHandler?
    private(set) public var port: Int?

    public init(
        addDownload: @escaping AddDownloadHandler,
        listDownloads: ListDownloadsHandler? = nil,
        performAction: DownloadActionHandler? = nil,
        getStatistics: StatisticsHandler? = nil,
        getDiagnostics: DiagnosticsHandler? = nil,
        getStreamURL: StreamURLHandler? = nil
    ) {
        self.addDownload = addDownload
        self.listDownloads = listDownloads
        self.performAction = performAction
        self.getStatistics = getStatistics
        self.getDiagnostics = getDiagnostics
        self.getStreamURL = getStreamURL
    }

    public func start(port: UInt16) throws {
        stop()
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        let listener = try NWListener(using: parameters, on: NWEndpoint.Port(rawValue: port) ?? .any)
        listener.newConnectionHandler = { [weak self] connection in
            self?.handle(connection: connection)
        }

        let readiness = DispatchSemaphore(value: 0)
        var startupError: Error?
        var didSignal = false
        listener.stateUpdateHandler = { state in
            guard !didSignal else { return }
            switch state {
            case .ready:
                didSignal = true
                readiness.signal()
            case .failed(let error):
                startupError = error
                didSignal = true
                readiness.signal()
            case .cancelled:
                startupError = RemoteControlServerError.listenerDidNotStart("listener cancelled")
                didSignal = true
                readiness.signal()
            default:
                break
            }
        }
        listener.start(queue: queue)
        guard readiness.wait(timeout: .now() + 3) != .timedOut else {
            listener.cancel()
            throw RemoteControlServerError.listenerDidNotStart("timeout")
        }
        if let startupError {
            listener.cancel()
            throw RemoteControlServerError.listenerDidNotStart(startupError.localizedDescription)
        }
        self.listener = listener
        self.port = Int(port)
    }

    public func stop() {
        listener?.cancel()
        listener = nil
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
                Task {
                    await self.respond(to: request, connection: connection)
                }
            } else if isComplete || error != nil || buffer.count > 64 * 1024 {
                self.send(connection: connection, status: 400, body: "{\"error\":\"bad request\"}")
            } else {
                self.receiveRequest(on: connection, buffer: buffer)
            }
        }
    }

    private struct HTTPRequest {
        var method: String
        var path: String
        var headers: [String: String]
        var body: Data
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
        let contentLength = max(0, Int(headers["content-length"] ?? "0") ?? 0)
        let bodyStart = headerRange.upperBound
        guard contentLength <= data.count - bodyStart else { return nil }
        let bodyEnd = bodyStart + contentLength
        let target = String(parts[1])
        let path = target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? target
        return HTTPRequest(
            method: String(parts[0]).uppercased(),
            path: path,
            headers: headers,
            body: data.subdata(in: bodyStart..<bodyEnd)
        )
    }

    private func respond(to request: HTTPRequest, connection: NWConnection) async {
        if request.method == "GET", request.path == "/ping" {
            send(connection: connection, status: 200, body: "{\"ok\":true,\"service\":\"SwiftLoad\"}")
            return
        }

        if request.method == "OPTIONS", request.path.hasPrefix("/downloads") {
            send(connection: connection, status: 200, body: "{\"ok\":true}")
            return
        }

        if isProtectedPath(request.path), request.headers["x-swiftload-client"] != "swiftload-macos" {
            send(connection: connection, status: 403, body: "{\"error\":\"missing SwiftLoad client header\"}")
            return
        }

        if request.method == "GET", request.path == "/stats", let getStatistics {
            do {
                send(connection: connection, status: 200, body: try await getStatistics())
            } catch {
                send(connection: connection, status: 500, body: "{\"error\":\"\(escapeJSON(error.localizedDescription))\"}")
            }
            return
        }

        if request.method == "GET", request.path == "/diagnostics", let getDiagnostics {
            do {
                send(connection: connection, status: 200, body: try await getDiagnostics())
            } catch {
                send(connection: connection, status: 500, body: "{\"error\":\"\(escapeJSON(error.localizedDescription))\"}")
            }
            return
        }

        if request.method == "GET", request.path == "/downloads", let listDownloads {
            do {
                send(connection: connection, status: 200, body: try await listDownloads())
            } catch {
                send(connection: connection, status: 500, body: "{\"error\":\"\(escapeJSON(error.localizedDescription))\"}")
            }
            return
        }

        let actionParts = request.path.split(separator: "/").map(String.init)
        if request.method == "GET",
           actionParts.count == 3,
           actionParts[0] == "downloads",
           actionParts[2] == "stream",
           let id = UUID(uuidString: actionParts[1]),
           let getStreamURL {
            do {
                guard let url = try await getStreamURL(id) else {
                    send(connection: connection, status: 404, body: "{\"error\":\"stream is not ready\"}")
                    return
                }
                send(connection: connection, status: 200, body: "{\"ok\":true,\"url\":\"\(escapeJSON(url.absoluteString))\"}")
            } catch {
                send(connection: connection, status: 500, body: "{\"error\":\"\(escapeJSON(error.localizedDescription))\"}")
            }
            return
        }

        if request.method == "POST",
           actionParts.count == 3,
           actionParts[0] == "downloads",
           let id = UUID(uuidString: actionParts[1]),
           let performAction {
            do {
                try await performAction(id, actionParts[2])
                send(connection: connection, status: 200, body: "{\"ok\":true}")
            } catch {
                send(connection: connection, status: 500, body: "{\"error\":\"\(escapeJSON(error.localizedDescription))\"}")
            }
            return
        }

        guard request.method == "POST", request.path == "/downloads" else {
            send(connection: connection, status: 404, body: "{\"error\":\"not found\"}")
            return
        }

        guard let object = try? JSONSerialization.jsonObject(with: request.body) as? [String: Any],
              let url = object["url"] as? String,
              URLHelpers.isDownloadableURL(url) else {
            send(connection: connection, status: 400, body: "{\"error\":\"valid url is required\"}")
            return
        }

        do {
            let options = RemoteDownloadOptions(
                url: url,
                referrer: object["referrer"] as? String,
                fileName: object["fileName"] as? String,
                category: object["category"] as? String,
                parts: object["parts"] as? Int,
                checksumSHA256: object["checksumSHA256"] as? String,
                speedLimitBytesPerSecond: (object["speedLimitBytesPerSecond"] as? NSNumber)?.int64Value ?? (object["speedLimitBytesPerSecond"] as? Int64),
                headers: (object["headers"] as? [String: String]) ?? [:]
            )
            let id = try await addDownload(options)
            send(connection: connection, status: 200, body: "{\"ok\":true,\"id\":\"\(id.uuidString)\"}")
        } catch {
            send(connection: connection, status: 500, body: "{\"error\":\"\(escapeJSON(error.localizedDescription))\"}")
        }
    }

    private func isProtectedPath(_ path: String) -> Bool {
        path == "/downloads" || path.hasPrefix("/downloads/") || path == "/stats" || path == "/diagnostics"
    }

    private func escapeJSON(_ string: String) -> String {
        guard let data = try? JSONEncoder().encode(string),
              let encoded = String(data: data, encoding: .utf8),
              encoded.count >= 2 else {
            return string.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        }
        return String(encoded.dropFirst().dropLast())
    }

    private func send(connection: NWConnection, status: Int, body: String) {
        let reason: String
        switch status {
        case 200: reason = "OK"
        case 400: reason = "Bad Request"
        case 403: reason = "Forbidden"
        case 404: reason = "Not Found"
        default: reason = "Internal Server Error"
        }
        let response = "HTTP/1.1 \(status) \(reason)\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
        connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in
            connection.cancel()
        })
    }
}
