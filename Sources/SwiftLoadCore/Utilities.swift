import Foundation
import Darwin
import CryptoKit

public enum ByteFormat {
    public static func string(_ bytes: Int64?) -> String {
        guard let bytes, bytes >= 0 else { return "—" }
        if bytes == 0 { return "0 Б" }
        let units = ["Б", "КБ", "МБ", "ГБ", "ТБ"]
        var value = Double(bytes)
        var index = 0
        while value >= 1024 && index < units.count - 1 {
            value /= 1024
            index += 1
        }
        if value >= 100 || index == 0 {
            return String(format: "%.0f %@", value, units[index])
        }
        return String(format: "%.1f %@", value, units[index])
    }

    public static func speed(_ bytesPerSecond: Double) -> String {
        guard bytesPerSecond > 0 else { return "—" }
        return ByteFormat.string(Int64(bytesPerSecond)) + "/с"
    }

    public static func duration(_ seconds: TimeInterval?) -> String {
        guard let seconds, seconds.isFinite, seconds >= 0 else { return "—" }
        let total = Int(seconds.rounded(.up))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%d:%02d", minutes, secs)
    }

    public static func percent(_ value: Double) -> String {
        String(format: "%.0f%%", max(0, min(1, value)) * 100)
    }
}

public enum DateFormat {
    public static func short(_ date: Date) -> String {
        date.formatted(date: .numeric, time: .shortened)
    }
}

public enum ClipboardURLParser {
    public static func downloadableURLs(in text: String) -> [String] {
        var seen = Set<String>()
        return text
            .components(separatedBy: .newlines)
            .flatMap { $0.split(separator: "\t").map(String.init) }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { URLHelpers.isDownloadableURL($0) }
            .filter { seen.insert($0).inserted }
    }
}

public enum DroppedURLParser {
    public static func downloadableURLs(in text: String) -> [String] {
        let direct = ClipboardURLParser.downloadableURLs(in: text)
        guard direct.isEmpty else { return direct }

        let pattern = #"(?i)(?:https?|ftp)://[^\s<>\"']+|magnet:\?[^\s<>\"']+"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        var seen = Set<String>()
        return regex.matches(in: text, range: range).compactMap { match in
            guard let matchRange = Range(match.range, in: text) else { return nil }
            var candidate = String(text[matchRange])
            while let last = candidate.last, ",.;)]}".contains(last) {
                candidate.removeLast()
            }
            return URLHelpers.isDownloadableURL(candidate) && seen.insert(candidate).inserted ? candidate : nil
        }
    }
}

public enum HTTPHeaderSupport {
    private static let tokenCharacters = Set("!#$%&'*+-.^_`|~")

    public static func isValidFieldName(_ rawName: String) -> Bool {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return false }
        return name.allSatisfy { character in
            character.isASCII && (character.isLetter || character.isNumber || tokenCharacters.contains(character))
        }
    }

    public static func sanitizedHeaders(_ headers: [String: String]) -> [String: String] {
        headers.reduce(into: [:]) { result, pair in
            let name = pair.key.trimmingCharacters(in: .whitespacesAndNewlines)
            guard isValidFieldName(name) else { return }
            let value = pair.value
                .replacingOccurrences(of: "\r", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty else { return }
            result[name] = value
        }
    }
}

