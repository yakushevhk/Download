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
    public static func launch(kind: ExternalDownloadKind, url: URL, destination: URL, fileName: String? = nil, proxy: ProxySettings? = nil, videoFormat: VideoDownloadFormat = .best, torrentSeedMinutes: Int = 0, torrentSequentialDownload: Bool = false, videoWriteSubtitles: Bool = false, videoWriteThumbnail: Bool = false, torrentSelectedFileIndices: [Int]? = nil) throws -> (process: Process, output: Pipe) {
        try URLHelpers.ensureDirectory(destination)
        let process = Process()
        let pipe = Pipe()

        switch kind {
        case .magnet:
            guard let binary = ExternalToolLocator.locate("aria2c") else {
                throw ExternalToolError.missingTool(name: "aria2c", installHint: "brew install aria2")
            }
            process.executableURL = URL(fileURLWithPath: binary)
            let torrentSource = url.isFileURL ? url.path : MagnetUtilities.magnetWithDefaultTrackers(url).absoluteString
            process.arguments = [
                "--dir", destination.path,
                "--seed-time=\(max(0, torrentSeedMinutes))",
                "--summary-interval=1",
                "--console-log-level=notice",
                "--enable-color=false",
                "--enable-dht=true",
                "--bt-enable-lpd=true",
                "--enable-peer-exchange=true",
                torrentSource
            ]
            var torrentOptions: [String] = []
            if torrentSequentialDownload {
                torrentOptions.append("--stream-piece-selector=inorder")
            }
            if let torrentSelectedFileIndices, !torrentSelectedFileIndices.isEmpty {
                let selection = torrentSelectedFileIndices.map { String($0 + 1) }.joined(separator: ",")
                torrentOptions.append("--select-file=\(selection)")
            }
            if !torrentOptions.isEmpty {
                process.arguments?.insert(contentsOf: torrentOptions, at: max(0, (process.arguments?.count ?? 1) - 1))
            }
        case .video:
            guard let binary = ExternalToolLocator.locate("yt-dlp") else {
                throw ExternalToolError.missingTool(name: "yt-dlp", installHint: "brew install yt-dlp")
            }
            process.executableURL = URL(fileURLWithPath: binary)
            var arguments = [
                "--newline",
                "--no-playlist",
                "-f", videoFormat.ytDlpFormat,
                "-o", destination.appendingPathComponent("%(title)s.%(ext)s").path
            ]
            if videoWriteSubtitles {
                arguments.append(contentsOf: ["--write-subs", "--write-auto-subs", "--sub-langs", "all,-live_chat"])
            }
            if videoWriteThumbnail {
                arguments.append("--write-thumbnail")
            }
            arguments.append(url.absoluteString)
            process.arguments = arguments
        case .ftp:
            guard let binary = ExternalToolLocator.locate("curl") else {
                throw ExternalToolError.missingTool(name: "curl", installHint: "curl входит в macOS")
            }
            process.executableURL = URL(fileURLWithPath: binary)
            let outputName = URLHelpers.sanitizedFileName(fileName ?? URLHelpers.fileName(from: url))
            process.arguments = [
                "--fail",
                "--silent",
                "--show-error",
                "--continue-at", "-",
                "--output", destination.appendingPathComponent(outputName).path,
                url.absoluteString
            ]
        }

        if let proxyURL = ProxySupport.commandLineURL(proxy) {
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
        return (process, pipe)
    }
}

public enum MagnetUtilities {
    public static let defaultTrackers = [
        "udp://tracker.opentrackr.org:1337/announce",
        "udp://tracker.openbittorrent.com:6969/announce",
        "udp://tracker.torrent.eu.org:451/announce",
        "udp://open.stealth.si:80/announce"
    ]

    public static func magnetWithDefaultTrackers(_ url: URL) -> URL {
        guard url.scheme?.lowercased() == "magnet" else { return url }
        var string = url.absoluteString
        guard !string.contains("tr=") else { return url }
        for tracker in defaultTrackers {
            let encoded = tracker.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? tracker
            string += "&tr=\(encoded)"
        }
        return URL(string: string) ?? url
    }
}

public struct ExternalProgress: Equatable, Sendable {
    public var percent: Double
    public var totalBytes: Int64?
    public var downloadedBytes: Int64?
    public var speedBytesPerSecond: Double?

    public init(percent: Double, totalBytes: Int64?, downloadedBytes: Int64?, speedBytesPerSecond: Double? = nil) {
        self.percent = percent
        self.totalBytes = totalBytes
        self.downloadedBytes = downloadedBytes
        self.speedBytesPerSecond = speedBytesPerSecond
    }
}

public enum ExternalOutputParser {
    public static func parseProgress(_ line: String) -> ExternalProgress? {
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
