import Foundation

public final class SegmentDownloader: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    public typealias ProgressHandler = (Int64) -> Void
    public typealias CompletionHandler = (Result<SegmentProgress, Error>) -> Void

    private let lock = NSRecursiveLock()
    private var session: URLSession?
    private var task: URLSessionDataTask?
    private var output: FileHandle?
    private var segment: SegmentProgress
    private let url: URL
    private let headers: [String: String]
    private let limiter: BandwidthLimiter
    private let proxy: ProxySettings?
    private let userAgent: String
    private let progressHandler: ProgressHandler
    private let completionHandler: CompletionHandler
    private var didFinish = false
    private var cancelledByUser = false
    private var responseAccepted = false

    public init(
        segment: SegmentProgress,
        url: URL,
        headers: [String: String] = [:],
        limiter: BandwidthLimiter,
        proxy: ProxySettings? = nil,
        userAgent: String = NetworkClientIdentity.defaultUserAgent,
        progressHandler: @escaping ProgressHandler,
        completionHandler: @escaping CompletionHandler
    ) {
        self.segment = segment
        self.url = url
        self.headers = HTTPHeaderSupport.sanitizedHeaders(headers)
        self.limiter = limiter
        self.proxy = proxy
        self.userAgent = NetworkClientIdentity.effectiveUserAgent(userAgent)
        self.progressHandler = progressHandler
        self.completionHandler = completionHandler
        super.init()
    }

    public var currentSegment: SegmentProgress {
        lock.lock()
        defer { lock.unlock() }
        return segment
    }

    public func start() {
        lock.lock()
        guard !didFinish, task == nil else {
            lock.unlock()
            return
        }
        lock.unlock()

        do {
            try prepareFile()
            var request = URLRequest(url: url)
            request.timeoutInterval = 60
            request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
            request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
            for (key, value) in headers {
                request.setValue(value, forHTTPHeaderField: key)
            }

            let rangeHeader = makeRangeHeader()
            if let rangeHeader {
                request.setValue(rangeHeader, forHTTPHeaderField: "Range")
            }

            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForResource = 60 * 60 * 4
            configuration.timeoutIntervalForRequest = 60
            configuration.httpMaximumConnectionsPerHost = 8
            configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
            configuration.urlCache = nil
            ProxySupport.apply(proxy, to: configuration)
            let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
            let task = session.dataTask(with: request)

            lock.lock()
            self.session = session
            self.task = task
            lock.unlock()
            task.resume()
        } catch {
            finish(with: .failure(error))
        }
    }

    public func pause() {
        lock.lock()
        cancelledByUser = true
        let task = self.task
        lock.unlock()
        task?.cancel()
    }

    private func prepareFile() throws {
        let directory = temporaryDirectory(for: segment)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fileURL = directory.appendingPathComponent(segment.fileName)

        if !FileManager.default.fileExists(atPath: fileURL.path) {
            FileManager.default.createFile(atPath: fileURL.path, contents: nil)
        }

        var actualSize = Int64((try FileManager.default.attributesOfItem(atPath: fileURL.path)[.size] as? NSNumber)?.int64Value ?? 0)
        let expectedBytes = segment.expectedBytes
        let trustedSize = min(max(0, segment.downloaded), expectedBytes ?? Int64.max)
        if actualSize > trustedSize {
            let trimmingHandle = try FileHandle(forWritingTo: fileURL)
            try trimmingHandle.truncate(atOffset: UInt64(max(0, trustedSize)))
            try trimmingHandle.close()
            actualSize = trustedSize
        }
        lock.lock()
        segment.downloaded = max(0, actualSize)
        lock.unlock()

        let handle = try FileHandle(forWritingTo: fileURL)
        try handle.seek(toOffset: UInt64(max(0, segment.downloaded)))
        lock.lock()
        output = handle
        lock.unlock()
    }

    private func temporaryDirectory(for segment: SegmentProgress) -> URL {
        // The file name embeds the download UUID, so the parent directory is already unique.
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
            .appendingPathComponent("SwiftLoad", isDirectory: true)
            .appendingPathComponent("Segments", isDirectory: true)
        return base
    }

    public static func segmentFileURL(for segment: SegmentProgress) -> URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
            .appendingPathComponent("SwiftLoad", isDirectory: true)
            .appendingPathComponent("Segments", isDirectory: true)
            .appendingPathComponent(segment.fileName)
    }

    private func makeRangeHeader() -> String? {
        let resumeOffset = segment.start + segment.downloaded
        if segment.end >= segment.start {
            guard resumeOffset <= segment.end else { return nil }
            return "bytes=\(resumeOffset)-\(segment.end)"
        }
        guard segment.downloaded > 0 else { return nil }
        return "bytes=\(resumeOffset)-"
    }

    private func hasValidContentRange(_ http: HTTPURLResponse) -> Bool {
        let resumeOffset = segment.start + segment.downloaded
        guard let value = http.value(forHTTPHeaderField: "Content-Range"),
              let (start, end) = Self.parseContentRange(value) else {
            return false
        }
        guard start == resumeOffset else { return false }
        if segment.end >= segment.start {
            return end == segment.end
        }
        return true
    }

    static func parseContentRange(_ value: String) -> (start: Int64, end: Int64)? {
        guard value.hasPrefix("bytes ") else { return nil }
        guard let rangePart = value.dropFirst("bytes ".count).split(separator: "/").first else { return nil }
        let bounds = rangePart.split(separator: "-")
        guard bounds.count == 2,
              let start = Int64(bounds[0]),
              let end = Int64(bounds[1]),
              start >= 0,
              end >= start else { return nil }
        return (start, end)
    }

    public func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse else {
            completionHandler(.cancel)
            finish(with: .failure(DownloadManagerError.invalidResponse))
            return
        }

        let hadRange = dataTask.currentRequest?.value(forHTTPHeaderField: "Range") != nil
        let valid: Bool
        if hadRange {
            if segment.downloaded > 0 {
                valid = http.statusCode == 206 && hasValidContentRange(http)
                if http.statusCode == 200 {
                    completionHandler(.cancel)
                    finish(with: .failure(DownloadManagerError.serverDoesNotSupportResume))
                    return
                }
            } else if http.statusCode == 206 {
                valid = hasValidContentRange(http)
            } else {
                valid = (200...299).contains(http.statusCode) && segment.start == 0
            }
        } else {
            valid = (200...299).contains(http.statusCode)
        }

        guard valid else {
            completionHandler(.cancel)
            finish(with: .failure(NSError(domain: "SwiftLoad.HTTP", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: "HTTP \(http.statusCode)"])))
            return
        }

        lock.lock()
        responseAccepted = true
        lock.unlock()
        completionHandler(.allow)
    }

    public func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        guard !didFinish, responseAccepted, output != nil else {
            lock.unlock()
            return
        }
        lock.unlock()

        do {
            var offset = 0
            let chunkSize = limiter.hasLimit ? min(16 * 1024, data.count) : min(256 * 1024, data.count)
            while offset < data.count {
                lock.lock()
                let shouldStop = didFinish || cancelledByUser
                let alreadyDownloaded = segment.downloaded
                let expectedBytes = segment.expectedBytes
                lock.unlock()
                guard !shouldStop else { return }

                if let expectedBytes {
                    let remaining = max(0, expectedBytes - alreadyDownloaded)
                    if remaining == 0 {
                        lock.lock()
                        let current = segment
                        lock.unlock()
                        finish(with: .success(current))
                        return
                    }
                }

                var pieceLength = min(chunkSize, data.count - offset)
                if let expectedBytes {
                    pieceLength = min(pieceLength, Int(max(0, expectedBytes - alreadyDownloaded)))
                }
                guard pieceLength > 0 else { return }
                let piece = data.subdata(in: offset..<(offset + pieceLength))

                let throttleDelay = limiter.reserve(bytes: Int64(piece.count))
                if throttleDelay > 0 {
                    Thread.sleep(forTimeInterval: throttleDelay)
                }

                lock.lock()
                let stoppedWhileThrottled = didFinish || cancelledByUser
                let currentOutput = output
                lock.unlock()
                guard !stoppedWhileThrottled, let currentOutput else { return }

                try currentOutput.write(contentsOf: piece)
                lock.lock()
                segment.downloaded += Int64(piece.count)
                let current = segment
                lock.unlock()
                progressHandler(Int64(piece.count))
                offset += piece.count

                if let expected = current.expectedBytes, current.downloaded >= expected {
                    task?.cancel()
                    finish(with: .success(current))
                    return
                }
            }
        } catch {
            finish(with: .failure(error))
        }
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let alreadyFinished = didFinish
        let current = segment
        let wasCancelled = cancelledByUser
        lock.unlock()

        guard !alreadyFinished else { return }

        if wasCancelled {
            finish(with: .failure(DownloadManagerError.cancelled))
            return
        }

        if let error {
            finish(with: .failure(error))
            return
        }

        if let expected = current.expectedBytes {
            if current.downloaded >= expected {
                finish(with: .success(current))
            } else {
                finish(with: .failure(NSError(domain: "SwiftLoad.Network", code: -1005, userInfo: [NSLocalizedDescriptionKey: "Соединение закрыто до конца сегмента"])))
            }
        } else {
            finish(with: .success(current))
        }
    }

    private func finish(with result: Result<SegmentProgress, Error>) {
        lock.lock()
        guard !didFinish else {
            lock.unlock()
            return
        }
        didFinish = true
        if case .success(var finishedSegment) = result {
            finishedSegment.completed = true
            segment = finishedSegment
        }
        let finalResult: Result<SegmentProgress, Error>
        switch result {
        case .success:
            finalResult = .success(segment)
        case .failure(let error):
            finalResult = .failure(error)
        }
        let output = self.output
        self.output = nil
        let session = self.session
        self.session = nil
        let task = self.task
        self.task = nil
        lock.unlock()

        try? output?.synchronize()
        try? output?.close()
        task?.cancel()
        session?.invalidateAndCancel()
        completionHandler(finalResult)
    }
}
