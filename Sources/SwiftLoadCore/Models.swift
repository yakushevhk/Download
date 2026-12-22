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

public enum DownloadSortOrder: String, Codable, CaseIterable, Hashable, Sendable {
    case created
    case name
    case size
    case progress
    case status
    case priority

    public var displayName: String {
        switch self {
        case .created: return "По дате"
        case .name: return "По имени"
        case .size: return "По размеру"
        case .progress: return "По прогрессу"
        case .status: return "По статусу"
        case .priority: return "По приоритету"
        }
    }
}

public enum CompletionAction: String, Codable, CaseIterable, Hashable, Sendable {
    case none
    case reveal
    case open

    public var displayName: String {
        switch self {
        case .none: return "Ничего не делать"
        case .reveal: return "Показать в Finder"
        case .open: return "Открыть файл"
        }
    }
}

public struct DownloadStatistics: Codable, Hashable, Sendable {
    public var totalBytesDownloaded: Int64
    public var completedDownloads: Int
    public var failedDownloads: Int
    public var lastCompletedAt: Date?

    public init(totalBytesDownloaded: Int64 = 0, completedDownloads: Int = 0, failedDownloads: Int = 0, lastCompletedAt: Date? = nil) {
        self.totalBytesDownloaded = max(0, totalBytesDownloaded)
        self.completedDownloads = max(0, completedDownloads)
        self.failedDownloads = max(0, failedDownloads)
        self.lastCompletedAt = lastCompletedAt
    }
}

public struct SpeedSample: Identifiable, Hashable, Sendable {
    public var id: Date { date }
    public var date: Date
    public var bytesPerSecond: Double

    public init(date: Date, bytesPerSecond: Double) {
        self.date = date
        self.bytesPerSecond = max(0, bytesPerSecond)
    }
}

public struct SegmentProgress: Codable, Hashable, Sendable {
    public var index: Int
    public var start: Int64
    public var end: Int64
    public var downloaded: Int64
    public var fileName: String
    public var completed: Bool

    public init(index: Int, start: Int64, end: Int64, downloaded: Int64 = 0, fileName: String, completed: Bool = false) {
        self.index = index
        self.start = start
        self.end = end
        self.downloaded = downloaded
        self.fileName = fileName
        self.completed = completed
    }

    private enum CodingKeys: String, CodingKey {
        case index
        case start
        case end
        case downloaded
        case fileName
        case completed
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        index = try container.decode(Int.self, forKey: .index)
        start = try container.decode(Int64.self, forKey: .start)
        end = try container.decode(Int64.self, forKey: .end)
        downloaded = try container.decode(Int64.self, forKey: .downloaded)
        fileName = try container.decode(String.self, forKey: .fileName)
        completed = try container.decodeIfPresent(Bool.self, forKey: .completed) ?? false
    }

    public var expectedBytes: Int64? {
        guard end >= start else { return nil }
        return end - start + 1
    }

    public var isComplete: Bool {
        if completed { return true }
        guard let expectedBytes else { return false }
        return downloaded >= expectedBytes
    }

    public var progress: Double {
        guard let expectedBytes, expectedBytes > 0 else { return 0 }
        return min(1, Double(downloaded) / Double(expectedBytes))
    }
}

public struct TorrentFileProgress: Codable, Hashable, Sendable {
    public var index: Int
    public var downloaded: Int64
    public var total: Int64
    public var selected: Bool
    public var path: String?

    public init(index: Int, downloaded: Int64, total: Int64, selected: Bool, path: String? = nil) {
        self.index = index
        self.downloaded = max(0, downloaded)
        self.total = max(0, total)
        self.selected = selected
        self.path = path
    }

