import Foundation

public enum DownloadStatus: String, Codable, CaseIterable, Sendable {
    case waiting
    case scheduled
    case downloading
    case paused
    case merging
    case verifying
    case completed
    case failed
    case canceled

    public var isActive: Bool {
        self == .downloading || self == .merging || self == .verifying
    }

    public var canStart: Bool {
        self == .waiting || self == .scheduled || self == .paused || self == .failed
    }

    public var displayName: String {
        switch self {
        case .waiting: return "В очереди"
        case .scheduled: return "По расписанию"
        case .downloading: return "Скачивается"
        case .paused: return "Пауза"
        case .merging: return "Сборка"
        case .verifying: return "Проверка"
        case .completed: return "Завершено"
        case .failed: return "Ошибка"
        case .canceled: return "Отменено"
        }
    }
}

public enum DownloadPriority: Int, Codable, CaseIterable, Comparable, Sendable {
    case low = 0
    case normal = 1
    case high = 2

    public static func < (lhs: DownloadPriority, rhs: DownloadPriority) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    public var displayName: String {
        switch self {
        case .low: return "Низкий"
        case .normal: return "Обычный"
        case .high: return "Высокий"
        }
    }
}

public struct SegmentProgress: Codable, Hashable, Sendable {
    public var index: Int
    public var start: Int64
    public var end: Int64
    public var downloaded: Int64
    public var fileName: String

    public init(index: Int, start: Int64, end: Int64, downloaded: Int64 = 0, fileName: String) {
        self.index = index
        self.start = start
        self.end = end
        self.downloaded = downloaded
        self.fileName = fileName
    }

    public var expectedBytes: Int64? {
        guard end >= start else { return nil }
        return end - start + 1
    }

    public var isComplete: Bool {
        guard let expectedBytes else { return downloaded > 0 }
        return downloaded >= expectedBytes
    }

    public var progress: Double {
        guard let expectedBytes, expectedBytes > 0 else { return 0 }
        return min(1, Double(downloaded) / Double(expectedBytes))
    }
}

public struct DownloadItem: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var url: URL
    public var fileName: String
    public var destinationDirectory: URL
    public var category: String
    public var status: DownloadStatus
    public var priority: DownloadPriority
    public var totalBytes: Int64?
    public var downloadedBytes: Int64
    public var supportsRanges: Bool
    public var segments: [SegmentProgress]
    public var partsRequested: Int
    public var createdAt: Date
    public var startedAt: Date?
    public var completedAt: Date?
    public var updatedAt: Date
    public var errorMessage: String?
    public var speedBytesPerSecond: Double
    public var etaSeconds: TimeInterval?
    public var customHeaders: [String: String]
    public var checksumSHA256: String?
    public var finalPath: URL?
    public var contentType: String?
    public var referrer: URL?
    public var externalProgressPercent: Double?
    public var usesCustomFileName: Bool?

    public init(
        id: UUID = UUID(),
        url: URL,
        fileName: String,
        destinationDirectory: URL,
        category: String = "Прочее",
        status: DownloadStatus = .waiting,
        priority: DownloadPriority = .normal,
        totalBytes: Int64? = nil,
        downloadedBytes: Int64 = 0,
        supportsRanges: Bool = false,
        segments: [SegmentProgress] = [],
        partsRequested: Int = 4,
        createdAt: Date = Date(),
        startedAt: Date? = nil,
        completedAt: Date? = nil,
        updatedAt: Date = Date(),
        errorMessage: String? = nil,
        speedBytesPerSecond: Double = 0,
        etaSeconds: TimeInterval? = nil,
        customHeaders: [String: String] = [:],
        checksumSHA256: String? = nil,
        finalPath: URL? = nil,
        contentType: String? = nil,
        referrer: URL? = nil,
        externalProgressPercent: Double? = nil,
        usesCustomFileName: Bool = false
    ) {
        self.id = id
        self.url = url
        self.fileName = fileName
        self.destinationDirectory = destinationDirectory
        self.category = category
        self.status = status
        self.priority = priority
        self.totalBytes = totalBytes
        self.downloadedBytes = downloadedBytes
        self.supportsRanges = supportsRanges
        self.segments = segments
        self.partsRequested = partsRequested
        self.createdAt = createdAt
        self.startedAt = startedAt
        self.completedAt = completedAt
        self.updatedAt = updatedAt
        self.errorMessage = errorMessage
        self.speedBytesPerSecond = speedBytesPerSecond
        self.etaSeconds = etaSeconds
        self.customHeaders = customHeaders
        self.checksumSHA256 = checksumSHA256
        self.finalPath = finalPath
        self.contentType = contentType
        self.referrer = referrer
        self.externalProgressPercent = externalProgressPercent
        self.usesCustomFileName = usesCustomFileName
    }

    public var progress: Double {
        if status == .completed { return 1 }
        if let externalProgressPercent {
            return min(1, max(0, externalProgressPercent / 100.0))
        }
        guard let totalBytes, totalBytes > 0 else { return 0 }
        return min(1, Double(downloadedBytes) / Double(totalBytes))
    }

    public mutating func progressExternally(percent: Double) {
        externalProgressPercent = min(100, max(0, percent))
    }

    public var canPause: Bool { status == .downloading }
    public var canResume: Bool { status.canStart }
    public var isFinished: Bool { status == .completed || status == .failed || status == .canceled }
}

