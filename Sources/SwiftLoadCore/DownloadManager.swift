import Combine
import Foundation
#if canImport(AppKit)
import AppKit
#endif

@MainActor
public final class DownloadManager: ObservableObject {
    @Published public private(set) var downloads: [DownloadItem]
    @Published public var settings: AppSettings {
        didSet {
            if settings.globalSpeedLimitBytesPerSecond != oldValue.globalSpeedLimitBytesPerSecond {
                limiter.setLimit(settings.globalSpeedLimitBytesPerSecond)
                for item in downloads where externalProcesses[item.id] != nil {
                    sendExternalRateLimit(for: item)
                }
            }
            if settings.appearance != oldValue.appearance {
                applyAppearancePreference()
            }
            if settings.remoteControlEnabled != oldValue.remoteControlEnabled || settings.remoteControlPort != oldValue.remoteControlPort {
                configureRemoteControlServer()
            }
            if settings.torrentNetwork != oldValue.torrentNetwork {
                refreshTrackerListIfNeeded()
            }
            persistSoon()
            if settings.maxConcurrentDownloads != oldValue.maxConcurrentDownloads
                || settings.schedule != oldValue.schedule
                || settings.preventSleepWhileDownloading != oldValue.preventSleepWhileDownloading
                || settings.monitorClipboard != oldValue.monitorClipboard
                || settings.autoAddClipboardDownloads != oldValue.autoAddClipboardDownloads {
                timerTick()
            }
        }
    }
    @Published public private(set) var clipboardCandidate: URL?
    @Published public private(set) var statistics: DownloadStatistics
    @Published public private(set) var speedHistory: [SpeedSample] = []
    @Published public private(set) var speedHistories: [UUID: [SpeedSample]] = [:]
    @Published public private(set) var torrentFileProgress: [UUID: [TorrentFileProgress]] = [:]
    @Published public private(set) var torrentPieceMaps: [UUID: [Double]] = [:]

    public let store: DownloadStore
    private let limiter: BandwidthLimiter
    private var activeDownloaders: [UUID: [SegmentDownloader]] = [:]
    private var activeDownloadLimiters: [UUID: BandwidthLimiter] = [:]
    private var externalProcesses: [UUID: Process] = [:]
    private var externalOutputBuffers: [UUID: String] = [:]
    private var externalOutputLogs: [UUID: String] = [:]
    private var externalFinalPaths: [UUID: URL] = [:]
    private var externalStreamingURLs: [UUID: URL] = [:]
    private var externalControlInputs: [UUID: Pipe] = [:]
    private var externalOutputEOF: Set<UUID> = []
    private var externalTerminationEvents: [UUID: (token: UUID, exitCode: Int32)] = [:]
    private var ownedUnselectedTorrentArtifacts: [UUID: Set<String>] = [:]
    private var runTokens: [UUID: UUID] = [:]
    private var startingDownloads: Set<UUID> = []
    private var speedSamples: [UUID: [(date: Date, bytes: Int64)]] = [:]
    private var ftpProgressSamples: [UUID: (date: Date, bytes: Int64)] = [:]
    private var rateWindows: [UUID: (startedAt: Date, startingBytes: Int64)] = [:]
    private var retryCounts: [UUID: Int] = [:]
    private var retryTasks: [UUID: Task<Void, Never>] = [:]
    private var runtimeTimer: Timer?
    private var saveWorkItem: DispatchWorkItem?
    private var sleepActivity: NSObjectProtocol?
    private var lastPasteboardChangeCount = -1
    private var lastClipboardString: String?
    private var remoteControlServer: RemoteControlServer?
    private var mediaStreamingServer: MediaStreamingServer?
    private let mediaFileRegistry = MediaFileRegistry()

    public init(store: DownloadStore = DownloadStore(), startRuntimeServices: Bool = true) {
        self.store = store
        let state = store.load()
        self.settings = state.settings
        self.limiter = BandwidthLimiter(limitBytesPerSecond: state.settings.globalSpeedLimitBytesPerSecond)
        self.statistics = state.statistics
        self.downloads = []
        self.downloads = normalizeAfterLaunch(state.downloads)
        applyAppearancePreference()
        if startRuntimeServices {
            beginRuntimeServices()
        }
    }

    private func normalizeAfterLaunch(_ items: [DownloadItem]) -> [DownloadItem] {
        items.map { original in
            var item = original
            if item.status.isActive {
                item.status = item.downloadedBytes > 0 ? .paused : .waiting
            }
            if item.status != .completed {
                item = syncSegmentSizesFromDisk(item)
            }
            item.speedBytesPerSecond = 0
            item.etaSeconds = nil
            item.updatedAt = Date()
            return item
        }
    }