public enum URLHelpers {
    public static func isDownloadableURL(_ string: String) -> Bool {
        guard let url = URL(string: string.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = url.scheme?.lowercased() else { return false }
        if scheme == "magnet" { return url.absoluteString.count > 20 }
        guard ["http", "https", "ftp"].contains(scheme), url.host != nil else { return false }
        return true
    }

    public static func sanitizedFileName(_ name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallback = trimmed.isEmpty ? "download" : trimmed
        var invalid = CharacterSet(charactersIn: "/:\\")
        invalid.formUnion(.controlCharacters)
        let cleaned = fallback.components(separatedBy: invalid).joined(separator: "_")
        if cleaned.isEmpty || cleaned.allSatisfy({ $0 == "." }) {
            return "download"
        }
        return cleaned
    }

    public static func fileName(from url: URL, contentDisposition: String? = nil) -> String {
        if url.scheme?.lowercased() == "magnet" {
            if let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
               let displayName = components.queryItems?.first(where: { $0.name == "dn" })?.value,
               !displayName.isEmpty {
                return sanitizedFileName(displayName)
            }
            return "torrent-download"
        }
        if let contentDisposition {
            if let utf8Range = contentDisposition.range(of: "filename\\*=UTF-8''", options: .regularExpression) {
                let encoded = String(contentDisposition[utf8Range.upperBound...])
                    .trimmingCharacters(in: CharacterSet(charactersIn: ";\" "))
                if let decoded = encoded.removingPercentEncoding, !decoded.isEmpty {
                    return sanitizedFileName(decoded)
                }
            }
            if let match = contentDisposition.range(of: "filename=\"([^\"]+)\"", options: .regularExpression) {
                var quoted = String(contentDisposition[match.lowerBound...])
                quoted = quoted.replacingOccurrences(of: "filename=\"", with: "")
                quoted = quoted.trimmingCharacters(in: CharacterSet(charactersIn: "\"; "))
                if !quoted.isEmpty { return sanitizedFileName(quoted) }
            }
        }
        let last = url.lastPathComponent
        if !last.isEmpty && last != "/" {
            return sanitizedFileName(last.removingPercentEncoding ?? last)
        }
        return sanitizedFileName(url.host ?? "download")
    }

    public static func uniqueFileURL(for directory: URL, fileName: String) -> URL {
        let sanitized = sanitizedFileName(fileName)
        let base = URL(fileURLWithPath: (sanitized as NSString).deletingPathExtension, relativeTo: directory)
        let ext = (sanitized as NSString).pathExtension
        var candidate = directory.appendingPathComponent(sanitized)
        var counter = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            let name = ext.isEmpty ? "\(base.lastPathComponent) (\(counter))" : "\(base.lastPathComponent) (\(counter)).\(ext)"
            candidate = directory.appendingPathComponent(name)
            counter += 1
        }
        return candidate
    }

    public static func recursiveFileSize(at url: URL) -> Int64 {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return 0 }
        if !isDirectory.boolValue {
            return Int64((try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0)
        }
        guard let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey], options: [.skipsHiddenFiles]) else { return 0 }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true else { continue }
            total += Int64(values.fileSize ?? 0)
        }
        return total
    }

    public static func sha256(fileAt url: URL) throws -> String {
        let fd = try openReadOnly(url)
        defer { close(fd) }
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: 1024 * 1024, alignment: 1)
        defer { buffer.deallocate() }
        var hasher = SHA256()
        while true {
            let count = try readFullyAvailableChunk(from: fd, into: buffer, maximum: 1024 * 1024)
            if count == 0 { break }
            hasher.update(bufferPointer: UnsafeRawBufferPointer(start: buffer, count: count))
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func appendFileContents(from sourceURL: URL, to output: FileHandle) throws -> Int64 {
        let input = try openReadOnly(sourceURL)
        defer { close(input) }
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: 1024 * 1024, alignment: 1)
        defer { buffer.deallocate() }
        var total: Int64 = 0
        while true {
            let count = try readFullyAvailableChunk(from: input, into: buffer, maximum: 1024 * 1024)
            if count == 0 { break }
            var written = 0
            while written < count {
                let result = write(output.fileDescriptor, buffer.advanced(by: written), count - written)
                if result < 0 {
                    if errno == EINTR { continue }
                    throw posixError("write")
                }
                if result == 0 { throw posixError("write") }
                written += result
            }
            total += Int64(count)
        }
        return total
    }

    private static func openReadOnly(_ url: URL) throws -> Int32 {
        let fd = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return -1 }
            return open(path, O_RDONLY)
        }
        guard fd >= 0 else { throw posixError("open") }
        return fd
    }

    private static func readFullyAvailableChunk(from fd: Int32, into buffer: UnsafeMutableRawPointer, maximum: Int) throws -> Int {
        while true {
            let count = read(fd, buffer, maximum)
            if count >= 0 { return count }
            if errno == EINTR { continue }
            throw posixError("read")
        }
    }

    private static func posixError(_ operation: String) -> NSError {
        let code = errno
        return NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [NSLocalizedDescriptionKey: "\(operation) failed: \(String(cString: strerror(code)))"])
    }

    public static func freeDiskSpaceBytes(at url: URL) -> Int64? {
        let target = url.hasDirectoryPath ? url : url.deletingLastPathComponent()
        guard let values = try? target.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]) else { return nil }
        return values.volumeAvailableCapacityForImportantUsage
    }

    public static func hasEnoughDiskSpace(at url: URL, requiredBytes: Int64, safetyMarginBytes: Int64 = 64 * 1024 * 1024) -> Bool {
        guard requiredBytes > 0 else { return true }
        guard let freeBytes = freeDiskSpaceBytes(at: url) else { return true }
        let margin = max(0, safetyMarginBytes)
        return freeBytes >= requiredBytes && freeBytes - requiredBytes >= margin
    }

    public static func ensureDirectory(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }
}

