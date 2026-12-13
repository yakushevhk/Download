import Foundation

public enum ExternalToolError: LocalizedError {
    case missingTool(name: String, installHint: String)
    case launchFailed(String)

    public var errorDescription: String? {
        switch self {
        case .missingTool(let name, let installHint):
            return "\(name) не установлен. Установите: \(installHint)"
        case .launchFailed(let message):
            return message
        }
    }
}

public enum ExternalToolLocator {
    public static func locate(_ executable: String) -> String? {
        let fileManager = FileManager.default
        var candidates = [
            "/opt/homebrew/bin/\(executable)",
            "/usr/local/bin/\(executable)",
            "/usr/bin/\(executable)",
            "/bin/\(executable)"
        ]
        if let path = ProcessInfo.processInfo.environment["PATH"] {
            candidates.append(contentsOf: path.split(separator: ":").map { "\($0)/\(executable)" })
        }
        return candidates.first { fileManager.isExecutableFile(atPath: $0) }
    }
}

public enum ExternalDownloadKind: String, Sendable {
    case magnet
    case video
    case ftp
}

public enum VideoPageDetector {
    public static func isVideoPage(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        let domains = [
            "youtube.com", "youtu.be", "music.youtube.com",
            "vimeo.com", "tiktok.com", "twitch.tv", "dailymotion.com",
            "rutube.ru", "vkvideo.ru", "archive.org", "commons.wikimedia.org"
        ]
        return domains.contains { host == $0 || host.hasSuffix("." + $0) }
    }
}

