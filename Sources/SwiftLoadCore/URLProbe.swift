import Foundation

public struct URLProbe: Sendable, Hashable {
    public var finalURL: URL
    public var totalBytes: Int64?
    public var supportsRanges: Bool
    public var suggestedFileName: String
    public var contentType: String?

    public init(finalURL: URL, totalBytes: Int64?, supportsRanges: Bool, suggestedFileName: String, contentType: String?) {
        self.finalURL = finalURL
        self.totalBytes = totalBytes
        self.supportsRanges = supportsRanges
        self.suggestedFileName = suggestedFileName
        self.contentType = contentType
    }
}

public enum URLProber {
    public static func probe(url: URL, headers: [String: String] = [:], proxy: ProxySettings? = nil, userAgent: String = NetworkClientIdentity.defaultUserAgent) async throws -> URLProbe {
        let effectiveUserAgent = NetworkClientIdentity.effectiveUserAgent(userAgent)
        if let headProbe = try await probeHEAD(url: url, headers: headers, proxy: proxy, userAgent: effectiveUserAgent) {
            return headProbe
        }
        return try await probeRangeGET(url: url, headers: headers, proxy: proxy, userAgent: effectiveUserAgent)
    }

    private static func session(proxy: ProxySettings?) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        ProxySupport.apply(proxy, to: configuration)
        return URLSession(configuration: configuration)
    }

    private static func baseRequest(url: URL, headers: [String: String], userAgent: String) -> URLRequest {
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        request.setValue(NetworkClientIdentity.effectiveUserAgent(userAgent), forHTTPHeaderField: "User-Agent")
        for (key, value) in HTTPHeaderSupport.sanitizedHeaders(headers) {
            request.setValue(value, forHTTPHeaderField: key)
        }
        return request
    }

    private static func probeHEAD(url: URL, headers: [String: String], proxy: ProxySettings?, userAgent: String) async throws -> URLProbe? {
        var request = baseRequest(url: url, headers: headers, userAgent: userAgent)
        request.httpMethod = "HEAD"
        do {
            let (_, response) = try await session(proxy: proxy).data(for: request)
            guard let http = response as? HTTPURLResponse, (200...399).contains(http.statusCode) else { return nil }
            let contentDisposition = http.value(forHTTPHeaderField: "Content-Disposition")
            let contentType = http.value(forHTTPHeaderField: "Content-Type")
            let length = positiveLength(http.value(forHTTPHeaderField: "Content-Length")) ?? (response.expectedContentLength > 0 ? response.expectedContentLength : nil)
            var acceptsRanges = (http.value(forHTTPHeaderField: "Accept-Ranges") ?? "").lowercased().contains("bytes")
            if acceptsRanges {
                var validationRequest = baseRequest(url: http.url ?? url, headers: headers, userAgent: userAgent)
                validationRequest.httpMethod = "GET"
                validationRequest.setValue("bytes=0-0", forHTTPHeaderField: "Range")
                if let validationResponse = try? await HeaderOnlyProbe.response(for: validationRequest, proxy: proxy),
                   let validationHTTP = validationResponse as? HTTPURLResponse {
                    acceptsRanges = validationHTTP.statusCode == 206
                } else {
                    acceptsRanges = false
                }
            }
            return URLProbe(
                finalURL: http.url ?? url,
                totalBytes: length,
                supportsRanges: acceptsRanges,
                suggestedFileName: URLHelpers.fileName(from: http.url ?? url, contentDisposition: contentDisposition),
                contentType: contentType
            )
        } catch {
            return nil
        }
    }

    private static func probeRangeGET(url: URL, headers: [String: String], proxy: ProxySettings?, userAgent: String) async throws -> URLProbe {
        var request = baseRequest(url: url, headers: headers, userAgent: userAgent)
        request.httpMethod = "GET"
        request.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        let response = try await HeaderOnlyProbe.response(for: request, proxy: proxy)
        guard let http = response as? HTTPURLResponse else { throw DownloadManagerError.invalidResponse }
        guard (200...399).contains(http.statusCode) else {
            throw NSError(domain: "SwiftLoad.HTTP", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: "HTTP \(http.statusCode)"])
        }

        let contentDisposition = http.value(forHTTPHeaderField: "Content-Disposition")
        let contentType = http.value(forHTTPHeaderField: "Content-Type")
        var total = positiveLength(http.value(forHTTPHeaderField: "Content-Length"))
        var ranges = (http.value(forHTTPHeaderField: "Accept-Ranges") ?? "").lowercased().contains("bytes")

        if http.statusCode == 206, let contentRange = http.value(forHTTPHeaderField: "Content-Range") {
            ranges = true
            if let parsedTotal = parseContentRangeTotal(contentRange) {
                total = parsedTotal
            }
        }

        return URLProbe(
            finalURL: http.url ?? url,
            totalBytes: total,
            supportsRanges: ranges,
            suggestedFileName: URLHelpers.fileName(from: http.url ?? url, contentDisposition: contentDisposition),
            contentType: contentType
        )
    }

    private static func positiveLength(_ string: String?) -> Int64? {
        guard let string, let value = Int64(string.trimmingCharacters(in: .whitespacesAndNewlines)), value > 0 else { return nil }
        return value
    }

    public static func parseContentRangeTotal(_ value: String) -> Int64? {
        guard let slash = value.lastIndex(of: "/") else { return nil }
        let suffix = value[slash...].dropFirst()
        return Int64(suffix)
    }
}

private final class HeaderOnlyProbe: NSObject, URLSessionDataDelegate {
    private var continuation: CheckedContinuation<URLResponse, Error>?
    private var session: URLSession?

    static func response(for request: URLRequest, proxy: ProxySettings? = nil) async throws -> URLResponse {
        let probe = HeaderOnlyProbe()
        return try await probe.response(for: request, proxy: proxy)
    }

    private func response(for request: URLRequest, proxy: ProxySettings?) async throws -> URLResponse {
        try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 30
            ProxySupport.apply(proxy, to: configuration)
            let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
            self.session = session
            session.dataTask(with: request).resume()
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        completionHandler(.cancel)
        finish(.success(response))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error, continuation != nil {
            finish(.failure(error))
        } else if continuation != nil {
            finish(.failure(DownloadManagerError.invalidResponse))
        }
    }

    private func finish(_ result: Result<URLResponse, Error>) {
        guard let continuation else { return }
        self.continuation = nil
        session?.invalidateAndCancel()
        session = nil
        switch result {
        case .success(let response): continuation.resume(returning: response)
        case .failure(let error): continuation.resume(throwing: error)
        }
    }
}