public enum BatchURLExpander {
    public static let maximumExpandedURLs = 5000

    public static func expand(_ input: String, maximum: Int = maximumExpandedURLs) -> [String] {
        var results = [input.trimmingCharacters(in: .whitespacesAndNewlines)]
        var position = 0
        while position < results.count {
            let current = results[position]
            guard let expansion = expandFirstRange(in: current) else {
                position += 1
                continue
            }
            results.remove(at: position)
            for value in expansion.reversed() {
                results.insert(value, at: position)
            }
            if results.count > maximum {
                return Array(results.prefix(maximum))
            }
        }
        return Array(results.prefix(maximum))
    }

    public static func containsRangePattern(_ input: String) -> Bool {
        expandFirstRange(in: input) != nil
    }

    private static func expandFirstRange(in input: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: #"\[(-?\d+)-(-?\d+)(?::(\d+))?\]"#) else { return nil }
        let range = NSRange(input.startIndex..<input.endIndex, in: input)
        guard let match = regex.firstMatch(in: input, range: range),
              let tokenRange = Range(match.range(at: 0), in: input),
              let startRange = Range(match.range(at: 1), in: input),
              let endRange = Range(match.range(at: 2), in: input),
              let start = Int(input[startRange]),
              let end = Int(input[endRange]) else { return nil }
        let actualStep: Int
        if match.range(at: 3).location != NSNotFound,
           let stepRange = Range(match.range(at: 3), in: input),
           let parsed = Int(input[stepRange]), parsed > 0 {
            actualStep = parsed
        } else {
            actualStep = 1
        }

        let width = max(String(input[startRange]).count, String(input[endRange]).count)
        let direction = start <= end ? 1 : -1
        var values: [String] = []
        var number = start
        while direction > 0 ? number <= end : number >= end {
            let formatted: String
            if width > 1 && number >= 0 {
                formatted = String(format: "%0\(width)d", number)
            } else {
                formatted = String(number)
            }
            values.append(input.replacingCharacters(in: tokenRange, with: formatted))
            if values.count >= maximumExpandedURLs { break }
            let (nextNumber, overflow) = number.addingReportingOverflow(direction * actualStep)
            if overflow { break }
            number = nextNumber
        }
        return values
    }
}

public enum ScheduleEvaluator {
    public static func isWithinWindow(now: Date = Date(), settings: ScheduleSettings, calendar: Calendar = .current) -> Bool {
        guard settings.isEnabled else { return true }
        let start = settings.startHour * 60 + settings.startMinute
        let end = settings.endHour * 60 + settings.endMinute
        let components = calendar.dateComponents([.hour, .minute], from: now)
        let current = (components.hour ?? 0) * 60 + (components.minute ?? 0)
        if start == end { return true }
        if start < end {
            return current >= start && current < end
        }
        return current >= start || current < end
    }
}

public enum AtomicJSONStore {
    public static func write<T: Encodable>(_ value: T, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(value)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let temp = url.appendingPathExtension("tmp")
        try data.write(to: temp, options: .atomic)
        if FileManager.default.fileExists(atPath: url.path) {
            _ = try FileManager.default.replaceItemAt(url, withItemAt: temp)
        } else {
            try FileManager.default.moveItem(at: temp, to: url)
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    public static func read<T: Decodable>(_ type: T.Type, from url: URL) throws -> T {
        let data = try Data(contentsOf: url)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(type, from: data)
    }
}