public enum ExternalDownloadLauncher {
    private static func preparedWebTorrentBridge() -> URL? {
        let fileManager = FileManager.default
        var candidates: [URL] = []
        if let override = ProcessInfo.processInfo.environment["SWIFTLOAD_WEBTORRENT_BRIDGE"] {
            candidates.append(URL(fileURLWithPath: override))
        }
        if let resources = Bundle.main.resourceURL {
            candidates.append(resources.appendingPathComponent("WebTorrentBridge", isDirectory: true))
        }
        let sourceRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        candidates.append(sourceRoot.appendingPathComponent("Resources/WebTorrentBridge", isDirectory: true))

        for candidate in candidates {
            let helper = candidate.appendingPathComponent("helper.mjs")
            guard fileManager.fileExists(atPath: helper.path) else { continue }
            let webtorrentModule = candidate.appendingPathComponent("node_modules/webtorrent")
            let archive = candidate.appendingPathComponent("webtorrent-node_modules.tar.gz")
            if fileManager.fileExists(atPath: webtorrentModule.path) {
                guard fileManager.fileExists(atPath: archive.path) else { return candidate }
                let archiveDate = (try? archive.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let stamp = candidate.appendingPathComponent("node_modules/.swiftload-extracted-stamp")
                let stampDate = (try? stamp.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                if stampDate >= archiveDate { return candidate }
                try? fileManager.removeItem(at: candidate.appendingPathComponent("node_modules", isDirectory: true))
            }
            guard fileManager.fileExists(atPath: archive.path),
                  fileManager.isWritableFile(atPath: candidate.path) else { continue }
            let extraction = Process()
            extraction.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
            extraction.arguments = ["-xzf", archive.path, "-C", candidate.path]
            try? extraction.run()
            extraction.waitUntilExit()
            if extraction.terminationStatus == 0, fileManager.fileExists(atPath: webtorrentModule.path) {
                try? Data().write(to: candidate.appendingPathComponent("node_modules/.swiftload-extracted-stamp"))
                return candidate
            }
        }
        return nil
    }

    public static func launch(kind: ExternalDownloadKind, url: URL, destination: URL, fileName: String? = nil, proxy: ProxySettings? = nil, videoFormat: VideoDownloadFormat = .best, torrentSeedMinutes: Int = 0, torrentSequentialDownload: Bool = false, videoWriteSubtitles: Bool = false, videoWriteThumbnail: Bool = false, torrentSelectedFileIndices: [Int]? = nil, preferredPlaybackFileIndex: Int? = nil, rateLimitBytesPerSecond: Int64? = nil, userAgent: String = NetworkClientIdentity.defaultUserAgent, trackers: [String] = MagnetUtilities.defaultTrackers, torrentNetwork: TorrentNetworkSettings = TorrentNetworkSettings()) throws -> (process: Process, output: Pipe, input: Pipe?) {
        try URLHelpers.ensureDirectory(destination)
        let process = Process()
        let pipe = Pipe()

        var usesWebTorrentBridge = false
        var controlInput: Pipe?
        let effectiveUserAgent = NetworkClientIdentity.effectiveUserAgent(userAgent)
        switch kind {
        case .magnet:
            let torrentSource = url.isFileURL ? url.path : MagnetUtilities.magnetWithTrackers(url, trackers: trackers).absoluteString
            if let binary = ExternalToolLocator.locate("node"),
               let bridge = preparedWebTorrentBridge() {
                usesWebTorrentBridge = true
                process.executableURL = URL(fileURLWithPath: binary)
                let input = Pipe()
                process.standardInput = input
                controlInput = input
                let selection = torrentSelectedFileIndices?.map(String.init).joined(separator: ",") ?? ""
                process.arguments = [
                    bridge.appendingPathComponent("helper.mjs").path,
                    torrentSource,
                    destination.path,
                    selection,
                    String(max(0, rateLimitBytesPerSecond ?? 0)),
                    String(max(0, torrentSeedMinutes)),
                    torrentSequentialDownload ? "1" : "0",
                    trackers.joined(separator: "\n"),
                    String(torrentNetwork.torrentPort),
                    String(torrentNetwork.dhtPort),
                    torrentNetwork.enableUPnP ? "1" : "0",
                    torrentNetwork.enableNATpmp ? "1" : "0",
                    String(torrentNetwork.maxConnections),
                    String(preferredPlaybackFileIndex ?? -1)
                ]
            } else {
                guard let binary = ExternalToolLocator.locate("aria2c") else {
                    throw ExternalToolError.missingTool(name: "node или aria2c", installHint: "brew install node aria2")
                }
                process.executableURL = URL(fileURLWithPath: binary)
                process.arguments = [
                    "--dir", destination.path,
                    "--seed-time=\(max(0, torrentSeedMinutes))",
                    "--summary-interval=1",
                    "--console-log-level=notice",
                    "--enable-color=false",
                    "--enable-dht=true",
                    "--bt-enable-lpd=true",
                    "--enable-peer-exchange=true",
                    "--user-agent=\(effectiveUserAgent)",
                    "--bt-max-peers=\(torrentNetwork.maxConnections)",
                    torrentSource
                ]
                var torrentOptions: [String] = []
                if torrentSequentialDownload {
                    torrentOptions.append("--bt-prioritize-piece=head=4M,tail=4M")
                }
                if let torrentSelectedFileIndices, !torrentSelectedFileIndices.isEmpty {
                    let selection = torrentSelectedFileIndices.map { String($0 + 1) }.joined(separator: ",")
                    torrentOptions.append("--select-file=\(selection)")
                }
                if let rateLimitBytesPerSecond, rateLimitBytesPerSecond > 0 {
                    torrentOptions.append("--max-overall-download-limit=\(rateLimitBytesPerSecond)")
                }
                if !trackers.isEmpty {
                    torrentOptions.append("--bt-tracker=\(trackers.joined(separator: ","))")
                }
                if torrentNetwork.torrentPort > 0 {
                    torrentOptions.append("--listen-port=\(torrentNetwork.torrentPort)")
                }
                if torrentNetwork.dhtPort > 0 {
                    torrentOptions.append("--dht-listen-port=\(torrentNetwork.dhtPort)")
                }
                if !torrentOptions.isEmpty {
                    process.arguments?.insert(contentsOf: torrentOptions, at: max(0, (process.arguments?.count ?? 1) - 1))
                }
            }
        case .video:
            guard let binary = ExternalToolLocator.locate("yt-dlp") else {
                throw ExternalToolError.missingTool(name: "yt-dlp", installHint: "brew install yt-dlp")
            }
            process.executableURL = URL(fileURLWithPath: binary)
            var arguments = [
                "--newline",
                "--no-playlist",
                "--ignore-errors",
                "--user-agent", effectiveUserAgent,
                "-f", videoFormat.ytDlpFormat,
                "-o", destination.appendingPathComponent("%(title)s.%(ext)s").path
            ]
            if videoWriteSubtitles {
                arguments.append(contentsOf: ["--write-subs", "--write-auto-subs", "--sub-langs", "all,-live_chat"])
            }
            if videoWriteThumbnail {
                arguments.append("--write-thumbnail")
            }
            if let rateLimitBytesPerSecond, rateLimitBytesPerSecond > 0 {
                arguments.append(contentsOf: ["--limit-rate", "\(rateLimitBytesPerSecond)"])
            }
            arguments.append(url.absoluteString)
            process.arguments = arguments
        case .ftp:
            guard let binary = ExternalToolLocator.locate("curl") else {
                throw ExternalToolError.missingTool(name: "curl", installHint: "curl входит в macOS")
            }
            process.executableURL = URL(fileURLWithPath: binary)
            let outputName = URLHelpers.sanitizedFileName(fileName ?? URLHelpers.fileName(from: url))
            var arguments = [
                "--fail",
                "--silent",
                "--show-error",
                "--user-agent", effectiveUserAgent,
                "--continue-at", "-",
                "--output", destination.appendingPathComponent(outputName).path
            ]
            if let rateLimitBytesPerSecond, rateLimitBytesPerSecond > 0 {
                arguments.append(contentsOf: ["--limit-rate", "\(rateLimitBytesPerSecond)"])
            }
            arguments.append(url.absoluteString)
            process.arguments = arguments
        }

        if let proxyURL = ProxySupport.commandLineURL(proxy), !(kind == .magnet && usesWebTorrentBridge) {
            let arguments: [String]
            switch kind {
            case .magnet: arguments = ["--all-proxy", proxyURL]
            case .video, .ftp: arguments = ["--proxy", proxyURL]
            }
            process.arguments?.insert(contentsOf: arguments, at: 0)
        }

        process.standardOutput = pipe
        process.standardError = pipe
        do {
            try process.run()
        } catch {
            throw ExternalToolError.launchFailed(error.localizedDescription)
        }
        return (process, pipe, controlInput)
    }
}

public enum VideoStreamResolverError: LocalizedError {
    case missingTool
    case noStreamURL

    public var errorDescription: String? {
        switch self {
        case .missingTool: return "yt-dlp не установлен"
        case .noStreamURL: return "Не удалось получить прямую ссылку для потока"
        }
    }
}

public enum VideoStreamResolver {
    public static func resolve(url: URL, proxy: ProxySettings? = nil, userAgent: String = NetworkClientIdentity.defaultUserAgent) async throws -> URL {
        try await Task.detached(priority: .utility) {
            guard let binary = ExternalToolLocator.locate("yt-dlp") else { throw VideoStreamResolverError.missingTool }
            let process = Process()
            let output = Pipe()
            process.executableURL = URL(fileURLWithPath: binary)
            var arguments = [
                "--no-playlist",
                "--user-agent", NetworkClientIdentity.effectiveUserAgent(userAgent),
                "-f", "best[ext=mp4][vcodec!=none][acodec!=none]/best[vcodec!=none][acodec!=none]/best",
                "-g",
                url.absoluteString
            ]
            if let proxyURL = ProxySupport.commandLineURL(proxy) {
                arguments.insert(contentsOf: ["--proxy", proxyURL], at: 0)
            }
            process.arguments = arguments
            process.standardOutput = output
            process.standardError = output
            try process.run()
            process.waitUntilExit()
            let text = String(data: output.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            guard process.terminationStatus == 0,
                  let line = text.split(separator: "\n").map(String.init).first(where: { $0.hasPrefix("http://") || $0.hasPrefix("https://") }),
                  let streamURL = URL(string: line) else {
                throw VideoStreamResolverError.noStreamURL
            }
            return streamURL
        }.value
    }
}

public enum MagnetUtilities {
    public static let defaultTrackers = [
        "udp://tracker.opentrackr.org:1337/announce",
        "udp://tracker.openbittorrent.com:6969/announce",
        "udp://tracker.torrent.eu.org:451/announce",
        "udp://open.stealth.si:80/announce",
        "udp://explodie.org:6969/announce",
        "wss://tracker.openwebtorrent.com",
        "wss://tracker.btorrent.xyz",
        "wss://tracker.fastcast.nz"
    ]

    public static func magnetWithDefaultTrackers(_ url: URL) -> URL {
        magnetWithTrackers(url, trackers: defaultTrackers)
    }

    public static func magnetWithTrackers(_ url: URL, trackers: [String]) -> URL {
        guard url.scheme?.lowercased() == "magnet" else { return url }
        var string = url.absoluteString
        let existing = Set(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.filter { $0.name == "tr" }.compactMap(\.value) ?? [])
        for tracker in trackers where !existing.contains(tracker) {
            let encoded = tracker.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? tracker
            string += string.contains("?") ? "&tr=\(encoded)" : "?tr=\(encoded)"
        }
        return URL(string: string) ?? url
    }
}

public struct ExternalProgress: Equatable, Sendable {
    public var percent: Double
    public var totalBytes: Int64?
    public var downloadedBytes: Int64?
    public var speedBytesPerSecond: Double?
    public var peerCount: Int?
    public var playbackDownloadedBytes: Int64?
    public var playbackTotalBytes: Int64?
    public var fileProgress: [TorrentFileProgress]
    public var pieceMap: [Double]

    public init(percent: Double, totalBytes: Int64?, downloadedBytes: Int64?, speedBytesPerSecond: Double? = nil, peerCount: Int? = nil, playbackDownloadedBytes: Int64? = nil, playbackTotalBytes: Int64? = nil, fileProgress: [TorrentFileProgress] = [], pieceMap: [Double] = []) {
        self.percent = percent
        self.totalBytes = totalBytes
        self.downloadedBytes = downloadedBytes
        self.speedBytesPerSecond = speedBytesPerSecond
        self.peerCount = peerCount
        self.playbackDownloadedBytes = playbackDownloadedBytes
        self.playbackTotalBytes = playbackTotalBytes
        self.fileProgress = fileProgress
        self.pieceMap = pieceMap
    }
}

public enum ExternalOutputParser {
    private struct BridgeEvent: Decodable {
        let type: String
        let downloaded: Int64?
        let total: Int64?
        let speed: Double?
        let progress: Double?
        let peers: Int?
        let playbackDownloaded: Int64?
        let playbackTotal: Int64?
        let files: [BridgeFileProgress]?
        let pieceMap: [Double]?
        let path: String?
        let url: String?
    }

    private struct BridgeFileProgress: Decodable {
        let index: Int
        let downloaded: Int64
        let total: Int64
        let selected: Bool
        let path: String?
    }

    private static func bridgeEvent(_ line: String) -> BridgeEvent? {
        guard line.hasPrefix("{"), let data = line.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(BridgeEvent.self, from: data)
    }

    public static func parseProgress(_ line: String) -> ExternalProgress? {
        if let event = bridgeEvent(line), event.type == "progress" {
            let percent = min(100, max(0, (event.progress ?? 0) * 100))
            let fileProgress = event.files?.map { TorrentFileProgress(index: $0.index, downloaded: $0.downloaded, total: $0.total, selected: $0.selected, path: $0.path) } ?? []
            return ExternalProgress(percent: percent, totalBytes: event.total, downloadedBytes: event.downloaded, speedBytesPerSecond: event.speed, peerCount: event.peers, playbackDownloadedBytes: event.playbackDownloaded, playbackTotalBytes: event.playbackTotal, fileProgress: fileProgress, pieceMap: event.pieceMap ?? [])
        }
        if let groups = match(pattern: #"([0-9]+(?:\.[0-9]+)?)(B|KiB|MiB|GiB)\/([0-9]+(?:\.[0-9]+)?)(B|KiB|MiB|GiB)\((\d+)%\)"#, in: line), groups.count >= 6 {
            let downloaded = byteCount(value: groups[1], unit: groups[2])
            let total = byteCount(value: groups[3], unit: groups[4])
            return ExternalProgress(percent: Double(groups[5]) ?? 0, totalBytes: total, downloadedBytes: downloaded, speedBytesPerSecond: parseSpeed(line))
        }

        if let groups = match(pattern: #"\[download\]\s+([0-9]+(?:\.[0-9]+)?)%\s+of\s+~?\s*([0-9]+(?:\.[0-9]+)?)(B|KiB|MiB|GiB)"#, in: line), groups.count >= 4 {
            let percent = Double(groups[1]) ?? 0
            let total = byteCount(value: groups[2], unit: groups[3])
            let downloaded = total.map { Int64(Double($0) * percent / 100.0) }
            return ExternalProgress(percent: percent, totalBytes: total, downloadedBytes: downloaded, speedBytesPerSecond: parseSpeed(line))
        }

        return nil
    }

    public static func parseFinalPath(_ line: String) -> String? {
        if let event = bridgeEvent(line), event.type == "finalPath" || event.type == "done" {
            return event.path
        }
        if let groups = match(pattern: #"Download complete:\s*(.+)$"#, in: line), groups.count >= 2 {
            return groups[1].trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let groups = match(pattern: #"\[download\] Destination:\s*(.+)$"#, in: line), groups.count >= 2 {
            return groups[1].trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let groups = match(pattern: #"\[Merger\] Merging formats into \"([^\"]+)\""#, in: line), groups.count >= 2 {
            return groups[1]
        }
        return nil
    }

    public static func parseStreamURL(_ line: String) -> URL? {
        guard let event = bridgeEvent(line), event.type == "stream", let url = event.url else { return nil }
        return URL(string: url)
    }

    public static func parseDone(_ line: String) -> Bool {
        bridgeEvent(line)?.type == "done"
    }

    private static func match(pattern: String, in line: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(line.startIndex..<line.endIndex, in: line)
        guard let result = regex.firstMatch(in: line, range: range) else { return nil }
        var groups: [String] = []
        for index in 0..<result.numberOfRanges {
            let nsRange = result.range(at: index)
            guard let swiftRange = Range(nsRange, in: line) else { groups.append(""); continue }
            groups.append(String(line[swiftRange]))
        }
        return groups
    }

    private static func parseSpeed(_ line: String) -> Double? {
        if let groups = match(pattern: #"DL:([0-9]+(?:\.[0-9]+)?)(B|KiB|MiB|GiB)"#, in: line), groups.count >= 3,
           let bytes = byteCount(value: groups[1], unit: groups[2]) {
            return Double(bytes)
        }
        if let groups = match(pattern: #"\sat\s+([0-9]+(?:\.[0-9]+)?)(B|KiB|MiB|GiB)/s"#, in: line), groups.count >= 3,
           let bytes = byteCount(value: groups[1], unit: groups[2]) {
            return Double(bytes)
        }
        return nil
    }

    private static func byteCount(value: String, unit: String) -> Int64? {
        guard let number = Double(value) else { return nil }
        let multiplier: Double
        switch unit {
        case "KiB": multiplier = 1024
        case "MiB": multiplier = 1024 * 1024
        case "GiB": multiplier = 1024 * 1024 * 1024
        default: multiplier = 1
        }
        return Int64(number * multiplier)
    }
}
