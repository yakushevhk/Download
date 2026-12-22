import Foundation

public enum NetworkClientIdentity {
    public static let defaultUserAgent = "SwiftLoad/0.7.6"

    public static func effectiveUserAgent(_ configured: String?) -> String {
        let trimmed = configured?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? defaultUserAgent : trimmed
    }
}

public enum TorrentTrackerList {
    public static let cacheRelativePath = "SwiftLoad/trackers-best.txt"
    private static let refreshInterval: TimeInterval = 24 * 60 * 60

    public static func parseTrackerList(_ text: String) -> [String] {
        var seen = Set<String>()
        return text
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { line in
                guard !line.isEmpty, !line.hasPrefix("#"), let url = URL(string: line), let scheme = url.scheme?.lowercased() else { return false }
                return ["udp", "http", "https", "ws", "wss"].contains(scheme)
            }
            .filter { seen.insert($0).inserted }
    }

    public static func cacheURL() -> URL {
        if let override = ProcessInfo.processInfo.environment["SWIFTLOAD_TRACKER_CACHE"] {
            return URL(fileURLWithPath: override)
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
        return base.appendingPathComponent(cacheRelativePath)
    }

    public static func loadCachedTrackers() -> [String] {
        guard let text = try? String(contentsOf: cacheURL(), encoding: .utf8) else { return [] }
        return parseTrackerList(text)
    }

    public static func cacheUpdatedAt() -> Date? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: cacheURL().path) else { return nil }
        return attributes[.modificationDate] as? Date
    }

    public static func mergedTrackers(customTrackers: [String], includeUpdatedList: Bool = true) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for tracker in customTrackers + (includeUpdatedList ? loadCachedTrackers() : []) + MagnetUtilities.defaultTrackers {
            let trimmed = tracker.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seen.insert(trimmed).inserted else { continue }
            result.append(trimmed)
        }
        return result
    }

    @discardableResult
    public static func refreshIfNeeded(settings: TorrentNetworkSettings) async -> Date? {
        guard settings.autoUpdateTrackers else { return cacheUpdatedAt() }
        if let updatedAt = cacheUpdatedAt(), Date().timeIntervalSince(updatedAt) < refreshInterval {
            return updatedAt
        }
        return try? await refreshNow(settings: settings)
    }

    @discardableResult
    public static func refreshNow(settings: TorrentNetworkSettings) async throws -> Date {
        guard let source = URL(string: settings.trackerListURL.trimmingCharacters(in: .whitespacesAndNewlines)),
              source.scheme == "http" || source.scheme == "https" else {
            throw DownloadManagerError.invalidURL
        }
        var request = URLRequest(url: source)
        request.timeoutInterval = 20
        request.setValue(NetworkClientIdentity.defaultUserAgent, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw DownloadManagerError.invalidResponse
        }
        guard let text = String(data: data, encoding: .utf8) else {
            throw DownloadManagerError.invalidResponse
        }
        let trackers = parseTrackerList(text)
        guard !trackers.isEmpty else {
            throw DownloadManagerError.invalidResponse
        }
        let destination = cacheURL()
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: destination, atomically: true, encoding: .utf8)
        return Date()
    }
}
