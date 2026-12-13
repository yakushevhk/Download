import Foundation

public struct NetworkDiagnosticCheck: Codable, Hashable, Sendable {
    public var name: String
    public var success: Bool
    public var detail: String
    public var durationMilliseconds: Int

    public init(name: String, success: Bool, detail: String, durationMilliseconds: Int) {
        self.name = name
        self.success = success
        self.detail = detail
        self.durationMilliseconds = durationMilliseconds
    }
}

public struct NetworkDiagnosticReport: Codable, Hashable, Sendable {
    public var generatedAt: Date
    public var internetReachable: Bool
    public var measuredBytesPerSecond: Double?
    public var activeDownloads: Int?
    public var activeConnections: Int?
    public var torrentPeers: Int?
    public var checks: [NetworkDiagnosticCheck]

    public init(
        generatedAt: Date = Date(),
        internetReachable: Bool,
        measuredBytesPerSecond: Double?,
        activeDownloads: Int? = nil,
        activeConnections: Int? = nil,
        torrentPeers: Int? = nil,
        checks: [NetworkDiagnosticCheck]
    ) {
        self.generatedAt = generatedAt
        self.internetReachable = internetReachable
        self.measuredBytesPerSecond = measuredBytesPerSecond
        self.activeDownloads = activeDownloads
        self.activeConnections = activeConnections
        self.torrentPeers = torrentPeers
        self.checks = checks
    }

    public func jsonString() -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(self) else { return "{}" }
        return String(data: data, encoding: .utf8) ?? "{}"
    }
}

public enum NetworkDiagnostics {
    public static func run(
        settings: AppSettings,
        activeDownloads: Int? = nil,
        activeConnections: Int? = nil,
        torrentPeers: Int? = nil,
        includeSpeedTest: Bool = true
    ) async -> NetworkDiagnosticReport {
        let userAgent = NetworkClientIdentity.effectiveUserAgent(settings.httpUserAgent)
        async let internet = check(
            name: "internet",
            urlString: "https://www.apple.com/library/test/success.html",
            userAgent: userAgent,
            expectedText: "Success"
        )
        async let trackers = check(
            name: "tracker-list",
            urlString: settings.torrentNetwork.trackerListURL,
            userAgent: userAgent,
            expectedText: "udp://"
        )
        async let speed = speedTest(enabled: includeSpeedTest, userAgent: userAgent)
        let results = await [internet, trackers, speed]
        return NetworkDiagnosticReport(
            internetReachable: results.first?.check.success == true,
            measuredBytesPerSecond: results.last?.measuredSpeed,
            activeDownloads: activeDownloads,
            activeConnections: activeConnections,
            torrentPeers: torrentPeers,
            checks: results.map(\.check)
        )
    }

    private struct CheckResult {
        var check: NetworkDiagnosticCheck
        var measuredSpeed: Double?
    }

    private static func check(name: String, urlString: String, userAgent: String, expectedText: String) async -> CheckResult {
        let started = Date()
        guard let url = URL(string: urlString) else {
            return CheckResult(check: NetworkDiagnosticCheck(name: name, success: false, detail: "bad URL", durationMilliseconds: 0), measuredSpeed: nil)
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 8
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            let text = String(data: data.prefix(4096), encoding: .utf8) ?? ""
            let success = (200...299).contains(status) && text.localizedCaseInsensitiveContains(expectedText)
            return CheckResult(check: NetworkDiagnosticCheck(
                name: name,
                success: success,
                detail: success ? "HTTP \(status)" : "HTTP \(status), expected marker not found",
                durationMilliseconds: elapsedMilliseconds(since: started)
            ), measuredSpeed: nil)
        } catch {
            return CheckResult(check: NetworkDiagnosticCheck(
                name: name,
                success: false,
                detail: error.localizedDescription,
                durationMilliseconds: elapsedMilliseconds(since: started)
            ), measuredSpeed: nil)
        }
    }

    private static func speedTest(enabled: Bool, userAgent: String) async -> CheckResult {
        if !enabled {
            return CheckResult(check: NetworkDiagnosticCheck(name: "speed-test", success: true, detail: "skipped", durationMilliseconds: 0), measuredSpeed: nil)
        }
        let byteCount = 5_000_000
        let started = Date()
        guard let url = URL(string: "https://speed.cloudflare.com/__down?bytes=\(byteCount)") else {
            return CheckResult(check: NetworkDiagnosticCheck(name: "speed-test", success: false, detail: "bad URL", durationMilliseconds: 0), measuredSpeed: nil)
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            let elapsed = max(0.001, Date().timeIntervalSince(started))
            let speed = Double(data.count) / elapsed
            let success = (200...299).contains(status) && data.count > 100_000
            return CheckResult(check: NetworkDiagnosticCheck(
                name: "speed-test",
                success: success,
                detail: success ? "\(ByteFormat.string(Int64(data.count))) за \(String(format: "%.1f", elapsed)) сек · \(ByteFormat.speed(speed))" : "HTTP \(status)",
                durationMilliseconds: elapsedMilliseconds(since: started)
            ), measuredSpeed: success ? speed : nil)
        } catch {
            return CheckResult(check: NetworkDiagnosticCheck(
                name: "speed-test",
                success: false,
                detail: error.localizedDescription,
                durationMilliseconds: elapsedMilliseconds(since: started)
            ), measuredSpeed: nil)
        }
    }

    private static func elapsedMilliseconds(since date: Date) -> Int {
        max(0, Int(Date().timeIntervalSince(date) * 1000))
    }
}
