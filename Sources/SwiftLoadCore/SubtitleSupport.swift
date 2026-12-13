import Foundation

public struct SubtitleCue: Hashable, Sendable {
    public var start: TimeInterval
    public var end: TimeInterval
    public var text: String

    public init(start: TimeInterval, end: TimeInterval, text: String) {
        self.start = max(0, start)
        self.end = max(self.start, end)
        self.text = text
    }

    public func contains(time: TimeInterval) -> Bool {
        time >= start && time < end
    }
}

public enum SubtitleParser {
    public static func parse(fileAt url: URL) throws -> [SubtitleCue] {
        let data = try Data(contentsOf: url)
        let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16) ?? ""
        return parse(text)
    }

    public static func parse(_ text: String) -> [SubtitleCue] {
        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        return normalized
            .components(separatedBy: "\n\n")
            .compactMap(parseBlock)
            .sorted { $0.start < $1.start }
    }

    private static func parseBlock(_ block: String) -> SubtitleCue? {
        var lines = block
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        while lines.first?.isEmpty == true { lines.removeFirst() }
        guard let timingIndex = lines.firstIndex(where: { $0.contains("-->") }) else { return nil }
        let timing = lines[timingIndex]
        let parts = timing.components(separatedBy: "-->")
        guard parts.count >= 2,
              let start = parseTime(parts[0]),
              let end = parseTime(parts[1]) else { return nil }
        let textLines = lines.dropFirst(timingIndex + 1).filter { !$0.isEmpty }
        let cueText = stripMarkup(textLines.joined(separator: "\n"))
        guard !cueText.isEmpty else { return nil }
        return SubtitleCue(start: start, end: end, text: cueText)
    }

    private static func parseTime(_ value: String) -> TimeInterval? {
        let token = value
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: " ")
            .first.map(String.init) ?? ""
        let pattern = #"(\d+):(\d+):(\d+)[,.](\d+)"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: token, range: NSRange(token.startIndex..<token.endIndex, in: token)),
              let hoursRange = Range(match.range(at: 1), in: token),
              let minutesRange = Range(match.range(at: 2), in: token),
              let secondsRange = Range(match.range(at: 3), in: token),
              let fractionRange = Range(match.range(at: 4), in: token),
              let hours = Double(token[hoursRange]),
              let minutes = Double(token[minutesRange]),
              let seconds = Double(token[secondsRange]) else { return nil }
        var fractionText = String(token[fractionRange])
        if fractionText.count > 3 { fractionText = String(fractionText.prefix(3)) }
        while fractionText.count < 3 { fractionText += "0" }
        let milliseconds = Double(fractionText) ?? 0
        return hours * 3600 + minutes * 60 + seconds + milliseconds / 1000
    }

    private static func stripMarkup(_ text: String) -> String {
        var result = text.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
        result = result.replacingOccurrences(of: "&nbsp;", with: " ")
        result = result.replacingOccurrences(of: "&amp;", with: "&")
        result = result.replacingOccurrences(of: "&lt;", with: "<")
        result = result.replacingOccurrences(of: "&gt;", with: ">")
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

public enum SubtitleFinder {
    public static func subtitleURL(forVideo videoURL: URL) -> URL? {
        let directory = videoURL.deletingLastPathComponent()
        let baseName = videoURL.deletingPathExtension().lastPathComponent
        guard let entries = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) else { return nil }
        let candidates = entries.filter { url in
            let ext = url.pathExtension.lowercased()
            guard ["srt", "vtt"].contains(ext) else { return false }
            let name = url.deletingPathExtension().lastPathComponent
            return name == baseName || name.hasPrefix(baseName + ".") || name.hasPrefix(baseName + " ")
        }
        return candidates.sorted { lhs, rhs in
            let lhsName = lhs.lastPathComponent.lowercased()
            let rhsName = rhs.lastPathComponent.lowercased()
            let lhsPreferred = lhsName.contains(".en") || lhsName.contains("english")
            let rhsPreferred = rhsName.contains(".en") || rhsName.contains("english")
            if lhsPreferred != rhsPreferred { return lhsPreferred }
            return lhsName.localizedCaseInsensitiveCompare(rhsName) == .orderedAscending
        }.first
    }
}
