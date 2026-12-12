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
            limiter.setLimit(settings.globalSpeedLimitBytesPerSecond)
            configureRemoteControlServer()
            persistSoon()
            timerTick()
        }
    }
    @Published public private(set) var clipboardCandidate: URL?

    public let store: DownloadStore
    private let limiter: BandwidthLimiter
    private var activeDownloaders: [UUID: [SegmentDownloader]] = [:]
    private var externalProcesses: [UUID: Process] = [:]
    private var externalOutputBuffers: [UUID: String] = [:]
    private var externalOutputLogs: [UUID: String] = [:]
    private var externalFinalPaths: [UUID: URL] = [:]
    private var runTokens: [UUID: UUID] = [:]
    private var startingDownloads: Set<UUID> = []
    private var speedSamples: [UUID: [(date: Date, bytes: Int64)]] = [:]
    private var runtimeTimer: Timer?
    private var saveWorkItem: DispatchWorkItem?
    private var sleepActivity: NSObjectProtocol?
    private var lastPasteboardChangeCount = -1
    private var lastClipboardString: String?
    private var remoteControlServer: RemoteControlServer?

    public init(store: DownloadStore = DownloadStore(), startRuntimeServices: Bool = true) {
        self.store = store
        let state = store.load()
        self.settings = state.settings
        self.limiter = BandwidthLimiter(limitBytesPerSecond: state.settings.globalSpeedLimitBytesPerSecond)
        self.downloads = []
        self.downloads = normalizeAfterLaunch(state.downloads)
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
        timerTick()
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
            addDownload: { [weak self] urlString, referrerString in
                guard let self else { throw DownloadManagerError.cancelled }
                let referrer = referrerString.flatMap { URL(string: $0) }
                return try await self.addDownload(urlString: urlString, startImmediately: true, referrer: referrer)
            },
            listDownloads: { [weak self] in
                guard let self else { throw DownloadManagerError.cancelled }
                let downloads = await self.downloads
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
            }
        )
        try? server.start(port: UInt16(clamping: settings.remoteControlPort))
        remoteControlServer = server
    }

    private func timerTick() {
        enforceScheduleIfNeeded()
        resetStaleSpeeds()
        checkClipboard()
        processQueue()
        updateSleepPrevention()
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
        probeMetadata: Bool = true
    ) async throws -> UUID {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard URLHelpers.isDownloadableURL(trimmed), let url = URL(string: trimmed) else {
            throw DownloadManagerError.invalidURL
        }

        let destination = destinationDirectory(for: category)
        try URLHelpers.ensureDirectory(destination)
        let fileName = URLHelpers.sanitizedFileName(requestedFileName?.isEmpty == false ? requestedFileName! : URLHelpers.fileName(from: url))
        var item = DownloadItem(
            url: url,
            fileName: fileName,
            destinationDirectory: destination,
            category: category,
            priority: priority,
            partsRequested: max(1, min(requestedParts ?? settings.defaultParts, settings.maximumParts)),
            customHeaders: headers,
            checksumSHA256: checksumSHA256?.lowercased(),
            referrer: referrer,
            usesCustomFileName: requestedFileName?.isEmpty == false
        )
        if !startImmediately {
            item.status = .paused
        } else if !settings.schedule.isEnabled || !ScheduleEvaluator.isWithinWindow(settings: settings.schedule) {
            item.status = .scheduled
        } else {
            item.status = .waiting
        }

        downloads.insert(item, at: 0)
        persistSoon()

        if probeMetadata, externalKind(for: item.url) == nil {
            try? await refreshProbe(id: item.id)
        }
        if startImmediately {
            await startDownload(id: item.id)
        }
        return item.id
    }

    public func refreshProbe(id: UUID) async throws {
        guard let index = downloads.firstIndex(where: { $0.id == id }) else { throw DownloadManagerError.missingDownload }
        let item = downloads[index]
        var headers = item.customHeaders
        if let referrer = item.referrer {
            headers["Referer"] = referrer.absoluteString
        }
        let probe = try await URLProber.probe(url: item.url, headers: headers)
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

    public func destinationDirectory(for category: String) -> URL {
        if settings.useCategorySubfolders {
            return settings.downloadDirectory.appendingPathComponent(category, isDirectory: true)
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
            .filter { $0.status == .waiting || $0.status == .scheduled }
            .sorted {
                if $0.priority != $1.priority { return $0.priority > $1.priority }
                return $0.createdAt < $1.createdAt
            }

        for candidate in candidates {
            guard availableSlots > 0 else { break }
            availableSlots -= 1
            let id = candidate.id
            Task { @MainActor in
                await self.startDownload(id: id)
            }
        }
    }

    public func startDownload(id: UUID) async {
        guard !startingDownloads.contains(id) else { return }
        guard ScheduleEvaluator.isWithinWindow(settings: settings.schedule) else {
            markScheduled(id)
            return
        }
        guard let initialIndex = downloads.firstIndex(where: { $0.id == id }) else { return }
        guard downloads[initialIndex].status.canStart else { return }
        startingDownloads.insert(id)
        defer { startingDownloads.remove(id) }

        if let kind = externalKind(for: downloads[initialIndex].url) {
            startExternalDownload(id: id, index: initialIndex, kind: kind)
            return
        }

        if downloads[initialIndex].totalBytes == nil {
            try? await refreshProbe(id: id)
        }
        guard let index = downloads.firstIndex(where: { $0.id == id }) else { return }
        guard downloads[index].status.canStart else { return }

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
                limiter: limiter,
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

    public func pauseDownload(id: UUID) {
        guard let index = downloads.firstIndex(where: { $0.id == id }) else { return }
        guard downloads[index].status == .downloading else { return }
        runTokens.removeValue(forKey: id)
        let downloaders = activeDownloaders.removeValue(forKey: id) ?? []
        downloaders.forEach { $0.pause() }
        stopExternalProcess(id: id)
        downloads[index] = syncSegmentSizesFromDisk(downloads[index])
        downloads[index].status = .paused
        downloads[index].speedBytesPerSecond = 0
        downloads[index].etaSeconds = nil
        downloads[index].updatedAt = Date()
        speedSamples.removeValue(forKey: id)
        saveNow()
        updateSleepPrevention()
        processQueue()
    }

    public func cancelDownload(id: UUID) {
        guard let index = downloads.firstIndex(where: { $0.id == id }) else { return }
        runTokens.removeValue(forKey: id)
        let downloaders = activeDownloaders.removeValue(forKey: id) ?? []
        downloaders.forEach { $0.pause() }
        stopExternalProcess(id: id)
        downloads[index] = syncSegmentSizesFromDisk(downloads[index])
        downloads[index].status = .canceled
        downloads[index].speedBytesPerSecond = 0
        downloads[index].etaSeconds = nil
        downloads[index].updatedAt = Date()
        speedSamples.removeValue(forKey: id)
        saveNow()
        updateSleepPrevention()
        processQueue()
    }

    public func removeDownload(id: UUID, deleteFile: Bool = false) {
        if let index = downloads.firstIndex(where: { $0.id == id }) {
            runTokens.removeValue(forKey: id)
            let downloaders = activeDownloaders.removeValue(forKey: id) ?? []
            downloaders.forEach { $0.pause() }
            stopExternalProcess(id: id)
            deleteTemporaryFiles(for: downloads[index])
            if deleteFile, let finalPath = downloads[index].finalPath {
                try? FileManager.default.removeItem(at: finalPath)
            }
            downloads.remove(at: index)
            speedSamples.removeValue(forKey: id)
            saveNow()
            updateSleepPrevention()
        }
    }

    public func restartDownload(id: UUID) {
        guard let index = downloads.firstIndex(where: { $0.id == id }) else { return }
        runTokens.removeValue(forKey: id)
        let downloaders = activeDownloaders.removeValue(forKey: id) ?? []
        downloaders.forEach { $0.pause() }
        stopExternalProcess(id: id)
        deleteTemporaryFiles(for: downloads[index])
        downloads[index].segments = downloads[index].segments.map {
            SegmentProgress(index: $0.index, start: $0.start, end: $0.end, downloaded: 0, fileName: $0.fileName)
        }
        downloads[index].downloadedBytes = 0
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

    public func setCategory(_ category: String, for id: UUID) {
        guard let index = downloads.firstIndex(where: { $0.id == id }) else { return }
        downloads[index].category = category
        if downloads[index].finalPath == nil {
            downloads[index].destinationDirectory = destinationDirectory(for: category)
        }
        downloads[index].updatedAt = Date()
        persistSoon()
    }

    private func externalKind(for url: URL) -> ExternalDownloadKind? {
        if url.scheme?.lowercased() == "magnet" { return .magnet }
        if url.scheme?.lowercased() == "ftp" { return .ftp }
        if VideoPageDetector.isVideoPage(url) { return .video }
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
        externalFinalPaths.removeValue(forKey: id)

        do {
            let (process, pipe) = try ExternalDownloadLauncher.launch(kind: kind, url: item.url, destination: item.destinationDirectory, fileName: item.fileName)
            externalProcesses[id] = process
            pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
                let data = handle.availableData
                guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
                Task { @MainActor in
                    self?.consumeExternalOutput(text, downloadID: id, token: token)
                }
            }
            process.terminationHandler = { [weak self] process in
                Task { @MainActor in
                    self?.handleExternalTermination(downloadID: id, token: token, exitCode: process.terminationStatus)
                }
            }
        } catch {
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
        var log = (externalOutputLogs[downloadID] ?? "") + text
        if log.count > 8192 {
            log = String(log.suffix(8192))
        }
        externalOutputLogs[downloadID] = log

        var buffer = (externalOutputBuffers[downloadID] ?? "") + text
        var lines: [String] = []
        while let range = buffer.range(of: "\n") {
            lines.append(String(buffer[..<range.lowerBound]))
            buffer = String(buffer[range.upperBound...])
        }
        externalOutputBuffers[downloadID] = buffer

        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if let progress = ExternalOutputParser.parseProgress(line) {
                if let total = progress.totalBytes {
                    downloads[index].totalBytes = total
                }
                if let downloaded = progress.downloadedBytes {
                    downloads[index].downloadedBytes = downloaded
                } else if let total = downloads[index].totalBytes {
                    downloads[index].downloadedBytes = Int64(Double(total) * progress.percent / 100.0)
                }
                downloads[index].progressExternally(percent: progress.percent)
                downloads[index].updatedAt = Date()
            }
            if let path = ExternalOutputParser.parseFinalPath(line) {
                externalFinalPaths[downloadID] = URL(fileURLWithPath: path)
            }
        }
        persistSoon()
    }

    private func handleExternalTermination(downloadID: UUID, token: UUID, exitCode: Int32) {
        guard runTokens[downloadID] == token,
              let index = downloads.firstIndex(where: { $0.id == downloadID }) else { return }
        externalProcesses.removeValue(forKey: downloadID)
        runTokens.removeValue(forKey: downloadID)

        if exitCode == 0 {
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
            if let finalPath = downloads[index].finalPath,
               let size = (try? FileManager.default.attributesOfItem(atPath: finalPath.path)[.size] as? NSNumber)?.int64Value {
                downloads[index].totalBytes = size
                downloads[index].downloadedBytes = size
            } else if downloads[index].totalBytes == nil {
                downloads[index].totalBytes = downloads[index].downloadedBytes
            }
            downloads[index].progressExternally(percent: 100)
        } else {
            downloads[index].status = .failed
            let outputTail = (externalOutputLogs[downloadID] ?? "")
                .split(separator: "\n")
                .map(String.init)
                .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                .suffix(3)
                .joined(separator: " ")
            downloads[index].errorMessage = outputTail.isEmpty ? "Внешний загрузчик завершился с кодом \(exitCode)" : outputTail
        }
        downloads[index].speedBytesPerSecond = 0
        downloads[index].etaSeconds = nil
        downloads[index].updatedAt = Date()
        externalOutputBuffers.removeValue(forKey: downloadID)
        externalOutputLogs.removeValue(forKey: downloadID)
        externalFinalPaths.removeValue(forKey: downloadID)
        saveNow()
        updateSleepPrevention()
        processQueue()
    }

    private func stopExternalProcess(id: UUID) {
        externalProcesses.removeValue(forKey: id)?.terminate()
        externalOutputBuffers.removeValue(forKey: id)
        externalOutputLogs.removeValue(forKey: id)
        externalFinalPaths.removeValue(forKey: id)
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
            if let number = try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber {
                copy.downloaded = max(0, number.int64Value)
            } else {
                copy.downloaded = 0
            }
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
        let totalDelta = samples.reduce(Int64(0)) { $0 + $1.bytes }
        if let first = samples.first {
            let elapsed = max(0.1, now.timeIntervalSince(first.date))
            let speed = Double(totalDelta) / elapsed
            downloads[itemIndex].speedBytesPerSecond = speed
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
            downloads[itemIndex].status = .failed
            downloads[itemIndex].errorMessage = error.localizedDescription
            downloads[itemIndex].speedBytesPerSecond = 0
            downloads[itemIndex].etaSeconds = nil
            downloads[itemIndex].updatedAt = Date()
            speedSamples.removeValue(forKey: downloadID)
            saveNow()
            updateSleepPrevention()
            processQueue()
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
                  let completedIndex = downloads.firstIndex(where: { $0.id == id }) else { return }
            downloads[completedIndex].status = .completed
            downloads[completedIndex].finalPath = finalURL
            downloads[completedIndex].completedAt = Date()
            downloads[completedIndex].updatedAt = Date()
            downloads[completedIndex].errorMessage = nil
            downloads[completedIndex].downloadedBytes = downloads[completedIndex].totalBytes ?? downloads[completedIndex].downloadedBytes
            downloads[completedIndex].progressIfNeededAfterCompletion()
        } catch {
            guard let failedIndex = downloads.firstIndex(where: { $0.id == id }) else { return }
            downloads[failedIndex].status = .failed
            downloads[failedIndex].errorMessage = error.localizedDescription
            downloads[failedIndex].updatedAt = Date()
        }

        runTokens.removeValue(forKey: id)
        activeDownloaders.removeValue(forKey: id)
        speedSamples.removeValue(forKey: id)
        saveNow()
        updateSleepPrevention()
        processQueue()
    }

    nonisolated private static func mergeSegments(for item: DownloadItem) throws -> URL {
        let fileManager = FileManager.default
        try URLHelpers.ensureDirectory(item.destinationDirectory)
        let finalURL = URLHelpers.uniqueFileURL(for: item.destinationDirectory, fileName: item.fileName)
        guard fileManager.createFile(atPath: finalURL.path, contents: nil) else {
            throw DownloadManagerError.mergeFailed
        }

        let output = try FileHandle(forWritingTo: finalURL)
        var written: Int64 = 0
        do {
            for segment in item.segments.sorted(by: { $0.index < $1.index }) {
                let segmentURL = SegmentDownloader.segmentFileURL(for: segment)
                if let expected = segment.expectedBytes {
                    let size = Int64((try fileManager.attributesOfItem(atPath: segmentURL.path)[.size] as? NSNumber)?.int64Value ?? 0)
                    guard size == expected else { throw DownloadManagerError.mergeFailed }
                }
                let input = try FileHandle(forReadingFrom: segmentURL)
                while true {
                    let chunk = try input.read(upToCount: 1024 * 1024) ?? Data()
                    if chunk.isEmpty { break }
                    try output.write(contentsOf: chunk)
                    written += Int64(chunk.count)
                }
                try input.close()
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
            let actual = try URLHelpers.sha256(fileAt: finalURL).lowercased()
            guard actual == expectedSHA else { throw DownloadManagerError.checksumMismatch }
        }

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
        store.save(PersistedState(downloads: downloads, settings: settings))
    }

    public func exportState(to url: URL) throws {
        try AtomicJSONStore.write(PersistedState(downloads: downloads, settings: settings), to: url)
    }

    @discardableResult
    public func importState(from url: URL, replaceExisting: Bool = false) throws -> Int {
        let imported = try AtomicJSONStore.read(PersistedState.self, from: url)
        if replaceExisting {
            downloads = normalizeAfterLaunch(imported.downloads)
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