    private func beginRuntimeServices() {
        runtimeTimer?.invalidate()
        runtimeTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.timerTick()
            }
        }
        configureRemoteControlServer()
        refreshTrackerListIfNeeded()
        timerTick()
    }

    private func refreshTrackerListIfNeeded() {
        guard settings.torrentNetwork.autoUpdateTrackers else { return }
        let torrentNetwork = settings.torrentNetwork
        Task.detached(priority: .background) {
            await TorrentTrackerList.refreshIfNeeded(settings: torrentNetwork)
        }
    }

    private func configureRemoteControlServer() {
        guard settings.remoteControlEnabled else {
            remoteControlServer?.stop()
            remoteControlServer = nil
            return
        }
        if remoteControlServer?.port == settings.remoteControlPort { return }
        remoteControlServer?.stop()
        let server = RemoteControlServer(
            addDownload: { [weak self] options in
                guard let self else { throw DownloadManagerError.cancelled }
                let referrer = options.referrer.flatMap { URL(string: $0) }
                return try await self.addDownload(
                    urlString: options.url,
                    fileName: options.fileName,
                    category: options.category ?? "Прочее",
                    parts: options.parts,
                    startImmediately: true,
                    referrer: referrer,
                    headers: options.headers,
                    checksumSHA256: options.checksumSHA256,
                    speedLimitBytesPerSecond: options.speedLimitBytesPerSecond
                )
            },
            listDownloads: { [weak self] in
                guard let self else { throw DownloadManagerError.cancelled }
                let downloads = await self.downloads.map { item in
                    var copy = item
                    copy.customHeaders = copy.customHeaders.mapValues { _ in "•••" }
                    return copy
                }
                let data = try JSONEncoder().encode(downloads)
                return String(data: data, encoding: .utf8) ?? "[]"
            },
            performAction: { [weak self] id, action in
                guard let self else { throw DownloadManagerError.cancelled }
                switch action {
                case "pause": await self.pauseDownload(id: id)
                case "resume": await self.startDownload(id: id)
                case "cancel": await self.cancelDownload(id: id)
                case "restart": await self.restartDownload(id: id)
                default: throw DownloadManagerError.invalidResponse
                }
            },
            getStatistics: { [weak self] in
                guard let self else { throw DownloadManagerError.cancelled }
                let stats = await self.statistics
                let speed = await self.totalSpeedBytesPerSecond
                let allDownloads = await self.downloads
                let active = allDownloads.filter { $0.status.isActive }.count
                let snapshot = await self.connectionSnapshot()
                let object: [String: Any] = [
                    "totalBytesDownloaded": stats.totalBytesDownloaded,
                    "completedDownloads": stats.completedDownloads,
                    "failedDownloads": stats.failedDownloads,
                    "currentSpeedBytesPerSecond": speed,
                    "activeDownloads": active,
                    "waitingDownloads": allDownloads.filter { $0.status == .waiting }.count,
                    "pausedDownloads": allDownloads.filter { $0.status == .paused }.count,
                    "activeConnections": snapshot.connections,
                    "torrentPeers": snapshot.torrentPeers
                ]
                let data = try JSONSerialization.data(withJSONObject: object)
                return String(data: data, encoding: .utf8) ?? "{}"
            },
            getDiagnostics: { [weak self] in
                guard let self else { throw DownloadManagerError.cancelled }
                let settings = await self.settings
                let allDownloads = await self.downloads
                let snapshot = await self.connectionSnapshot()
                let report = await NetworkDiagnostics.run(
                    settings: settings,
                    activeDownloads: allDownloads.filter { $0.status.isActive }.count,
                    activeConnections: snapshot.connections,
                    torrentPeers: snapshot.torrentPeers,
                    includeSpeedTest: true
                )
                return report.jsonString()
            },
            getStreamURL: { [weak self] id in
                guard let self else { return nil }
                if let local = await self.streamingURL(for: id) { return local }
                guard let item = await self.downloads.first(where: { $0.id == id }) else { return nil }
                let settings = await self.settings
                guard item.externalDownloadKind == .video || VideoPageDetector.isVideoPage(item.url, additionalDomains: settings.additionalVideoDomains) else { return nil }
                return try? await VideoStreamResolver.resolve(url: item.url, proxy: settings.proxy, userAgent: settings.httpUserAgent, customHeaders: item.customHeaders)
            }
        )
        try? server.start(port: UInt16(clamping: settings.remoteControlPort))
        remoteControlServer = server
    }

    private func connectionSnapshot() -> (connections: Int, torrentPeers: Int) {
        let nativeConnections = activeDownloaders.values.reduce(0) { $0 + $1.count }
        let externalConnections = externalProcesses.count
        let peers = downloads.compactMap(\.externalPeerCount).reduce(0, +)
        return (nativeConnections + externalConnections, peers)
    }

    private func applyAppearancePreference() {
        #if canImport(AppKit)
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        switch settings.appearance {
        case .system:
            NSApp.appearance = nil
        case .light:
            NSApp.appearance = NSAppearance(named: .aqua)
        case .dark:
            NSApp.appearance = NSAppearance(named: .darkAqua)
        }
        #endif
    }

    private func timerTick() {
        enforceScheduleIfNeeded()
        resetStaleSpeeds()
        refreshFTPProgress()
        checkClipboard()
        processQueue()
        updateSleepPrevention()
        recordSpeedSample()
    }


    private func refreshFTPProgress() {
        let now = Date()
        var activeIDs = Set<UUID>()
        for index in downloads.indices {
            let item = downloads[index]
            guard item.status == .downloading,
                  externalKind(for: item) == .ftp,
                  externalProcesses[item.id] != nil else { continue }
            activeIDs.insert(item.id)
            let temporary = ExternalDownloadLauncher.ftpTemporaryFileURL(for: item.id, destination: item.destinationDirectory)
            guard let sizeNumber = try? FileManager.default.attributesOfItem(atPath: temporary.path)[.size] as? NSNumber else { continue }
            let length = max(0, sizeNumber.int64Value)
            let previous = ftpProgressSamples[item.id] ?? (date: now, bytes: length)
            let elapsed = max(0.001, now.timeIntervalSince(previous.date))
            if length != previous.bytes {
                downloads[index].speedBytesPerSecond = Double(max(0, length - previous.bytes)) / elapsed
            } else if elapsed > 2 {
                downloads[index].speedBytesPerSecond = 0
            }
            downloads[index].downloadedBytes = length
            ftpProgressSamples[item.id] = (date: now, bytes: length)
        }
        for id in Array(ftpProgressSamples.keys) where !activeIDs.contains(id) {
            ftpProgressSamples.removeValue(forKey: id)
        }
    }

    public var totalSpeedBytesPerSecond: Double {
        downloads.filter { $0.status == .downloading }.reduce(0) { $0 + $1.speedBytesPerSecond }
    }

    private static let mediaExtensions: Set<String> = [
        "mp4", "m4v", "mov", "mkv", "avi", "webm", "mpg", "mpeg",
        "mp3", "m4a", "aac", "flac", "wav", "ogg", "opus"
    ]

    public static func isMediaFileExtension(_ pathExtension: String) -> Bool {
        mediaExtensions.contains(pathExtension.lowercased())
    }

    public func canStream(_ item: DownloadItem) -> Bool {
        let kind = externalKind(for: item)
        if kind == .magnet || kind == .video { return true }
        if Self.isMediaFileExtension(item.url.pathExtension) { return true }
        if let finalPath = item.finalPath, Self.isMediaFileExtension(finalPath.pathExtension) { return true }
        return false
    }

    public func streamingURL(for id: UUID) -> URL? {
        if let item = downloads.first(where: { $0.id == id }),
           item.status == .downloading,
           let url = externalStreamingURLs[id] {
            return url
        }
        guard let item = downloads.first(where: { $0.id == id }),
              let fileURL = playbackFileURL(for: item),
              let server = ensureMediaStreamingServer() else { return nil }
        mediaFileRegistry.set(fileURL, for: id)
        return server.streamingURL(for: id)
    }

    public func playbackFileURL(for item: DownloadItem) -> URL? {
        if let finalPath = item.finalPath {
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: finalPath.path, isDirectory: &isDirectory) {
                if !isDirectory.boolValue, Self.mediaExtensions.contains(finalPath.pathExtension.lowercased()) {
                    return finalPath
                }
                if isDirectory.boolValue, let torrentCandidate = torrentPlaybackFile(for: item, rootOverride: finalPath, requireExists: true) {
                    return torrentCandidate
                }
                if isDirectory.boolValue, let media = largestMediaFile(in: finalPath) {
                    return media
                }
            }
        }

        if item.url.isFileURL, item.url.pathExtension.lowercased() == "torrent",
           let candidate = torrentPlaybackFile(for: item, rootOverride: nil, requireExists: true) {
            return candidate
        }

        guard externalKind(for: item) == .magnet || externalKind(for: item) == .video else { return nil }
        return recentlyModifiedMediaFile(in: item.destinationDirectory, since: item.startedAt ?? item.createdAt)
    }

    private func torrentPlaybackFile(for item: DownloadItem, rootOverride: URL?, requireExists: Bool) -> URL? {
        guard item.url.isFileURL,
              let metadata = try? TorrentMetadataParser.parse(fileAt: item.url) else { return nil }
        let selected = item.torrentSelectedFileIndices.map(Set.init)
        let candidates = metadata.files.enumerated()
            .filter { index, file in
                (selected?.contains(index) ?? true) && Self.mediaExtensions.contains(URL(fileURLWithPath: file.path).pathExtension.lowercased())
            }
            .sorted { lhs, rhs in
                let lhsPreferred = lhs.offset == item.preferredPlaybackFileIndex
                let rhsPreferred = rhs.offset == item.preferredPlaybackFileIndex
                if lhsPreferred != rhsPreferred { return lhsPreferred }
                return lhs.element.size > rhs.element.size
            }
        guard !candidates.isEmpty else { return nil }
        let roots = [rootOverride, item.destinationDirectory.appendingPathComponent(metadata.name, isDirectory: true), item.destinationDirectory].compactMap { $0 }
        for (_, file) in candidates {
            for root in roots {
                let candidate = root.appendingPathComponent(file.path)
                if !requireExists || FileManager.default.fileExists(atPath: candidate.path) {
                    return candidate
                }
            }
        }
        return nil
    }

    private func largestMediaFile(in root: URL) -> URL? {
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey], options: [.skipsHiddenFiles]) else { return nil }
        var best: (url: URL, size: Int)?
        for case let url as URL in enumerator {
            guard Self.mediaExtensions.contains(url.pathExtension.lowercased()),
                  let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true else { continue }
            let size = values.fileSize ?? 0
            if size > (best?.size ?? -1) {
                best = (url, size)
            }
        }
        return best?.url
    }

    private func recentlyModifiedMediaFile(in root: URL, since date: Date) -> URL? {
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey], options: [.skipsHiddenFiles]) else { return nil }
        var best: (url: URL, size: Int, modified: Date)?
        let cutoff = date.addingTimeInterval(-15)
        for case let url as URL in enumerator {
            guard Self.mediaExtensions.contains(url.pathExtension.lowercased()),
                  let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]),
                  values.isRegularFile == true,
                  let modified = values.contentModificationDate,
                  modified >= cutoff else { continue }
            let size = values.fileSize ?? 0
            if size > (best?.size ?? -1) {
                best = (url, size, modified)
            }
        }
        return best?.url
    }

    private func ensureMediaStreamingServer() -> MediaStreamingServer? {
        if mediaStreamingServer == nil {
            mediaStreamingServer = MediaStreamingServer(fileResolver: { [mediaFileRegistry] id in
                mediaFileRegistry.url(for: id)
            })
        }
        guard let server = mediaStreamingServer else { return nil }
        if server.port != nil { return server }
        for candidatePort in UInt16(46124)...UInt16(46134) {
            do {
                try server.start(port: candidatePort)
                return server
            } catch {
                continue
            }
        }
        return nil
    }

    private func appendSpeedSample(_ bytesPerSecond: Double, for id: UUID, at date: Date = Date()) {
        var samples = speedHistories[id] ?? []
        let sample = SpeedSample(date: date, bytesPerSecond: bytesPerSecond)
        if let last = samples.last, date.timeIntervalSince(last.date) < 1 {
            samples[samples.count - 1] = SpeedSample(date: last.date, bytesPerSecond: bytesPerSecond)
        } else {
            samples.append(sample)
        }
        speedHistories[id] = samples.filter { date.timeIntervalSince($0.date) <= 180 }
    }

    private func recordSpeedSample() {
        let now = Date()
        speedHistory.append(SpeedSample(date: now, bytesPerSecond: totalSpeedBytesPerSecond))
        speedHistory = speedHistory.filter { now.timeIntervalSince($0.date) <= 180 }
        for (id, samples) in speedHistories {
            speedHistories[id] = samples.filter { now.timeIntervalSince($0.date) <= 180 }
        }
    }

    // MARK: - Adding and metadata

    @discardableResult
    public func addDownload(
        urlString: String,
        fileName requestedFileName: String? = nil,
        category: String = "Прочее",
        parts requestedParts: Int? = nil,
        priority: DownloadPriority = .normal,
        startImmediately: Bool = true,
        referrer: URL? = nil,
        headers: [String: String] = [:],
        checksumSHA256: String? = nil,
        speedLimitBytesPerSecond: Int64? = nil,
        probeMetadata: Bool = true
    ) async throws -> UUID {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard URLHelpers.isDownloadableURL(trimmed), let url = URL(string: trimmed) else {
            throw DownloadManagerError.invalidURL
        }

        let effectiveCategory = effectiveCategory(for: url, requestedCategory: category)
        let destination = destinationDirectory(for: effectiveCategory)
        try URLHelpers.ensureDirectory(destination)
        let fileName = URLHelpers.sanitizedFileName(requestedFileName?.isEmpty == false ? requestedFileName! : URLHelpers.fileName(from: url))
        var item = DownloadItem(
            url: url,
            fileName: fileName,
            destinationDirectory: destination,
            category: effectiveCategory,
            priority: priority,
            partsRequested: max(1, min(requestedParts ?? settings.defaultParts, settings.maximumParts)),
            customHeaders: HTTPHeaderSupport.sanitizedHeaders(headers),
            checksumSHA256: checksumSHA256?.lowercased(),
            referrer: referrer,
            usesCustomFileName: requestedFileName?.isEmpty == false,
            speedLimitBytesPerSecond: speedLimitBytesPerSecond,
            externalDownloadKind: detectedExternalKind(for: url)
        )
        if !startImmediately {
            item.status = .paused
        } else if settings.schedule.isEnabled && !ScheduleEvaluator.isWithinWindow(settings: settings.schedule) {
            item.status = .scheduled
        } else {
            item.status = .waiting
        }

        downloads.insert(item, at: 0)
        if clipboardCandidate?.absoluteString == url.absoluteString {
            clipboardCandidate = nil
        }
        persistSoon()

        if probeMetadata, externalKind(for: item) == nil {
            try? await refreshProbe(id: item.id)
        }
        if startImmediately {
            processQueue()
        }
        return item.id
    }

    @discardableResult
    public func addTorrentFile(at sourceURL: URL, category: String = "Прочее", priority: DownloadPriority = .normal, selectedFileIndices: [Int]? = nil, preferredPlaybackFileIndex: Int? = nil, speedLimitBytesPerSecond: Int64? = nil, startImmediately: Bool = true) async throws -> UUID {
        guard sourceURL.isFileURL,
              sourceURL.pathExtension.lowercased() == "torrent",
              FileManager.default.fileExists(atPath: sourceURL.path) else {
            throw DownloadManagerError.invalidURL
        }

        let id = UUID()
        let torrentsDirectory = store.stateURL
            .deletingLastPathComponent()
            .appendingPathComponent("Torrents", isDirectory: true)
        try URLHelpers.ensureDirectory(torrentsDirectory)
        let storedURL = torrentsDirectory.appendingPathComponent("\(id.uuidString).torrent")
        try? FileManager.default.removeItem(at: storedURL)
        try FileManager.default.copyItem(at: sourceURL, to: storedURL)

        let destination = destinationDirectory(for: category)
        try URLHelpers.ensureDirectory(destination)
        let sortedSelection = selectedFileIndices?.sorted()
        let torrentPayloadBytes = try? TorrentMetadataParser.parse(fileAt: storedURL).size(forFileIndices: sortedSelection)
        var item = DownloadItem(
            id: id,
            url: storedURL,
            fileName: URLHelpers.sanitizedFileName(sourceURL.deletingPathExtension().lastPathComponent),
            destinationDirectory: destination,
            category: category,
            priority: priority,
            totalBytes: torrentPayloadBytes,
            speedLimitBytesPerSecond: speedLimitBytesPerSecond,
            torrentSelectedFileIndices: sortedSelection,
            preferredPlaybackFileIndex: preferredPlaybackFileIndex,
            externalDownloadKind: .magnet
        )
        if !startImmediately {
            item.status = .paused
        } else if settings.schedule.isEnabled && !ScheduleEvaluator.isWithinWindow(settings: settings.schedule) {
            item.status = .scheduled
        }
        downloads.insert(item, at: 0)
        saveNow()
        if startImmediately {
            processQueue()
        }
        return id
    }

    public func refreshProbe(id: UUID) async throws {
        guard let index = downloads.firstIndex(where: { $0.id == id }) else { throw DownloadManagerError.missingDownload }
        let item = downloads[index]
        var headers = item.customHeaders
        if let referrer = item.referrer {
            headers["Referer"] = referrer.absoluteString
        }
        let probe = try await URLProber.probe(url: item.url, headers: headers, proxy: settings.proxy, userAgent: settings.httpUserAgent)
        guard let currentIndex = downloads.firstIndex(where: { $0.id == id }) else { throw DownloadManagerError.missingDownload }
        var updated = downloads[currentIndex]
        updated.url = probe.finalURL
        updated.totalBytes = probe.totalBytes
        updated.supportsRanges = probe.supportsRanges
        updated.contentType = probe.contentType
        if updated.usesCustomFileName != true,
           !probe.suggestedFileName.isEmpty,
           probe.suggestedFileName != URLHelpers.fileName(from: item.url) {
            updated.fileName = probe.suggestedFileName
        }
        updated.updatedAt = Date()
        downloads[currentIndex] = updated
        persistSoon()
    }

    public func replaceDownloadURL(id: UUID, urlString: String) async throws {
        guard let index = downloads.firstIndex(where: { $0.id == id }) else { throw DownloadManagerError.missingDownload }
        let original = downloads[index]
        guard original.status.canStart || original.status == .canceled else { throw DownloadManagerError.invalidResponse }
        guard externalKind(for: original) == nil else { throw DownloadManagerError.invalidResponse }

        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard URLHelpers.isDownloadableURL(trimmed), let replacementURL = URL(string: trimmed) else {
            throw DownloadManagerError.invalidURL
        }
        cancelRetry(for: id)

        var headers = original.customHeaders
        if let referrer = original.referrer {
            headers["Referer"] = referrer.absoluteString
        }
        let probe = try await URLProber.probe(url: replacementURL, headers: headers, proxy: settings.proxy, userAgent: settings.httpUserAgent)
        guard let currentIndex = downloads.firstIndex(where: { $0.id == id }) else { throw DownloadManagerError.missingDownload }
        var updated = downloads[currentIndex]
        guard updated.status.canStart || updated.status == .canceled else { throw DownloadManagerError.invalidResponse }

        let canReuseProgress = (updated.segments.isEmpty && updated.downloadedBytes == 0) ||
            (!updated.segments.isEmpty && probe.supportsRanges && probe.totalBytes != nil && probe.totalBytes == updated.totalBytes)
        if !canReuseProgress {
            deleteTemporaryFiles(for: updated)
            updated.segments = []
            updated.downloadedBytes = 0
        } else {
            updated = syncSegmentSizesFromDisk(updated)
        }

        updated.url = probe.finalURL
        updated.totalBytes = probe.totalBytes
        updated.supportsRanges = probe.supportsRanges
        updated.contentType = probe.contentType
        updated.errorMessage = nil
        updated.speedBytesPerSecond = 0
        updated.etaSeconds = nil
        if updated.status == .failed || updated.status == .canceled {
            updated.status = .waiting
        }
        updated.updatedAt = Date()
        downloads[currentIndex] = updated
        saveNow()
        processQueue()
    }

    private func effectiveCategory(for url: URL, requestedCategory: String) -> String {
        guard settings.autoCategorizeDownloads, requestedCategory == "Прочее" else { return requestedCategory }
        if VideoPageDetector.isVideoPage(url, additionalDomains: settings.additionalVideoDomains), settings.categories.contains("Видео") { return "Видео" }
        let ext = url.pathExtension.lowercased()
        let inferred: String?
        switch ext {
        case "mp4", "mkv", "avi", "mov", "webm", "m4v", "mpg", "mpeg": inferred = "Видео"
        case "mp3", "flac", "m4a", "aac", "wav", "ogg", "opus": inferred = "Музыка"
        case "dmg", "pkg", "app", "exe", "msi": inferred = "Программы"
        case "pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "txt", "rtf", "epub": inferred = "Документы"
        case "zip", "rar", "7z", "tar", "gz", "bz2", "xz", "iso": inferred = "Архивы"
        default: inferred = nil
        }
        if let inferred, settings.categories.contains(inferred) { return inferred }
        return requestedCategory
    }

    public func destinationDirectory(for category: String) -> URL {
        if settings.useCategorySubfolders {
            return settings.downloadDirectory.appendingPathComponent(URLHelpers.sanitizedFileName(category), isDirectory: true)
        }
        return settings.downloadDirectory
    }

    // MARK: - Queue and control

    public func processQueue() {
        guard ScheduleEvaluator.isWithinWindow(settings: settings.schedule) else { return }
        let activeCount = downloads.filter { $0.status.isActive }.count + startingDownloads.count
        var availableSlots = max(0, settings.maxConcurrentDownloads - activeCount)
        guard availableSlots > 0 else { return }

        let candidates = downloads
            .filter { ($0.status == .waiting || $0.status == .scheduled) && retryTasks[$0.id] == nil }
            .sorted {
                if $0.priority != $1.priority { return $0.priority > $1.priority }
                return $0.createdAt < $1.createdAt
            }

        for candidate in candidates {
            guard availableSlots > 0 else { break }
            guard !startingDownloads.contains(candidate.id) else { continue }
            availableSlots -= 1
            let id = candidate.id
            startingDownloads.insert(id)
            Task { @MainActor in
                await self.startDownload(id: id, alreadyReserved: true)
            }
        }
    }

    public func startDownload(id: UUID) async {
        await startDownload(id: id, alreadyReserved: false)
    }

    private func startDownload(id: UUID, alreadyReserved: Bool) async {
        if !alreadyReserved {
            guard !startingDownloads.contains(id) else { return }
        }
        if !alreadyReserved {
            startingDownloads.insert(id)
        }
        defer { startingDownloads.remove(id) }
        guard ScheduleEvaluator.isWithinWindow(settings: settings.schedule) else {
            markScheduled(id)
            return
        }
        guard let initialIndex = downloads.firstIndex(where: { $0.id == id }) else { return }
        guard downloads[initialIndex].status.canStart else { return }
        if failForInsufficientDiskSpace(at: initialIndex) { return }

        if let kind = externalKind(for: downloads[initialIndex]) {
            startExternalDownload(id: id, index: initialIndex, kind: kind)
            return
        }

        if downloads[initialIndex].totalBytes == nil {
            try? await refreshProbe(id: id)
        }
        guard let index = downloads.firstIndex(where: { $0.id == id }) else { return }
        guard downloads[index].status.canStart else { return }
        if failForInsufficientDiskSpace(at: index) { return }

        var item = syncSegmentSizesFromDisk(downloads[index])
        item.segments = makeSegmentsIfNeeded(for: item)
        item.downloadedBytes = item.segments.reduce(0) { $0 + $1.downloaded }
        item.status = .downloading
        item.startedAt = item.startedAt ?? Date()
        item.errorMessage = nil
        item.speedBytesPerSecond = 0
        item.etaSeconds = nil
        item.updatedAt = Date()
        downloads[index] = item
        saveNow()

        let token = UUID()
        runTokens[id] = token
        speedSamples[id] = []
        rateWindows[id] = (startedAt: Date(), startingBytes: item.downloadedBytes)

        let effectiveLimiter = BandwidthLimiter(limitBytesPerSecond: item.speedLimitBytesPerSecond ?? 0, parent: limiter)
        activeDownloadLimiters[id] = effectiveLimiter
        var downloaders: [SegmentDownloader] = []
        for segment in item.segments where !segment.isComplete {
            var requestHeaders = item.customHeaders
            if let referrer = item.referrer {
                requestHeaders["Referer"] = referrer.absoluteString
            }
            let downloader = SegmentDownloader(
                segment: segment,
                url: item.url,
                headers: requestHeaders,
                limiter: effectiveLimiter,
                proxy: settings.proxy,
                userAgent: settings.httpUserAgent,
                progressHandler: { [weak self] delta in
                    Task { @MainActor in
                        self?.handleProgress(downloadID: id, segmentIndex: segment.index, delta: delta, token: token)
                    }
                },
                completionHandler: { [weak self] result in
                    Task { @MainActor in
                        self?.handleSegmentCompletion(downloadID: id, segmentIndex: segment.index, result: result, token: token)
                    }
                }
            )
            downloaders.append(downloader)
        }
        activeDownloaders[id] = downloaders
        updateSleepPrevention()

        if downloaders.isEmpty {
            await mergeDownload(id: id, token: token)
        } else {
            downloaders.forEach { $0.start() }
        }
    }

    private func failForInsufficientDiskSpace(at index: Int) -> Bool {
        let item = syncSegmentSizesFromDisk(downloads[index])
        guard let totalBytes = item.totalBytes else { return false }
        let remainingBytes = max(0, totalBytes - item.downloadedBytes)
        guard remainingBytes > 0 else { return false }
        guard !URLHelpers.hasEnoughDiskSpace(at: item.destinationDirectory, requiredBytes: remainingBytes) else { return false }

        let freeBytes = URLHelpers.freeDiskSpaceBytes(at: item.destinationDirectory) ?? 0
        downloads[index].status = .failed
        downloads[index].errorMessage = "Недостаточно места: нужно ещё \(ByteFormat.string(remainingBytes)), свободно \(ByteFormat.string(freeBytes)). Освободите место и запустите загрузку снова."
        downloads[index].speedBytesPerSecond = 0
        downloads[index].etaSeconds = nil
        downloads[index].updatedAt = Date()
        saveNow()
        processQueue()
        return true
    }

    public func pauseDownload(id: UUID) {
        guard let index = downloads.firstIndex(where: { $0.id == id }) else { return }
        guard downloads[index].status == .downloading else { return }
        cancelRetry(for: id)
        runTokens.removeValue(forKey: id)
        let downloaders = activeDownloaders.removeValue(forKey: id) ?? []
        downloaders.forEach { $0.pause() }
        stopExternalProcess(id: id)
        downloads[index] = syncSegmentSizesFromDisk(downloads[index])
        downloads[index].status = .paused
        downloads[index].speedBytesPerSecond = 0
        downloads[index].etaSeconds = nil
        downloads[index].externalPeerCount = nil
        downloads[index].updatedAt = Date()
        speedSamples.removeValue(forKey: id)
        rateWindows.removeValue(forKey: id)
        activeDownloadLimiters.removeValue(forKey: id)
        saveNow()
        updateSleepPrevention()
        processQueue()
    }

    public func cancelDownload(id: UUID) {
        guard let index = downloads.firstIndex(where: { $0.id == id }) else { return }
        cancelRetry(for: id)
        runTokens.removeValue(forKey: id)
        let downloaders = activeDownloaders.removeValue(forKey: id) ?? []
        downloaders.forEach { $0.pause() }
        stopExternalProcess(id: id)
        downloads[index] = syncSegmentSizesFromDisk(downloads[index])
        deleteTemporaryFiles(for: downloads[index])
        deleteExternalTemporaryFiles(for: downloads[index])
        ownedUnselectedTorrentArtifacts.removeValue(forKey: id)
        downloads[index].status = .canceled
        downloads[index].speedBytesPerSecond = 0
        downloads[index].etaSeconds = nil
        downloads[index].externalPeerCount = nil
        downloads[index].updatedAt = Date()
        speedSamples.removeValue(forKey: id)
        rateWindows.removeValue(forKey: id)
        activeDownloadLimiters.removeValue(forKey: id)
        saveNow()
        updateSleepPrevention()
        processQueue()
    }

    public func removeDownload(id: UUID, deleteFile: Bool = false) {
        if let index = downloads.firstIndex(where: { $0.id == id }) {
            cancelRetry(for: id)
            runTokens.removeValue(forKey: id)
            let downloaders = activeDownloaders.removeValue(forKey: id) ?? []
            downloaders.forEach { $0.pause() }
            stopExternalProcess(id: id)
            deleteTemporaryFiles(for: downloads[index])
            deleteExternalTemporaryFiles(for: downloads[index])
            ownedUnselectedTorrentArtifacts.removeValue(forKey: id)
            if deleteFile, let finalPath = downloads[index].finalPath {
                try? FileManager.default.removeItem(at: finalPath)
            }
            downloads.remove(at: index)
            speedSamples.removeValue(forKey: id)
            rateWindows.removeValue(forKey: id)
            activeDownloadLimiters.removeValue(forKey: id)
            saveNow()
            updateSleepPrevention()
        }
    }

    public func restartDownload(id: UUID) {
        guard let index = downloads.firstIndex(where: { $0.id == id }) else { return }
        cancelRetry(for: id)
        runTokens.removeValue(forKey: id)
        let downloaders = activeDownloaders.removeValue(forKey: id) ?? []
        downloaders.forEach { $0.pause() }
        stopExternalProcess(id: id)
        deleteTemporaryFiles(for: downloads[index])
        deleteExternalTemporaryFiles(for: downloads[index])
        downloads[index].segments = downloads[index].segments.map {
            SegmentProgress(index: $0.index, start: $0.start, end: $0.end, downloaded: 0, fileName: $0.fileName)
        }
        downloads[index].downloadedBytes = 0
        downloads[index].finalPath = nil
        downloads[index].completedAt = nil
        downloads[index].status = .waiting
        downloads[index].errorMessage = nil
        downloads[index].speedBytesPerSecond = 0
        downloads[index].etaSeconds = nil
        downloads[index].updatedAt = Date()
        saveNow()
        processQueue()
    }

    public func pauseAll() {
        for item in downloads where item.status == .downloading {
            pauseDownload(id: item.id)
        }
    }

    public func resumeAll() {
        for item in downloads where item.status.canStart {
            let id = item.id
            Task { @MainActor in await self.startDownload(id: id) }
        }
    }

    public func setPriority(_ priority: DownloadPriority, for id: UUID) {
        guard let index = downloads.firstIndex(where: { $0.id == id }) else { return }
        downloads[index].priority = priority
        downloads[index].updatedAt = Date()
        persistSoon()
        processQueue()
    }

    @discardableResult
    public func toggleTorrentFileSelection(index fileIndex: Int, for id: UUID) -> Bool {
        guard let itemIndex = downloads.firstIndex(where: { $0.id == id }) else { return false }
        let item = downloads[itemIndex]
        guard !item.status.isActive, item.status != .completed else { return false }

        var fileSizes: [Int: Int64] = [:]
        let runtimeFiles = torrentFileProgress[id] ?? []
        if !runtimeFiles.isEmpty {
            fileSizes = Dictionary(uniqueKeysWithValues: runtimeFiles.map { ($0.index, $0.total) })
        } else if item.url.isFileURL, item.url.pathExtension.lowercased() == "torrent",
                  let metadata = try? TorrentMetadataParser.parse(fileAt: item.url) {
            fileSizes = Dictionary(uniqueKeysWithValues: metadata.files.enumerated().map { ($0.offset, $0.element.size) })
        }
        let allIndices = fileSizes.keys.sorted()
        guard !allIndices.isEmpty, fileSizes[fileIndex] != nil else { return false }

        var selected = Set(item.torrentSelectedFileIndices ?? allIndices)
        if selected.contains(fileIndex) {
            guard selected.count > 1 else { return false }
            selected.remove(fileIndex)
        } else {
            selected.insert(fileIndex)
        }
        let sorted = selected.sorted()
        downloads[itemIndex].torrentSelectedFileIndices = sorted.count == allIndices.count ? nil : sorted
        downloads[itemIndex].totalBytes = sorted.reduce(Int64(0)) { $0 + (fileSizes[$1] ?? 0) }
        if !runtimeFiles.isEmpty {
            downloads[itemIndex].downloadedBytes = sorted.reduce(Int64(0)) { partial, index in
                partial + (runtimeFiles.first(where: { $0.index == index })?.downloaded ?? 0)
            }
        }
        downloads[itemIndex].updatedAt = Date()
        persistSoon()
        return true
    }

    public func setCategory(_ category: String, for id: UUID) {
        guard let index = downloads.firstIndex(where: { $0.id == id }) else { return }
        downloads[index].category = category
        if downloads[index].finalPath == nil {
            downloads[index].destinationDirectory = destinationDirectory(for: category)
        }
        downloads[index].updatedAt = Date()
        persistSoon()
    }

    public func setSpeedLimit(bytesPerSecond: Int64?, for id: UUID) {
        guard let index = downloads.firstIndex(where: { $0.id == id }) else { return }
        if let bytesPerSecond, bytesPerSecond > 0 {
            downloads[index].speedLimitBytesPerSecond = bytesPerSecond
        } else {
            downloads[index].speedLimitBytesPerSecond = nil
        }
        downloads[index].updatedAt = Date()
        activeDownloadLimiters[id]?.setLimit(downloads[index].speedLimitBytesPerSecond ?? 0)
        sendExternalRateLimit(for: downloads[index])
        persistSoon()
    }

    private func sendExternalRateLimit(for item: DownloadItem) {
        guard let input = externalControlInputs[item.id] else { return }
        let rate: Int64
        if let perDownloadLimit = item.speedLimitBytesPerSecond, perDownloadLimit > 0 {
            rate = perDownloadLimit
        } else if settings.globalSpeedLimitBytesPerSecond > 0 {
            rate = settings.globalSpeedLimitBytesPerSecond
        } else {
            rate = -1
        }
        guard let data = "{\"type\":\"setDownloadLimit\",\"rate\":\(rate)}\n".data(using: .utf8) else { return }
        try? input.fileHandleForWriting.write(contentsOf: data)
    }

    public func clearFinished(statuses: Set<DownloadStatus>) {
        let ids = downloads.filter { statuses.contains($0.status) }.map(\.id)
        ids.forEach { removeDownload(id: $0) }
    }

    public func resetStatistics() {
        statistics = DownloadStatistics()
        saveNow()
    }

    public func externalOutputLog(for id: UUID) -> String {
        externalOutputLogs[id] ?? ""
    }

    public func externalFinalPath(for id: UUID) -> URL? {
        externalFinalPaths[id]
    }

    private func externalKind(for item: DownloadItem) -> ExternalDownloadKind? {
        item.externalDownloadKind ?? detectedExternalKind(for: item.url)
    }

    private func detectedExternalKind(for url: URL) -> ExternalDownloadKind? {
        if url.scheme?.lowercased() == "magnet" { return .magnet }
        if url.isFileURL, url.pathExtension.lowercased() == "torrent" { return .magnet }
        if url.scheme?.lowercased() == "ftp" { return .ftp }
        if VideoPageDetector.isVideoPage(url, additionalDomains: settings.additionalVideoDomains) { return .video }
        return nil
    }

    private func startExternalDownload(id: UUID, index: Int, kind: ExternalDownloadKind) {
        var item = downloads[index]
        item.status = .downloading
        item.startedAt = item.startedAt ?? Date()
        item.errorMessage = nil
        item.speedBytesPerSecond = 0
        item.etaSeconds = nil
        item.updatedAt = Date()
        downloads[index] = item
        saveNow()

        let token = UUID()
        runTokens[id] = token
        externalOutputBuffers[id] = ""
        externalOutputLogs[id] = ""
        externalOutputEOF.remove(id)
        externalTerminationEvents.removeValue(forKey: id)
        externalFinalPaths.removeValue(forKey: id)
        prepareUnselectedTorrentArtifactOwnership(for: item, kind: kind)

        do {
            let externalRateLimit: Int64?
            if let perDownloadLimit = item.speedLimitBytesPerSecond, perDownloadLimit > 0 {
                externalRateLimit = perDownloadLimit
            } else if settings.globalSpeedLimitBytesPerSecond > 0 {
                externalRateLimit = settings.globalSpeedLimitBytesPerSecond
            } else {
                externalRateLimit = nil
            }
            let effectiveTrackers = TorrentTrackerList.mergedTrackers(
                customTrackers: settings.torrentNetwork.customTrackers,
                includeUpdatedList: settings.torrentNetwork.autoUpdateTrackers
            )
            let (process, pipe, controlInput) = try ExternalDownloadLauncher.launch(kind: kind, url: item.url, destination: item.destinationDirectory, fileName: item.fileName, downloadID: item.id, proxy: settings.proxy, videoFormat: settings.videoFormat, torrentSeedMinutes: settings.torrentSeedMinutes, torrentSequentialDownload: settings.torrentSequentialDownload, videoWriteSubtitles: settings.videoWriteSubtitles, videoWriteThumbnail: settings.videoWriteThumbnail, torrentSelectedFileIndices: item.torrentSelectedFileIndices, preferredPlaybackFileIndex: item.preferredPlaybackFileIndex, rateLimitBytesPerSecond: externalRateLimit, userAgent: settings.httpUserAgent, customHeaders: item.customHeaders, trackers: effectiveTrackers, torrentNetwork: settings.torrentNetwork)
            externalProcesses[id] = process
            externalControlInputs[id] = controlInput
            let outputHandle = pipe.fileHandleForReading
            DispatchQueue.global(qos: .utility).async { [weak self] in
                while true {
                    let data = outputHandle.availableData
                    if data.isEmpty { break }
                    guard let text = String(data: data, encoding: .utf8) else { continue }
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated {
                            self?.consumeExternalOutput(text, downloadID: id, token: token)
                        }
                    }
                }
                try? outputHandle.close()
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        self?.markExternalOutputEOF(downloadID: id, token: token)
                    }
                }
            }
            process.terminationHandler = { [weak self] process in
                let exitCode = process.terminationStatus
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        self?.markExternalTermination(downloadID: id, token: token, exitCode: exitCode)
                    }
                }
            }
        } catch {
            cancelRetry(for: id)
            runTokens.removeValue(forKey: id)
            downloads[index].status = .failed
            downloads[index].errorMessage = error.localizedDescription
            downloads[index].updatedAt = Date()
            saveNow()
        }
        updateSleepPrevention()
    }

    private func consumeExternalOutput(_ text: String, downloadID: UUID, token: UUID) {
        guard runTokens[downloadID] == token,
              let index = downloads.firstIndex(where: { $0.id == downloadID }) else { return }
        var log = (externalOutputLogs[downloadID] ?? "") + text.replacingOccurrences(of: "\r", with: "\n")
        if log.count > 8192 {
            log = String(log.suffix(8192))
        }
        externalOutputLogs[downloadID] = log

        var buffer = (externalOutputBuffers[downloadID] ?? "") + text
        var lines: [String] = []
        while let range = buffer.rangeOfCharacter(from: CharacterSet(charactersIn: "\r\n")) {
            lines.append(String(buffer[..<range.lowerBound]))
            buffer = String(buffer[range.upperBound...])
        }
        externalOutputBuffers[downloadID] = buffer

        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if let progress = ExternalOutputParser.parseProgress(line) {
                if let total = progress.totalBytes,
                   !(downloads[index].url.pathExtension.lowercased() == "torrent" && downloads[index].totalBytes != nil) {
                    downloads[index].totalBytes = total
                }
                if let downloaded = progress.downloadedBytes {
                    downloads[index].downloadedBytes = downloaded
                } else if let total = downloads[index].totalBytes {
                    downloads[index].downloadedBytes = Int64(Double(total) * progress.percent / 100.0)
                }
                downloads[index].progressExternally(percent: progress.percent)
                downloads[index].externalPeerCount = progress.peerCount
                downloads[index].externalPlaybackDownloadedBytes = progress.playbackDownloadedBytes
                downloads[index].externalPlaybackTotalBytes = progress.playbackTotalBytes
                if !progress.fileProgress.isEmpty {
                    torrentFileProgress[downloadID] = progress.fileProgress
                }
                if !progress.pieceMap.isEmpty {
                    torrentPieceMaps[downloadID] = progress.pieceMap
                }
                if let speed = progress.speedBytesPerSecond {
                    downloads[index].speedBytesPerSecond = speed
                    appendSpeedSample(speed, for: downloadID)
                    if let total = downloads[index].totalBytes, speed > 0 {
                        downloads[index].etaSeconds = Double(max(0, total - downloads[index].downloadedBytes)) / speed
                    }
                }
                downloads[index].updatedAt = Date()
            }
            if let path = ExternalOutputParser.parseFinalPath(line) {
                externalFinalPaths[downloadID] = URL(fileURLWithPath: path)
            }
            if let streamURL = ExternalOutputParser.parseStreamURL(line) {
                externalStreamingURLs[downloadID] = streamURL
            }
            if ExternalOutputParser.parseDone(line) {
                completeExternalDownload(downloadID: downloadID)
            }
        }
        persistSoon()
    }

    func prepareUnselectedTorrentArtifactOwnership(for item: DownloadItem, kind: ExternalDownloadKind) {
        guard kind == .magnet,
              ownedUnselectedTorrentArtifacts[item.id] == nil,
              item.url.pathExtension.lowercased() == "torrent",
              let selectedIndices = item.torrentSelectedFileIndices,
              let metadata = try? TorrentMetadataParser.parse(fileAt: item.url) else { return }
        let root = item.destinationDirectory.appendingPathComponent(metadata.name, isDirectory: true).standardizedFileURL
        let rootPath = root.path
        var ownedPaths = Set<String>()
        for (index, file) in metadata.files.enumerated() where !selectedIndices.contains(index) {
            guard !file.path.isEmpty else { continue }
            let candidate = root.appendingPathComponent(file.path).standardizedFileURL
            guard candidate.path.hasPrefix(rootPath + "/"),
                  !FileManager.default.fileExists(atPath: candidate.path) else { continue }
            ownedPaths.insert(candidate.path)
        }
        ownedUnselectedTorrentArtifacts[item.id] = ownedPaths
    }

    func removeUnselectedTorrentFiles(for item: DownloadItem) {
        guard let ownedArtifacts = ownedUnselectedTorrentArtifacts[item.id],
              item.url.pathExtension.lowercased() == "torrent",
              let selectedIndices = item.torrentSelectedFileIndices,
              let finalPath = item.finalPath,
              let metadata = try? TorrentMetadataParser.parse(fileAt: item.url) else { return }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: finalPath.path, isDirectory: &isDirectory), isDirectory.boolValue else { return }
        let rootPath = finalPath.standardizedFileURL.path
        for (index, file) in metadata.files.enumerated() where !selectedIndices.contains(index) {
            guard !file.path.isEmpty else { continue }
            let candidate = finalPath.appendingPathComponent(file.path).standardizedFileURL
            let candidatePath = candidate.path
            guard candidatePath.hasPrefix(rootPath + "/"), ownedArtifacts.contains(candidatePath) else { continue }
            try? FileManager.default.removeItem(at: candidate)
        }
    }

    private func completeExternalDownload(downloadID: UUID) {
        guard let index = downloads.firstIndex(where: { $0.id == downloadID }),
              downloads[index].status != .completed,
              downloads[index].status != .verifying else { return }
        if validateExternalChecksumIfNeeded(downloadID: downloadID, index: index) { return }
        finishExternalDownload(downloadID: downloadID)
    }

    private func validateExternalChecksumIfNeeded(downloadID: UUID, index: Int) -> Bool {
        guard let expectedSHA = downloads[index].checksumSHA256?.lowercased(), !expectedSHA.isEmpty else { return false }
        var candidate = externalFinalPaths[downloadID] ?? downloads[index].destinationDirectory.appendingPathComponent(downloads[index].fileName)
        if externalKind(for: downloads[index]) == .ftp {
            candidate = ExternalDownloadLauncher.ftpTemporaryFileURL(for: downloads[index].id, destination: downloads[index].destinationDirectory)
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: candidate.path, isDirectory: &isDirectory), !isDirectory.boolValue else { return false }

        downloads[index].status = .verifying
        downloads[index].finalPath = candidate
        downloads[index].updatedAt = Date()
        saveNow()
        Task { @MainActor [weak self] in
            let result: Result<String, Error> = await Task.detached(priority: .utility) {
                do {
                    return .success(try URLHelpers.sha256(fileAt: candidate).lowercased())
                } catch {
                    return .failure(error)
                }
            }.value
            guard let self,
                  let failedIndex = self.downloads.firstIndex(where: { $0.id == downloadID }),
                  self.downloads[failedIndex].status == .verifying else { return }
            switch result {
            case .success(let actualSHA) where actualSHA == expectedSHA:
                self.finishExternalDownload(downloadID: downloadID)
            case .success:
                self.failExternalChecksumValidation(downloadID: downloadID, message: DownloadManagerError.checksumMismatch.localizedDescription)
            case .failure(let error):
                self.failExternalChecksumValidation(downloadID: downloadID, message: error.localizedDescription)
            }
        }
        return true
    }

    private func failExternalChecksumValidation(downloadID: UUID, message: String) {
        guard let index = downloads.firstIndex(where: { $0.id == downloadID }) else { return }
        deleteExternalTemporaryFiles(for: downloads[index])
        downloads[index].status = .failed
        downloads[index].errorMessage = message
        downloads[index].speedBytesPerSecond = 0
        downloads[index].etaSeconds = nil
        downloads[index].updatedAt = Date()
        recordTerminalStatistics(for: downloads[index])
        if settings.showNotifications {
            DownloadNotifier.notifyCompletion(fileName: downloads[index].fileName, errorMessage: message)
        }
        externalOutputBuffers.removeValue(forKey: downloadID)
        externalOutputLogs.removeValue(forKey: downloadID)
        externalFinalPaths.removeValue(forKey: downloadID)
        ownedUnselectedTorrentArtifacts.removeValue(forKey: downloadID)
        saveNow()
        updateSleepPrevention()
        processQueue()
    }

    private func finalizeFTPOutput(downloadID: UUID, index: Int) -> Bool {
        let item = downloads[index]
        let temporary = ExternalDownloadLauncher.ftpTemporaryFileURL(for: item.id, destination: item.destinationDirectory)
        guard FileManager.default.fileExists(atPath: temporary.path) else { return true }
        let finalURL = URLHelpers.uniqueFileURL(for: item.destinationDirectory, fileName: item.fileName)
        do {
            try FileManager.default.moveItem(at: temporary, to: finalURL)
            downloads[index].finalPath = finalURL
            externalFinalPaths[downloadID] = finalURL
            return true
        } catch {
            downloads[index].status = .failed
            downloads[index].errorMessage = error.localizedDescription
            downloads[index].updatedAt = Date()
            recordTerminalStatistics(for: downloads[index])
            saveNow()
            updateSleepPrevention()
            processQueue()
            return false
        }
    }

    private func finishExternalDownload(downloadID: UUID) {
        guard let index = downloads.firstIndex(where: { $0.id == downloadID }) else { return }
        if externalKind(for: downloads[index]) == .ftp, !finalizeFTPOutput(downloadID: downloadID, index: index) { return }
        guard let index = downloads.firstIndex(where: { $0.id == downloadID }) else { return }
        downloads[index].status = .completed
        downloads[index].completedAt = Date()
        downloads[index].errorMessage = nil
        if let parsedPath = externalFinalPaths[downloadID] {
            downloads[index].finalPath = parsedPath
        } else {
            let expectedPath = downloads[index].destinationDirectory.appendingPathComponent(downloads[index].fileName)
            if FileManager.default.fileExists(atPath: expectedPath.path) {
                downloads[index].finalPath = expectedPath
            }
        }
        removeUnselectedTorrentFiles(for: downloads[index])
        ownedUnselectedTorrentArtifacts.removeValue(forKey: downloadID)
        if let finalPath = downloads[index].finalPath {
            var size = URLHelpers.recursiveFileSize(at: finalPath)
            if downloads[index].url.pathExtension.lowercased() == "torrent",
               let selectedIndices = downloads[index].torrentSelectedFileIndices,
               let metadata = try? TorrentMetadataParser.parse(fileAt: downloads[index].url) {
                size = metadata.size(forFileIndices: selectedIndices)
            }
            if size > 0 {
                downloads[index].totalBytes = size
                downloads[index].downloadedBytes = size
            }
        } else if downloads[index].totalBytes == nil {
            downloads[index].totalBytes = downloads[index].downloadedBytes
        }
        downloads[index].progressExternally(percent: 100)
        downloads[index].speedBytesPerSecond = 0
        downloads[index].etaSeconds = nil
        downloads[index].updatedAt = Date()
        recordTerminalStatistics(for: downloads[index])
        performCompletionAction(for: downloads[index])
        if settings.showNotifications {
            DownloadNotifier.notifyCompletion(fileName: downloads[index].fileName)
        }
        externalOutputBuffers.removeValue(forKey: downloadID)
        externalOutputLogs.removeValue(forKey: downloadID)
        externalFinalPaths.removeValue(forKey: downloadID)
        saveNow()
        updateSleepPrevention()
    }

    private func markExternalOutputEOF(downloadID: UUID, token: UUID) {
        guard runTokens[downloadID] == token else { return }
        if let trailing = externalOutputBuffers[downloadID], !trailing.isEmpty {
            externalOutputBuffers[downloadID] = ""
            consumeExternalOutput(trailing + "\n", downloadID: downloadID, token: token)
        }
        externalOutputEOF.insert(downloadID)
        finalizeExternalTerminationIfReady(downloadID: downloadID, token: token)
    }

    private func markExternalTermination(downloadID: UUID, token: UUID, exitCode: Int32) {
        guard runTokens[downloadID] == token else { return }
        externalTerminationEvents[downloadID] = (token: token, exitCode: exitCode)
        finalizeExternalTerminationIfReady(downloadID: downloadID, token: token)
    }

    private func finalizeExternalTerminationIfReady(downloadID: UUID, token: UUID) {
        guard externalOutputEOF.contains(downloadID),
              let event = externalTerminationEvents[downloadID],
              event.token == token else { return }
        externalOutputEOF.remove(downloadID)
        externalTerminationEvents.removeValue(forKey: downloadID)
        handleExternalTermination(downloadID: downloadID, token: token, exitCode: event.exitCode)
    }

    private func handleExternalTermination(downloadID: UUID, token: UUID, exitCode: Int32) {
        guard runTokens[downloadID] == token,
              let index = downloads.firstIndex(where: { $0.id == downloadID }) else { return }
        externalProcesses.removeValue(forKey: downloadID)
        runTokens.removeValue(forKey: downloadID)

        if exitCode == 0 {
            completeExternalDownload(downloadID: downloadID)
        } else if downloads[index].status != .completed {
            downloads[index].status = .failed
            let outputTail = (externalOutputLogs[downloadID] ?? "")
                .split(separator: "\n")
                .map(String.init)
                .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                .suffix(3)
                .joined(separator: " ")
            downloads[index].errorMessage = outputTail.isEmpty ? "Внешний загрузчик завершился с кодом \(exitCode)" : outputTail
            downloads[index].speedBytesPerSecond = 0
            downloads[index].etaSeconds = nil
            downloads[index].updatedAt = Date()
            recordTerminalStatistics(for: downloads[index])
            if settings.showNotifications {
                DownloadNotifier.notifyCompletion(fileName: downloads[index].fileName, errorMessage: downloads[index].errorMessage)
            }
        }
        externalOutputBuffers.removeValue(forKey: downloadID)
        externalOutputLogs.removeValue(forKey: downloadID)
        externalFinalPaths.removeValue(forKey: downloadID)
        externalStreamingURLs.removeValue(forKey: downloadID)
        if let input = externalControlInputs.removeValue(forKey: downloadID) {
            try? input.fileHandleForWriting.close()
        }
        saveNow()
        updateSleepPrevention()
        processQueue()
    }

    private func stopExternalProcess(id: UUID) {
        externalProcesses.removeValue(forKey: id)?.terminate()
        externalOutputEOF.remove(id)
        externalTerminationEvents.removeValue(forKey: id)
        externalOutputBuffers.removeValue(forKey: id)
        externalOutputLogs.removeValue(forKey: id)
        externalFinalPaths.removeValue(forKey: id)
        externalStreamingURLs.removeValue(forKey: id)
        if let input = externalControlInputs.removeValue(forKey: id) {
            try? input.fileHandleForWriting.close()
        }
    }

    private func markScheduled(_ id: UUID) {
        guard let index = downloads.firstIndex(where: { $0.id == id }), downloads[index].status.canStart else { return }
        downloads[index].status = .scheduled
        downloads[index].updatedAt = Date()
        persistSoon()
    }

    private func enforceScheduleIfNeeded() {
        guard settings.schedule.isEnabled,
              settings.schedule.pauseOutsideWindow,
              !ScheduleEvaluator.isWithinWindow(settings: settings.schedule) else { return }
        for item in downloads where item.status == .downloading {
            pauseDownload(id: item.id)
            markScheduled(item.id)
        }
    }

    // MARK: - Segments

    private func makeSegmentsIfNeeded(for item: DownloadItem) -> [SegmentProgress] {
        if !item.segments.isEmpty {
            return item.segments.sorted { $0.index < $1.index }
        }

        guard let total = item.totalBytes, total > 0 else {
            return [SegmentProgress(index: 0, start: 0, end: -1, fileName: segmentFileName(for: item.id, index: 0))]
        }

        let canSplit = item.supportsRanges && total >= settings.minimumSegmentBytes && item.partsRequested > 1
        guard canSplit else {
            return [SegmentProgress(index: 0, start: 0, end: total - 1, fileName: segmentFileName(for: item.id, index: 0))]
        }

        let partCount = max(1, min(item.partsRequested, settings.maximumParts))
        let baseSize = total / Int64(partCount)
        let remainder = total % Int64(partCount)
        var segments: [SegmentProgress] = []
        var start: Int64 = 0
        for index in 0..<partCount {
            let size = baseSize + (Int64(index) < remainder ? 1 : 0)
            guard size > 0 else { continue }
            let end = start + size - 1
            segments.append(SegmentProgress(index: index, start: start, end: end, fileName: segmentFileName(for: item.id, index: index)))
            start = end + 1
        }
        return segments
    }

    private func segmentFileName(for id: UUID, index: Int) -> String {
        "\(id.uuidString).part\(String(format: "%03d", index))"
    }

    private func syncSegmentSizesFromDisk(_ item: DownloadItem) -> DownloadItem {
        var updated = item
        updated.segments = item.segments.map { segment in
            var copy = segment
            let url = SegmentDownloader.segmentFileURL(for: segment)
            guard let number = try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber else {
                copy.downloaded = 0
                copy.completed = false
                return copy
            }
            var diskSize = max(0, number.int64Value)
            let persistedDownloaded = max(0, copy.downloaded)
            if copy.completed {
                let expectedBytes = copy.expectedBytes
                let validLength = diskSize == persistedDownloaded && (expectedBytes == nil || persistedDownloaded == expectedBytes)
                copy.downloaded = validLength ? diskSize : 0
                copy.completed = validLength
                return copy
            }
            let trustedSize = min(persistedDownloaded, copy.expectedBytes ?? Int64.max)
            if diskSize > trustedSize,
               let handle = try? FileHandle(forWritingTo: url) {
                try? handle.truncate(atOffset: UInt64(max(0, trustedSize)))
                try? handle.close()
                diskSize = trustedSize
            }
            copy.downloaded = min(diskSize, trustedSize)
            return copy
        }.sorted { $0.index < $1.index }
        if !updated.segments.isEmpty {
            updated.downloadedBytes = updated.segments.reduce(0) { $0 + $1.downloaded }
        }
        return updated
    }

    private func deleteTemporaryFiles(for item: DownloadItem) {
        for segment in item.segments {
            try? FileManager.default.removeItem(at: SegmentDownloader.segmentFileURL(for: segment))
        }
    }

    private func deleteExternalTemporaryFiles(for item: DownloadItem) {
        try? FileManager.default.removeItem(at: ExternalDownloadLauncher.ftpTemporaryFileURL(for: item.id, destination: item.destinationDirectory))
    }

    // MARK: - Progress and completion

    private func handleProgress(downloadID: UUID, segmentIndex: Int, delta: Int64, token: UUID) {
        guard runTokens[downloadID] == token else { return }
        guard let itemIndex = downloads.firstIndex(where: { $0.id == downloadID }),
              let segmentPosition = downloads[itemIndex].segments.firstIndex(where: { $0.index == segmentIndex }) else { return }

        downloads[itemIndex].segments[segmentPosition].downloaded += delta
        downloads[itemIndex].downloadedBytes += delta
        downloads[itemIndex].updatedAt = Date()

        let now = Date()
        var samples = speedSamples[downloadID] ?? []
        samples.append((date: now, bytes: delta))
        samples = samples.filter { now.timeIntervalSince($0.date) <= 5 }
        speedSamples[downloadID] = samples
        if rateWindows[downloadID] == nil {
            rateWindows[downloadID] = (startedAt: now, startingBytes: downloads[itemIndex].downloadedBytes - delta)
        }
        if let window = rateWindows[downloadID] {
            let elapsed = max(0.1, now.timeIntervalSince(window.startedAt))
            var speed = Double(max(0, downloads[itemIndex].downloadedBytes - window.startingBytes)) / elapsed
            if settings.globalSpeedLimitBytesPerSecond > 0 {
                speed = min(speed, Double(settings.globalSpeedLimitBytesPerSecond))
            }
            if let perDownloadLimit = downloads[itemIndex].speedLimitBytesPerSecond, perDownloadLimit > 0 {
                speed = min(speed, Double(perDownloadLimit))
            }
            downloads[itemIndex].speedBytesPerSecond = speed
            appendSpeedSample(speed, for: downloadID, at: now)
            if let total = downloads[itemIndex].totalBytes, speed > 0 {
                let remaining = max(0, total - downloads[itemIndex].downloadedBytes)
                downloads[itemIndex].etaSeconds = Double(remaining) / speed
            }
        }
        persistSoon()
    }

    private func handleSegmentCompletion(downloadID: UUID, segmentIndex: Int, result: Result<SegmentProgress, Error>, token: UUID) {
        guard runTokens[downloadID] == token else { return }
        guard let itemIndex = downloads.firstIndex(where: { $0.id == downloadID }) else { return }

        switch result {
        case .success(let segment):
            if let segmentPosition = downloads[itemIndex].segments.firstIndex(where: { $0.index == segmentIndex }) {
                let oldDownloaded = downloads[itemIndex].segments[segmentPosition].downloaded
                downloads[itemIndex].segments[segmentPosition] = segment
                downloads[itemIndex].downloadedBytes += max(0, segment.downloaded - oldDownloaded)
            }
            if downloads[itemIndex].segments.allSatisfy({ $0.isComplete }) {
                Task { @MainActor in
                    await self.mergeDownload(id: downloadID, token: token)
                }
            }
        case .failure(let error):
            if case DownloadManagerError.cancelled = error, downloads[itemIndex].status == .paused {
                return
            }
            runTokens.removeValue(forKey: downloadID)
            let downloaders = activeDownloaders.removeValue(forKey: downloadID) ?? []
            downloaders.forEach { $0.pause() }
            downloads[itemIndex] = syncSegmentSizesFromDisk(downloads[itemIndex])
            downloads[itemIndex].speedBytesPerSecond = 0
            downloads[itemIndex].etaSeconds = nil
            downloads[itemIndex].updatedAt = Date()
            speedSamples.removeValue(forKey: downloadID)
            rateWindows.removeValue(forKey: downloadID)
            activeDownloadLimiters.removeValue(forKey: downloadID)

            let nsError = error as NSError
            let serverIgnoredRanges = nsError.domain == "SwiftLoad.HTTP" && nsError.code == 200
            if (error as? DownloadManagerError) == .serverDoesNotSupportResume || (serverIgnoredRanges && downloads[itemIndex].segments.contains { $0.index == segmentIndex && $0.start > 0 }) {
                deleteTemporaryFiles(for: downloads[itemIndex])
                downloads[itemIndex].segments = []
                downloads[itemIndex].supportsRanges = false
                downloads[itemIndex].downloadedBytes = 0
                downloads[itemIndex].status = .waiting
                downloads[itemIndex].errorMessage = "Сервер не выполняет Range-запросы. Переключено на один поток"
                saveNow()
                Task { @MainActor in
                    await self.startDownload(id: downloadID)
                }
                return
            }

            let maxRetries = settings.maxNetworkRetries
            if shouldRetry(error), (retryCounts[downloadID] ?? 0) < maxRetries {
                let attempt = (retryCounts[downloadID] ?? 0) + 1
                retryCounts[downloadID] = attempt
                downloads[itemIndex].status = .waiting
                downloads[itemIndex].errorMessage = "\(error.localizedDescription). Автоматический повтор \(attempt)/\(maxRetries)"
                saveNow()
                scheduleRetry(downloadID: downloadID, attempt: attempt)
            } else {
                retryCounts.removeValue(forKey: downloadID)
                downloads[itemIndex].status = .failed
                downloads[itemIndex].errorMessage = error.localizedDescription
                recordTerminalStatistics(for: downloads[itemIndex])
                saveNow()
                updateSleepPrevention()
                processQueue()
            }
        }
    }

    private func cancelRetry(for id: UUID) {
        retryTasks.removeValue(forKey: id)?.cancel()
        retryCounts.removeValue(forKey: id)
    }

    private func shouldRetry(_ error: Error) -> Bool {
        if error is DownloadManagerError { return false }
        let nsError = error as NSError
        if nsError.domain == "SwiftLoad.HTTP" {
            switch nsError.code {
            case 400, 401, 403, 404, 405, 410, 416:
                return false
            default:
                return true
            }
        }
        return true
    }

    private func scheduleRetry(downloadID: UUID, attempt: Int) {
        retryTasks.removeValue(forKey: downloadID)?.cancel()
        let delay = min(16.0, 0.5 * pow(2.0, Double(attempt - 1)))
        retryTasks[downloadID] = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            retryTasks.removeValue(forKey: downloadID)
            guard downloads.first(where: { $0.id == downloadID })?.status == .waiting else { return }
            await startDownload(id: downloadID)
        }
    }

    private func mergeDownload(id: UUID, token: UUID) async {
        guard runTokens[id] == token,
              let index = downloads.firstIndex(where: { $0.id == id }),
              downloads[index].status == .downloading else { return }

        downloads[index].status = .merging
        downloads[index].speedBytesPerSecond = 0
        downloads[index].etaSeconds = nil
        downloads[index].updatedAt = Date()
        let itemToMerge = downloads[index]
        persistSoon()

        do {
            let finalURL = try await Task.detached(priority: .utility) {
                try Self.mergeSegments(for: itemToMerge)
            }.value

            guard runTokens[id] == token,
                  let completedIndex = downloads.firstIndex(where: { $0.id == id }) else {
                try? FileManager.default.removeItem(at: finalURL)
                return
            }
            downloads[completedIndex].status = .completed
            downloads[completedIndex].finalPath = finalURL
            downloads[completedIndex].completedAt = Date()
            downloads[completedIndex].updatedAt = Date()
            downloads[completedIndex].errorMessage = nil
            downloads[completedIndex].downloadedBytes = downloads[completedIndex].totalBytes ?? downloads[completedIndex].downloadedBytes
            downloads[completedIndex].progressIfNeededAfterCompletion()
            recordTerminalStatistics(for: downloads[completedIndex])
            performCompletionAction(for: downloads[completedIndex])
        } catch {
            guard let failedIndex = downloads.firstIndex(where: { $0.id == id }) else { return }
            downloads[failedIndex].status = .failed
            downloads[failedIndex].errorMessage = error.localizedDescription
            downloads[failedIndex].updatedAt = Date()
            recordTerminalStatistics(for: downloads[failedIndex])
        }

        if settings.showNotifications,
           let finalItem = downloads.first(where: { $0.id == id }) {
            if finalItem.status == .completed {
                DownloadNotifier.notifyCompletion(fileName: finalItem.fileName)
            } else if finalItem.status == .failed {
                DownloadNotifier.notifyCompletion(fileName: finalItem.fileName, errorMessage: finalItem.errorMessage)
            }
        }
        cancelRetry(for: id)
        runTokens.removeValue(forKey: id)
        activeDownloaders.removeValue(forKey: id)
        speedSamples.removeValue(forKey: id)
        rateWindows.removeValue(forKey: id)
        activeDownloadLimiters.removeValue(forKey: id)
        saveNow()
        updateSleepPrevention()
        processQueue()
    }

    nonisolated private static func mergeSegments(for item: DownloadItem) throws -> URL {
        let fileManager = FileManager.default
        try URLHelpers.ensureDirectory(item.destinationDirectory)
        let temporaryURL = item.destinationDirectory.appendingPathComponent(".SwiftLoadMerge-\(UUID().uuidString).part")
        guard fileManager.createFile(atPath: temporaryURL.path, contents: nil) else {
            throw DownloadManagerError.mergeFailed
        }
        var shouldKeepTemporaryFile = false
        defer {
            if !shouldKeepTemporaryFile {
                try? fileManager.removeItem(at: temporaryURL)
            }
        }

        let output = try FileHandle(forWritingTo: temporaryURL)
        var written: Int64 = 0
        do {
            for segment in item.segments.sorted(by: { $0.index < $1.index }) {
                let segmentURL = SegmentDownloader.segmentFileURL(for: segment)
                if let expected = segment.expectedBytes {
                    let size = Int64((try fileManager.attributesOfItem(atPath: segmentURL.path)[.size] as? NSNumber)?.int64Value ?? 0)
                    guard size == expected else { throw DownloadManagerError.mergeFailed }
                }
                written += try URLHelpers.appendFileContents(from: segmentURL, to: output)
            }
            try output.synchronize()
            try output.close()
        } catch {
            try? output.close()
            throw error
        }

        if let expectedTotal = item.totalBytes, expectedTotal >= 0, written != expectedTotal {
            throw DownloadManagerError.mergeFailed
        }
        if let expectedSHA = item.checksumSHA256?.lowercased(), !expectedSHA.isEmpty {
            let actual = try URLHelpers.sha256(fileAt: temporaryURL).lowercased()
            guard actual == expectedSHA else { throw DownloadManagerError.checksumMismatch }
        }

        var finalURL: URL?
        for _ in 0..<20 {
            let candidate = URLHelpers.uniqueFileURL(for: item.destinationDirectory, fileName: item.fileName)
            do {
                try fileManager.moveItem(at: temporaryURL, to: candidate)
                finalURL = candidate
                break
            } catch {
                continue
            }
        }
        guard let finalURL else { throw DownloadManagerError.mergeFailed }

        shouldKeepTemporaryFile = true
        for segment in item.segments {
            try? fileManager.removeItem(at: SegmentDownloader.segmentFileURL(for: segment))
        }
        return finalURL
    }

    // MARK: - Clipboard

    private func checkClipboard() {
        #if canImport(AppKit)
        guard settings.monitorClipboard else { return }
        let pasteboard = NSPasteboard.general
        guard pasteboard.changeCount != lastPasteboardChangeCount else { return }
        lastPasteboardChangeCount = pasteboard.changeCount
        guard let string = pasteboard.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
              string != lastClipboardString,
              URLHelpers.isDownloadableURL(string),
              let url = URL(string: string) else { return }
        let host = url.host?.lowercased()
        let isOwnLocalService = (host == "127.0.0.1" || host == "localhost" || host == "::1") &&
            (url.path.hasPrefix("/stream/") || url.path.hasPrefix("/webtorrent/") || url.port == settings.remoteControlPort || url.port == mediaStreamingServer?.port)
        guard !isOwnLocalService else { return }
        lastClipboardString = string
        guard !downloads.contains(where: { $0.url.absoluteString == url.absoluteString }) else { return }
        clipboardCandidate = url
        if settings.autoAddClipboardDownloads {
            Task { @MainActor in
                _ = try? await self.addDownload(urlString: url.absoluteString, startImmediately: true)
                self.dismissClipboardCandidate()
            }
        }
        #endif
    }

    public func acceptClipboardCandidate() {
        guard let url = clipboardCandidate else { return }
        clipboardCandidate = nil
        Task { @MainActor in
            _ = try? await self.addDownload(urlString: url.absoluteString, startImmediately: true)
        }
    }

    public func dismissClipboardCandidate() {
        clipboardCandidate = nil
    }

    // MARK: - Persistence and power

    private func persistSoon() {
        saveWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                self?.saveNow()
            }
        }
        saveWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: item)
    }

    public func saveNow() {
        saveWorkItem?.cancel()
        store.save(PersistedState(downloads: downloads, settings: settings, statistics: statistics))
    }

    public func exportState(to url: URL) throws {
        try AtomicJSONStore.write(PersistedState(downloads: downloads, settings: settings, statistics: statistics), to: url)
    }

    @discardableResult
    public func importState(from url: URL, replaceExisting: Bool = false) throws -> Int {
        let imported = try AtomicJSONStore.read(PersistedState.self, from: url)
        if replaceExisting {
            downloads = normalizeAfterLaunch(imported.downloads)
            settings = imported.settings
            statistics = imported.statistics
            persistSoon()
            return downloads.count
        }

        var added = 0
        for importedItem in normalizeAfterLaunch(imported.downloads) {
            guard !downloads.contains(where: { $0.id == importedItem.id || $0.url.absoluteString == importedItem.url.absoluteString }) else { continue }
            downloads.insert(importedItem, at: 0)
            added += 1
        }
        persistSoon()
        processQueue()
        return added
    }

    private func resetStaleSpeeds() {
        let now = Date()
        for index in downloads.indices where downloads[index].status == .downloading {
            let samples = speedSamples[downloads[index].id] ?? []
            if let last = samples.last?.date, now.timeIntervalSince(last) > 2 {
                downloads[index].speedBytesPerSecond = 0
                downloads[index].etaSeconds = nil
            }
        }
    }

    private func recordTerminalStatistics(for item: DownloadItem) {
        if item.status == .completed {
            statistics.completedDownloads += 1
            statistics.totalBytesDownloaded += max(0, item.totalBytes ?? item.downloadedBytes)
            statistics.lastCompletedAt = Date()
        } else if item.status == .failed {
            statistics.failedDownloads += 1
        }
    }

    private func performCompletionAction(for item: DownloadItem) {
        #if canImport(AppKit)
        guard item.status == .completed, let finalPath = item.finalPath else { return }
        switch settings.completionAction {
        case .none:
            return
        case .reveal:
            NSWorkspace.shared.activateFileViewerSelecting([finalPath])
        case .open:
            NSWorkspace.shared.open(finalPath)
        }
        #endif
    }

    private func updateSleepPrevention() {
        let active = downloads.contains { $0.status.isActive }
        if active, settings.preventSleepWhileDownloading, sleepActivity == nil {
            sleepActivity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "SwiftLoad downloads are active")
        } else if (!active || !settings.preventSleepWhileDownloading), let sleepActivity {
            ProcessInfo.processInfo.endActivity(sleepActivity)
            self.sleepActivity = nil
        }
    }
}

private extension DownloadItem {
    mutating func progressIfNeededAfterCompletion() {
        if totalBytes == nil {
            totalBytes = downloadedBytes
        }
    }
}