public struct ScheduleSettings: Codable, Hashable, Sendable {
    public var isEnabled: Bool
    public var startHour: Int
    public var startMinute: Int
    public var endHour: Int
    public var endMinute: Int
    public var pauseOutsideWindow: Bool

    public init(
        isEnabled: Bool = false,
        startHour: Int = 2,
        startMinute: Int = 0,
        endHour: Int = 7,
        endMinute: Int = 0,
        pauseOutsideWindow: Bool = true
    ) {
        self.isEnabled = isEnabled
        self.startHour = startHour
        self.startMinute = startMinute
        self.endHour = endHour
        self.endMinute = endMinute
        self.pauseOutsideWindow = pauseOutsideWindow
    }
}

public struct AppSettings: Codable, Hashable, Sendable {
    public var maxConcurrentDownloads: Int
    public var defaultParts: Int
    public var maximumParts: Int
    public var downloadDirectory: URL
    public var useCategorySubfolders: Bool
    public var globalSpeedLimitBytesPerSecond: Int64
    public var monitorClipboard: Bool
    public var autoAddClipboardDownloads: Bool
    public var preventSleepWhileDownloading: Bool
    public var remoteControlEnabled: Bool
    public var remoteControlPort: Int
    public var categories: [String]
    public var schedule: ScheduleSettings
    public var minimumSegmentBytes: Int64

    public init(
        maxConcurrentDownloads: Int = 3,
        defaultParts: Int = 4,
        maximumParts: Int = 16,
        downloadDirectory: URL? = nil,
        useCategorySubfolders: Bool = true,
        globalSpeedLimitBytesPerSecond: Int64 = 0,
        monitorClipboard: Bool = true,
        autoAddClipboardDownloads: Bool = false,
        preventSleepWhileDownloading: Bool = true,
        remoteControlEnabled: Bool = true,
        remoteControlPort: Int = 46123,
        categories: [String] = ["Видео", "Музыка", "Программы", "Документы", "Архивы", "Прочее"],
        schedule: ScheduleSettings = ScheduleSettings(),
        minimumSegmentBytes: Int64 = 2 * 1024 * 1024
    ) {
        self.maxConcurrentDownloads = max(1, maxConcurrentDownloads)
        self.defaultParts = max(1, min(defaultParts, maximumParts))
        self.maximumParts = max(1, maximumParts)
        self.downloadDirectory = downloadDirectory ?? FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Downloads")
        self.useCategorySubfolders = useCategorySubfolders
        self.globalSpeedLimitBytesPerSecond = max(0, globalSpeedLimitBytesPerSecond)
        self.monitorClipboard = monitorClipboard
        self.autoAddClipboardDownloads = autoAddClipboardDownloads
        self.preventSleepWhileDownloading = preventSleepWhileDownloading
        self.remoteControlEnabled = remoteControlEnabled
        self.remoteControlPort = remoteControlPort
        self.categories = categories
        self.schedule = schedule
        self.minimumSegmentBytes = minimumSegmentBytes
    }
}

public struct PersistedState: Codable, Sendable {
    public var downloads: [DownloadItem]
    public var settings: AppSettings

    public init(downloads: [DownloadItem], settings: AppSettings) {
        self.downloads = downloads
        self.settings = settings
    }
}

public enum DownloadManagerError: LocalizedError {
    case invalidURL
    case missingDownload
    case invalidResponse
    case serverDoesNotSupportResume
    case mergeFailed
    case checksumMismatch
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .invalidURL: return "Некорректный URL"
        case .missingDownload: return "Загрузка не найдена"
        case .invalidResponse: return "Некорректный ответ сервера"
        case .serverDoesNotSupportResume: return "Сервер не поддерживает докачку"
        case .mergeFailed: return "Не удалось собрать файл"
        case .checksumMismatch: return "Контрольная сумма не совпадает"
        case .cancelled: return "Операция отменена"
        }
    }
}