    public var progress: Double {
        guard total > 0 else { return 0 }
        return min(1, Double(downloaded) / Double(total))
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
    public var speedLimitBytesPerSecond: Int64?
    public var torrentSelectedFileIndices: [Int]?
    public var preferredPlaybackFileIndex: Int?
    public var externalPeerCount: Int?
    public var externalPlaybackDownloadedBytes: Int64?
    public var externalPlaybackTotalBytes: Int64?
    public var externalDownloadKind: ExternalDownloadKind?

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
        usesCustomFileName: Bool = false,
        speedLimitBytesPerSecond: Int64? = nil,
        torrentSelectedFileIndices: [Int]? = nil,
        preferredPlaybackFileIndex: Int? = nil,
        externalPeerCount: Int? = nil,
        externalPlaybackDownloadedBytes: Int64? = nil,
        externalPlaybackTotalBytes: Int64? = nil,
        externalDownloadKind: ExternalDownloadKind? = nil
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
        self.speedLimitBytesPerSecond = speedLimitBytesPerSecond
        self.torrentSelectedFileIndices = torrentSelectedFileIndices
        self.preferredPlaybackFileIndex = preferredPlaybackFileIndex
        self.externalPeerCount = externalPeerCount
        self.externalPlaybackDownloadedBytes = externalPlaybackDownloadedBytes
        self.externalPlaybackTotalBytes = externalPlaybackTotalBytes
        self.externalDownloadKind = externalDownloadKind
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

public enum AppearanceMode: String, Codable, CaseIterable, Hashable, Sendable {
    case system
    case light
    case dark

    public var displayName: String {
        switch self {
        case .system: return "Как в системе"
        case .light: return "Светлая"
        case .dark: return "Тёмная"
        }
    }
}

public enum ProxyType: String, Codable, CaseIterable, Hashable, Sendable {
    case http
    case socks5

    public var displayName: String {
        switch self {
        case .http: return "HTTP/HTTPS"
        case .socks5: return "SOCKS5"
        }
    }
}

public struct ProxySettings: Codable, Hashable, Sendable {
    public var isEnabled: Bool
    public var type: ProxyType
    public var host: String
    public var port: Int

    public init(isEnabled: Bool = false, type: ProxyType = .http, host: String = "", port: Int = 8080) {
        self.isEnabled = isEnabled
        self.type = type
        self.host = host
        self.port = port
    }

    public var isValid: Bool {
        !host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && (1...65535).contains(port)
    }

    public var proxyURLString: String? {
        guard isEnabled, isValid else { return nil }
        let scheme = type == .socks5 ? "socks5h" : "http"
        return "\(scheme)://\(host):\(port)"
    }
}

public enum VideoDownloadFormat: String, Codable, CaseIterable, Hashable, Sendable {
    case best
    case mp4
    case p1080
    case p720
    case audio

    public var displayName: String {
        switch self {
        case .best: return "Лучшее качество"
        case .mp4: return "MP4"
        case .p1080: return "До 1080p"
        case .p720: return "До 720p"
        case .audio: return "Только аудио"
        }
    }

    public var ytDlpFormat: String {
        switch self {
        case .best: return "bestvideo+bestaudio/best"
        case .mp4: return "bestvideo[ext=mp4]+bestaudio[ext=m4a]/best[ext=mp4]/best"
        case .p1080: return "bestvideo[height<=1080]+bestaudio/best[height<=1080]/best"
        case .p720: return "bestvideo[height<=720]+bestaudio/best[height<=720]/best"
        case .audio: return "bestaudio/best"
        }
    }
}

public struct TorrentNetworkSettings: Codable, Hashable, Sendable {
    public var autoUpdateTrackers: Bool
    public var customTrackers: [String]
    public var trackerListURL: String
    public var torrentPort: Int
    public var dhtPort: Int
    public var enableUPnP: Bool
    public var enableNATpmp: Bool
    public var maxConnections: Int

    public init(
        autoUpdateTrackers: Bool = true,
        customTrackers: [String] = [],
        trackerListURL: String = "https://raw.githubusercontent.com/ngosang/trackerslist/master/trackers_best.txt",
        torrentPort: Int = 0,
        dhtPort: Int = 0,
        enableUPnP: Bool = true,
        enableNATpmp: Bool = true,
        maxConnections: Int = 55
    ) {
        self.autoUpdateTrackers = autoUpdateTrackers
        self.customTrackers = customTrackers
        self.trackerListURL = trackerListURL
        self.torrentPort = max(0, min(65535, torrentPort))
        self.dhtPort = max(0, min(65535, dhtPort))
        self.enableUPnP = enableUPnP
        self.enableNATpmp = enableNATpmp
        self.maxConnections = max(1, min(500, maxConnections))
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
    public var appearance: AppearanceMode
    public var compactRows: Bool
    public var showMenuBarSpeed: Bool
    public var proxy: ProxySettings
    public var showNotifications: Bool
    public var videoFormat: VideoDownloadFormat
    public var torrentSeedMinutes: Int
    public var autoCategorizeDownloads: Bool
    public var completionAction: CompletionAction
    public var sortOrder: DownloadSortOrder
    public var sortAscending: Bool
    public var torrentSequentialDownload: Bool
    public var videoWriteSubtitles: Bool
    public var videoWriteThumbnail: Bool
    public var httpUserAgent: String
    public var maxNetworkRetries: Int
    public var additionalVideoDomains: [String]
    public var torrentNetwork: TorrentNetworkSettings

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
        minimumSegmentBytes: Int64 = 2 * 1024 * 1024,
        appearance: AppearanceMode = .system,
        compactRows: Bool = false,
        showMenuBarSpeed: Bool = true,
        proxy: ProxySettings = ProxySettings(),
        showNotifications: Bool = true,
        videoFormat: VideoDownloadFormat = .best,
        torrentSeedMinutes: Int = 0,
        autoCategorizeDownloads: Bool = true,
        completionAction: CompletionAction = .none,
        sortOrder: DownloadSortOrder = .created,
        sortAscending: Bool = false,
        torrentSequentialDownload: Bool = true,
        videoWriteSubtitles: Bool = false,
        videoWriteThumbnail: Bool = false,
        httpUserAgent: String = NetworkClientIdentity.defaultUserAgent,
        maxNetworkRetries: Int = 8,
        additionalVideoDomains: [String] = [],
        torrentNetwork: TorrentNetworkSettings = TorrentNetworkSettings()
    ) {
        self.maxConcurrentDownloads = max(1, maxConcurrentDownloads)
        self.defaultParts = max(1, min(defaultParts, maximumParts))
        self.maximumParts = max(1, min(64, maximumParts))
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
        self.appearance = appearance
        self.compactRows = compactRows
        self.showMenuBarSpeed = showMenuBarSpeed
        self.proxy = proxy
        self.showNotifications = showNotifications
        self.videoFormat = videoFormat
        self.torrentSeedMinutes = max(0, torrentSeedMinutes)
        self.autoCategorizeDownloads = autoCategorizeDownloads
        self.completionAction = completionAction
        self.sortOrder = sortOrder
        self.sortAscending = sortAscending
        self.torrentSequentialDownload = torrentSequentialDownload
        self.videoWriteSubtitles = videoWriteSubtitles
        self.videoWriteThumbnail = videoWriteThumbnail
        self.httpUserAgent = NetworkClientIdentity.effectiveUserAgent(httpUserAgent)
        self.maxNetworkRetries = max(0, min(20, maxNetworkRetries))
        self.additionalVideoDomains = VideoPageDetector.normalizedDomains(additionalVideoDomains)
        self.torrentNetwork = torrentNetwork
    }

    private enum CodingKeys: String, CodingKey {
        case maxConcurrentDownloads
        case defaultParts
        case maximumParts
        case downloadDirectory
        case useCategorySubfolders
        case globalSpeedLimitBytesPerSecond
        case monitorClipboard
        case autoAddClipboardDownloads
        case preventSleepWhileDownloading
        case remoteControlEnabled
        case remoteControlPort
        case categories
        case schedule
        case minimumSegmentBytes
        case appearance
        case compactRows
        case showMenuBarSpeed
        case proxy
        case showNotifications
        case videoFormat
        case torrentSeedMinutes
        case autoCategorizeDownloads
        case completionAction
        case sortOrder
        case sortAscending
        case torrentSequentialDownload
        case videoWriteSubtitles
        case videoWriteThumbnail
        case httpUserAgent
        case maxNetworkRetries
        case additionalVideoDomains
        case torrentNetwork
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = AppSettings()
        self.init(
            maxConcurrentDownloads: try container.decodeIfPresent(Int.self, forKey: .maxConcurrentDownloads) ?? defaults.maxConcurrentDownloads,
            defaultParts: try container.decodeIfPresent(Int.self, forKey: .defaultParts) ?? defaults.defaultParts,
            maximumParts: try container.decodeIfPresent(Int.self, forKey: .maximumParts) ?? defaults.maximumParts,
            downloadDirectory: try container.decodeIfPresent(URL.self, forKey: .downloadDirectory) ?? defaults.downloadDirectory,
            useCategorySubfolders: try container.decodeIfPresent(Bool.self, forKey: .useCategorySubfolders) ?? defaults.useCategorySubfolders,
            globalSpeedLimitBytesPerSecond: try container.decodeIfPresent(Int64.self, forKey: .globalSpeedLimitBytesPerSecond) ?? defaults.globalSpeedLimitBytesPerSecond,
            monitorClipboard: try container.decodeIfPresent(Bool.self, forKey: .monitorClipboard) ?? defaults.monitorClipboard,
            autoAddClipboardDownloads: try container.decodeIfPresent(Bool.self, forKey: .autoAddClipboardDownloads) ?? defaults.autoAddClipboardDownloads,
            preventSleepWhileDownloading: try container.decodeIfPresent(Bool.self, forKey: .preventSleepWhileDownloading) ?? defaults.preventSleepWhileDownloading,
            remoteControlEnabled: try container.decodeIfPresent(Bool.self, forKey: .remoteControlEnabled) ?? defaults.remoteControlEnabled,
            remoteControlPort: try container.decodeIfPresent(Int.self, forKey: .remoteControlPort) ?? defaults.remoteControlPort,
            categories: try container.decodeIfPresent([String].self, forKey: .categories) ?? defaults.categories,
            schedule: try container.decodeIfPresent(ScheduleSettings.self, forKey: .schedule) ?? defaults.schedule,
            minimumSegmentBytes: try container.decodeIfPresent(Int64.self, forKey: .minimumSegmentBytes) ?? defaults.minimumSegmentBytes,
            appearance: try container.decodeIfPresent(AppearanceMode.self, forKey: .appearance) ?? defaults.appearance,
            compactRows: try container.decodeIfPresent(Bool.self, forKey: .compactRows) ?? defaults.compactRows,
            showMenuBarSpeed: try container.decodeIfPresent(Bool.self, forKey: .showMenuBarSpeed) ?? defaults.showMenuBarSpeed,
            proxy: try container.decodeIfPresent(ProxySettings.self, forKey: .proxy) ?? defaults.proxy,
            showNotifications: try container.decodeIfPresent(Bool.self, forKey: .showNotifications) ?? defaults.showNotifications,
            videoFormat: try container.decodeIfPresent(VideoDownloadFormat.self, forKey: .videoFormat) ?? defaults.videoFormat,
            torrentSeedMinutes: try container.decodeIfPresent(Int.self, forKey: .torrentSeedMinutes) ?? defaults.torrentSeedMinutes,
            autoCategorizeDownloads: try container.decodeIfPresent(Bool.self, forKey: .autoCategorizeDownloads) ?? defaults.autoCategorizeDownloads,
            completionAction: try container.decodeIfPresent(CompletionAction.self, forKey: .completionAction) ?? defaults.completionAction,
            sortOrder: try container.decodeIfPresent(DownloadSortOrder.self, forKey: .sortOrder) ?? defaults.sortOrder,
            sortAscending: try container.decodeIfPresent(Bool.self, forKey: .sortAscending) ?? defaults.sortAscending,
            torrentSequentialDownload: try container.decodeIfPresent(Bool.self, forKey: .torrentSequentialDownload) ?? defaults.torrentSequentialDownload,
            videoWriteSubtitles: try container.decodeIfPresent(Bool.self, forKey: .videoWriteSubtitles) ?? defaults.videoWriteSubtitles,
            videoWriteThumbnail: try container.decodeIfPresent(Bool.self, forKey: .videoWriteThumbnail) ?? defaults.videoWriteThumbnail,
            httpUserAgent: try container.decodeIfPresent(String.self, forKey: .httpUserAgent) ?? defaults.httpUserAgent,
            maxNetworkRetries: try container.decodeIfPresent(Int.self, forKey: .maxNetworkRetries) ?? defaults.maxNetworkRetries,
            additionalVideoDomains: try container.decodeIfPresent([String].self, forKey: .additionalVideoDomains) ?? defaults.additionalVideoDomains,
            torrentNetwork: try container.decodeIfPresent(TorrentNetworkSettings.self, forKey: .torrentNetwork) ?? defaults.torrentNetwork
        )
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(maxConcurrentDownloads, forKey: .maxConcurrentDownloads)
        try container.encode(defaultParts, forKey: .defaultParts)
        try container.encode(maximumParts, forKey: .maximumParts)
        try container.encode(downloadDirectory, forKey: .downloadDirectory)
        try container.encode(useCategorySubfolders, forKey: .useCategorySubfolders)
        try container.encode(globalSpeedLimitBytesPerSecond, forKey: .globalSpeedLimitBytesPerSecond)
        try container.encode(monitorClipboard, forKey: .monitorClipboard)
        try container.encode(autoAddClipboardDownloads, forKey: .autoAddClipboardDownloads)
        try container.encode(preventSleepWhileDownloading, forKey: .preventSleepWhileDownloading)
        try container.encode(remoteControlEnabled, forKey: .remoteControlEnabled)
        try container.encode(remoteControlPort, forKey: .remoteControlPort)
        try container.encode(categories, forKey: .categories)
        try container.encode(schedule, forKey: .schedule)
        try container.encode(minimumSegmentBytes, forKey: .minimumSegmentBytes)
        try container.encode(appearance, forKey: .appearance)
        try container.encode(compactRows, forKey: .compactRows)
        try container.encode(showMenuBarSpeed, forKey: .showMenuBarSpeed)
        try container.encode(proxy, forKey: .proxy)
        try container.encode(showNotifications, forKey: .showNotifications)
        try container.encode(videoFormat, forKey: .videoFormat)
        try container.encode(torrentSeedMinutes, forKey: .torrentSeedMinutes)
        try container.encode(autoCategorizeDownloads, forKey: .autoCategorizeDownloads)
        try container.encode(completionAction, forKey: .completionAction)
        try container.encode(sortOrder, forKey: .sortOrder)
        try container.encode(sortAscending, forKey: .sortAscending)
        try container.encode(torrentSequentialDownload, forKey: .torrentSequentialDownload)
        try container.encode(videoWriteSubtitles, forKey: .videoWriteSubtitles)
        try container.encode(videoWriteThumbnail, forKey: .videoWriteThumbnail)
        try container.encode(httpUserAgent, forKey: .httpUserAgent)
        try container.encode(maxNetworkRetries, forKey: .maxNetworkRetries)
        try container.encode(additionalVideoDomains, forKey: .additionalVideoDomains)
        try container.encode(torrentNetwork, forKey: .torrentNetwork)
    }
}

public struct PersistedState: Codable, Sendable {
    public var downloads: [DownloadItem]
    public var settings: AppSettings
    public var statistics: DownloadStatistics

    public init(downloads: [DownloadItem], settings: AppSettings, statistics: DownloadStatistics = DownloadStatistics()) {
        self.downloads = downloads
        self.settings = settings
        self.statistics = statistics
    }

    private enum CodingKeys: String, CodingKey {
        case downloads
        case settings
        case statistics
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        downloads = try container.decode([DownloadItem].self, forKey: .downloads)
        settings = try container.decode(AppSettings.self, forKey: .settings)
        statistics = try container.decodeIfPresent(DownloadStatistics.self, forKey: .statistics) ?? DownloadStatistics()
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
