import Foundation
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
        let invalid = CharacterSet(charactersIn: "/:\\0")
        return fallback.components(separatedBy: invalid).joined(separator: "_")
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

    public static func sha256(fileAt url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = try handle.read(upToCount: 1024 * 1024) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    public static func ensureDirectory(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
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
    }

    public static func read<T: Decodable>(_ type: T.Type, from url: URL) throws -> T {
        let data = try Data(contentsOf: url)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(type, from: data)
    }
}
