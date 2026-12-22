import XCTest
import CryptoKit
@testable import SwiftLoadCore

@MainActor
final class DownloadManagerIntegrationTests: XCTestCase {
    private var serverProcess: Process?
    private var serverPort: Int = 0

    override func setUp() async throws {
        try await super.setUp()
        try startServer()
    }

    override func tearDown() async throws {
        serverProcess?.terminate()
        serverProcess = nil
        try await super.tearDown()
    }

    func testProbeDetectsSizeRangesAndContentDisposition() async throws {
        let probe = try await URLProber.probe(url: url("/file.bin"))
        XCTAssertEqual(probe.totalBytes, 6 * 1024 * 1024)
        XCTAssertTrue(probe.supportsRanges)
        XCTAssertEqual(probe.suggestedFileName, "swiftload-test.bin")
        XCTAssertEqual(probe.contentType, "application/octet-stream")
    }

    func testProbeVerifiesAdvertisedRangeSupport() async throws {
        let probe = try await URLProber.probe(url: url("/liedrange.bin"))
        XCTAssertFalse(probe.supportsRanges)
        XCTAssertEqual(probe.totalBytes, 512 * 1024)
    }

    func testProbeFallbackAlsoVerifiesAdvertisedRangeSupport() async throws {
        let probe = try await URLProber.probe(url: url("/headrefusedliedrange.bin"))
        XCTAssertFalse(probe.supportsRanges)
        XCTAssertEqual(probe.totalBytes, 512 * 1024)
    }

    func testBuiltInAndCustomVideoDomainsAreCategorizedAsVideo() async throws {
        let manager = try makeManager()
        manager.settings.additionalVideoDomains = ["videos.example.org"]

        let builtInID = try await manager.addDownload(
            urlString: "https://www.reddit.com/r/videos/comments/abc/video/",
            startImmediately: false,
            probeMetadata: false
        )
        let customID = try await manager.addDownload(
            urlString: "https://videos.example.org/watch/123",
            startImmediately: false,
            probeMetadata: false
        )
        let ordinaryID = try await manager.addDownload(
            urlString: "https://example.com/file.zip",
            startImmediately: false,
            probeMetadata: false
        )

        XCTAssertEqual(manager.item(id: builtInID)?.category, "Видео")
        XCTAssertEqual(manager.item(id: customID)?.category, "Видео")
        XCTAssertEqual(manager.item(id: ordinaryID)?.category, "Архивы")
        XCTAssertEqual(manager.item(id: builtInID)?.externalDownloadKind, .video)
        XCTAssertEqual(manager.item(id: customID)?.externalDownloadKind, .video)
        XCTAssertNil(manager.item(id: ordinaryID)?.externalDownloadKind)

        let customItem = try XCTUnwrap(manager.item(id: customID))
        let decoded = try JSONDecoder().decode(DownloadItem.self, from: JSONEncoder().encode(customItem))
        XCTAssertEqual(decoded.externalDownloadKind, .video)
        manager.settings.additionalVideoDomains = []
        XCTAssertTrue(manager.canStream(customItem))
    }

    func testSegmentedDownloadCompletesAndHashesCorrectly() async throws {
        let manager = try makeManager()
        let id = try await manager.addDownload(urlString: url("/file.bin").absoluteString, parts: 4, startImmediately: true)

        try await waitUntil(timeout: 20) {
            manager.item(id: id)?.status == .completed
        }

        let item = try XCTUnwrap(manager.item(id: id))
        XCTAssertEqual(item.segments.count, 4)
        XCTAssertEqual(item.downloadedBytes, 6 * 1024 * 1024)
        XCTAssertEqual(item.progress, 1)
        let finalPath = try XCTUnwrap(item.finalPath)
        XCTAssertEqual(fileSize(finalPath), 6 * 1024 * 1024)
        XCTAssertEqual(try URLHelpers.sha256(fileAt: finalPath), "36dc1ad9bb29fd33fd56bb6f93ecb42f0525a981262718236a29d3552cea2e07")
    }

    func testSixtyFourSegmentDownloadCompletesAndHashesCorrectly() async throws {
        let manager = try makeManager()
        manager.settings.maximumParts = 64
        manager.settings.defaultParts = 64
        manager.settings.minimumSegmentBytes = 1
        let id = try await manager.addDownload(urlString: url("/file.bin").absoluteString, parts: 64, startImmediately: true)
        try await waitUntil(timeout: 20) {
            manager.item(id: id)?.status == .completed || manager.item(id: id)?.status == .failed
        }
        let item = try XCTUnwrap(manager.item(id: id))
        XCTAssertEqual(item.status, .completed, item.errorMessage ?? "")
        XCTAssertEqual(item.segments.count, 64)
        XCTAssertEqual(try URLHelpers.sha256(fileAt: XCTUnwrap(item.finalPath)), "36dc1ad9bb29fd33fd56bb6f93ecb42f0525a981262718236a29d3552cea2e07")
    }

    func testChecksumValidationAcceptsCorrectAndRejectsWrongHash() async throws {
        let correctManager = try makeManager()
        let correctID = try await correctManager.addDownload(
            urlString: url("/small.bin").absoluteString,
            parts: 2,
            startImmediately: true,
            checksumSHA256: "666cd6cac48f82f1e13d89115ebd5b916a3611b4849cc1a1420b16dc9fb11c6b"
        )
        try await waitUntil(timeout: 10) {
            correctManager.item(id: correctID)?.status == .completed
        }

        let wrongTemp = try makeTempDirectory()
        let wrongManager = try makeManager(temp: wrongTemp)
        let wrongID = try await wrongManager.addDownload(
            urlString: url("/small.bin").absoluteString,
            parts: 2,
            startImmediately: true,
            checksumSHA256: String(repeating: "0", count: 64)
        )
        try await waitUntil(timeout: 10) {
            wrongManager.item(id: wrongID)?.status == .failed
        }
        XCTAssertEqual(wrongManager.item(id: wrongID)?.errorMessage, DownloadManagerError.checksumMismatch.localizedDescription)
        let downloadRoot = wrongTemp.appendingPathComponent("Downloads", isDirectory: true)
        let regularFiles = (FileManager.default.enumerator(at: downloadRoot, includingPropertiesForKeys: [.isRegularFileKey])?.allObjects as? [URL] ?? [])
            .filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
        XCTAssertTrue(regularFiles.isEmpty, "checksum failure не должен оставлять битый итоговый файл: \(regularFiles)")
    }

    func testFlakyServerAutomaticallyRetriesAndResumesPartialFile() async throws {
        let manager = try makeManager()
        let id = try await manager.addDownload(urlString: url("/flaky.bin").absoluteString, parts: 1, startImmediately: true)

        try await waitUntil(timeout: 15) {
            manager.item(id: id)?.status == .completed || manager.item(id: id)?.status == .failed
        }
        let item = try XCTUnwrap(manager.item(id: id))
        XCTAssertEqual(item.status, .completed, item.errorMessage ?? "")
        let finalPath = try XCTUnwrap(item.finalPath)
        XCTAssertEqual(try URLHelpers.sha256(fileAt: finalPath), "666cd6cac48f82f1e13d89115ebd5b916a3611b4849cc1a1420b16dc9fb11c6b")
    }

    func testNoRangeServerDownloadsInOneStream() async throws {
        let manager = try makeManager()
        let id = try await manager.addDownload(urlString: url("/norange.bin").absoluteString, parts: 4, startImmediately: true)
        try await waitUntil(timeout: 10) {
            manager.item(id: id)?.status == .completed
        }
        let item = try XCTUnwrap(manager.item(id: id))
        XCTAssertEqual(item.segments.count, 1)
        XCTAssertEqual(try URLHelpers.sha256(fileAt: XCTUnwrap(item.finalPath)), "666cd6cac48f82f1e13d89115ebd5b916a3611b4849cc1a1420b16dc9fb11c6b")
    }

    func testServerThatLiesAboutRangesFallsBackToOneStream() async throws {
        let manager = try makeManager()
        let id = try await manager.addDownload(urlString: url("/liedrange.bin").absoluteString, parts: 4, startImmediately: true)
        try await waitUntil(timeout: 10) {
            manager.item(id: id)?.status == .completed || manager.item(id: id)?.status == .failed
        }
        let item = try XCTUnwrap(manager.item(id: id))
        XCTAssertEqual(item.status, .completed, item.errorMessage ?? "")
        XCTAssertEqual(item.segments.count, 1)
        XCTAssertEqual(try URLHelpers.sha256(fileAt: XCTUnwrap(item.finalPath)), "666cd6cac48f82f1e13d89115ebd5b916a3611b4849cc1a1420b16dc9fb11c6b")
    }

    func testUnknownLengthDownloadCompletesWithoutTotalSize() async throws {
        let manager = try makeManager()
        let id = try await manager.addDownload(urlString: url("/unknown.bin").absoluteString, parts: 4, startImmediately: true)
        try await waitUntil(timeout: 10) {
            manager.item(id: id)?.status == .completed || manager.item(id: id)?.status == .failed
        }
        let item = try XCTUnwrap(manager.item(id: id))
        XCTAssertEqual(item.status, .completed, item.errorMessage ?? "")
        XCTAssertEqual(item.totalBytes, item.downloadedBytes)
        XCTAssertEqual(item.downloadedBytes, 512 * 1024)
        XCTAssertEqual(try URLHelpers.sha256(fileAt: XCTUnwrap(item.finalPath)), "666cd6cac48f82f1e13d89115ebd5b916a3611b4849cc1a1420b16dc9fb11c6b")
    }

    func testUnknownLengthPauseResumeIsByteExact() async throws {
        let manager = try makeManager()
        let id = try await manager.addDownload(urlString: url("/slowunknown.bin").absoluteString, parts: 1, startImmediately: true)
        try await waitUntil(timeout: 5) {
            (manager.item(id: id)?.downloadedBytes ?? 0) >= 32 * 1024
        }
        manager.pauseDownload(id: id)
        try await waitUntil(timeout: 5) {
            manager.item(id: id)?.status == .paused
        }
        let pausedBytes = try XCTUnwrap(manager.item(id: id)?.downloadedBytes)
        XCTAssertGreaterThan(pausedBytes, 0)
        XCTAssertLessThan(pausedBytes, 512 * 1024)

        await manager.startDownload(id: id)
        try await waitUntil(timeout: 10) {
            manager.item(id: id)?.status == .completed || manager.item(id: id)?.status == .failed
        }
        let item = try XCTUnwrap(manager.item(id: id))
        XCTAssertEqual(item.status, .completed, item.errorMessage ?? "")
        XCTAssertEqual(item.downloadedBytes, 512 * 1024)
        XCTAssertEqual(try URLHelpers.sha256(fileAt: XCTUnwrap(item.finalPath)), "666cd6cac48f82f1e13d89115ebd5b916a3611b4849cc1a1420b16dc9fb11c6b")
    }

    func testEmptyUnknownLengthDownloadCompletesAsEmptyFile() async throws {
        let manager = try makeManager()
        let id = try await manager.addDownload(urlString: url("/emptyunknown.bin").absoluteString, parts: 1, startImmediately: true)
        try await waitUntil(timeout: 10) {
            manager.item(id: id)?.status == .completed || manager.item(id: id)?.status == .failed
        }
        let item = try XCTUnwrap(manager.item(id: id))
        XCTAssertEqual(item.status, .completed, item.errorMessage ?? "")
        XCTAssertEqual(item.downloadedBytes, 0)
        XCTAssertEqual(fileSize(try XCTUnwrap(item.finalPath)), 0)
    }

    func testCategorySubfolderCannotEscapeDownloadDirectory() throws {
        let manager = try makeManager()
        manager.settings.useCategorySubfolders = true
        let root = manager.settings.downloadDirectory.standardizedFileURL
        let destination = manager.destinationDirectory(for: "../Escape").standardizedFileURL
        XCTAssertTrue(destination.path.hasPrefix(root.path + "/"), "category path must stay inside the download root")
    }

    func testRedirectDownloadUsesFinalURLAndContentDispositionName() async throws {
        let manager = try makeManager()
        let id = try await manager.addDownload(urlString: url("/redirect").absoluteString, parts: 2, startImmediately: true)
        try await waitUntil(timeout: 10) {
            manager.item(id: id)?.status == .completed
        }
        let item = try XCTUnwrap(manager.item(id: id))
        XCTAssertEqual(item.url.path, "/file.bin")
        XCTAssertEqual(item.fileName, "swiftload-test.bin")
        XCTAssertEqual(try URLHelpers.sha256(fileAt: XCTUnwrap(item.finalPath)), "36dc1ad9bb29fd33fd56bb6f93ecb42f0525a981262718236a29d3552cea2e07")
    }

    func testDuplicateURLsGetUniqueOutputFiles() async throws {
        let manager = try makeManager()
        let first = try await manager.addDownload(urlString: url("/small.bin").absoluteString, startImmediately: true)
        let second = try await manager.addDownload(urlString: url("/small.bin").absoluteString, startImmediately: true)
        try await waitUntil(timeout: 10) {
            manager.item(id: first)?.status == .completed && manager.item(id: second)?.status == .completed
        }
        let firstPath = try XCTUnwrap(manager.item(id: first)?.finalPath)
        let secondPath = try XCTUnwrap(manager.item(id: second)?.finalPath)
        XCTAssertNotEqual(firstPath, secondPath)
        XCTAssertTrue(FileManager.default.fileExists(atPath: firstPath.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: secondPath.path))
    }

    func testQueueStartsHighPriorityBeforeEarlierNormalDownload() async throws {
        let manager = try makeManager(maxConcurrent: 0)
        let normalID = try await manager.addDownload(
            urlString: url("/slow.bin").absoluteString,
            fileName: "priority-normal.bin",
            priority: .normal,
            startImmediately: true,
            probeMetadata: false
        )
        let highID = try await manager.addDownload(
            urlString: url("/slow.bin").absoluteString,
            fileName: "priority-high.bin",
            priority: .high,
            startImmediately: true,
            probeMetadata: false
        )
        XCTAssertEqual(manager.item(id: normalID)?.status, .waiting)
        XCTAssertEqual(manager.item(id: highID)?.status, .waiting)

        manager.settings.maxConcurrentDownloads = 1
        manager.processQueue()
        try await waitUntil(timeout: 8) {
            manager.item(id: highID)?.status.isActive == true
        }
        XCTAssertEqual(manager.item(id: normalID)?.status, .waiting)
        manager.pauseAll()
    }

    func testCustomHeadersAndRefererAreSentToProtectedServer() async throws {
        let manager = try makeManager()
        let id = try await manager.addDownload(
            urlString: url("/protected.bin").absoluteString,
            parts: 2,
            startImmediately: true,
            referrer: URL(string: "https://example.test/page"),
            headers: ["X-Test-Auth": "secret"]
        )
        try await waitUntil(timeout: 10) {
            manager.item(id: id)?.status == .completed || manager.item(id: id)?.status == .failed
        }
        let item = try XCTUnwrap(manager.item(id: id))
        XCTAssertEqual(item.status, .completed, item.errorMessage ?? "")
        XCTAssertEqual(try URLHelpers.sha256(fileAt: XCTUnwrap(item.finalPath)), "666cd6cac48f82f1e13d89115ebd5b916a3611b4849cc1a1420b16dc9fb11c6b")
    }

    func testCustomUserAgentIsSentToProbeAndSegments() async throws {
        let manager = try makeManager()
        manager.settings.httpUserAgent = "SwiftLoad-Test-Agent/9.9"
        let id = try await manager.addDownload(urlString: url("/uagent.bin").absoluteString, parts: 2, startImmediately: true)
        try await waitUntil(timeout: 10) {
            manager.item(id: id)?.status == .completed || manager.item(id: id)?.status == .failed
        }
        let item = try XCTUnwrap(manager.item(id: id))
        XCTAssertEqual(item.status, .completed, item.errorMessage ?? "")
        XCTAssertEqual(try URLHelpers.sha256(fileAt: XCTUnwrap(item.finalPath)), "666cd6cac48f82f1e13d89115ebd5b916a3611b4849cc1a1420b16dc9fb11c6b")
    }

    func testHTTPDownloadUsesConfiguredProxy() async throws {
        let (proxyProcess, proxyPort) = try startPythonServer(named: "proxy_server.py")
        defer { proxyProcess.terminate() }

        let manager = try makeManager()
        manager.settings.proxy = ProxySettings(isEnabled: true, type: .http, host: "127.0.0.1", port: proxyPort)
        let id = try await manager.addDownload(urlString: url("/proxyonly.bin").absoluteString, parts: 2, startImmediately: true)
        try await waitUntil(timeout: 10) {
            manager.item(id: id)?.status == .completed || manager.item(id: id)?.status == .failed
        }
        let item = try XCTUnwrap(manager.item(id: id))
        XCTAssertEqual(item.status, .completed, item.errorMessage ?? "")
        XCTAssertEqual(try URLHelpers.sha256(fileAt: XCTUnwrap(item.finalPath)), "666cd6cac48f82f1e13d89115ebd5b916a3611b4849cc1a1420b16dc9fb11c6b")
    }

    func testAutoCategoryUsesFileExtension() async throws {
        let manager = try makeManager()
        let id = try await manager.addDownload(urlString: url("/small.mp4").absoluteString, startImmediately: false)
        XCTAssertEqual(manager.item(id: id)?.category, "Видео")
        XCTAssertTrue(manager.item(id: id)?.destinationDirectory.path.contains("/Видео") == true)
    }

    func testCompletionStatisticsAreUpdatedAndPersisted() async throws {
        let temp = try makeTempDirectory()
        let store = DownloadStore(stateURL: temp.appendingPathComponent("state.json"))
        let manager = try makeManager(temp: temp, store: store)
        let id = try await manager.addDownload(urlString: url("/small.bin").absoluteString, parts: 2, startImmediately: true)
        try await waitUntil(timeout: 10) {
            manager.item(id: id)?.status == .completed
        }
        XCTAssertEqual(manager.statistics.completedDownloads, 1)
        XCTAssertEqual(manager.statistics.totalBytesDownloaded, 512 * 1024)
        manager.saveNow()

        let restored = DownloadManager(store: store, startRuntimeServices: false)
        XCTAssertEqual(restored.statistics.completedDownloads, 1)
        XCTAssertEqual(restored.statistics.totalBytesDownloaded, 512 * 1024)
    }

    func testPerDownloadSpeedLimitIsApplied() async throws {
        let manager = try makeManager()
        manager.settings.globalSpeedLimitBytesPerSecond = 0
        let started = Date()
        let id = try await manager.addDownload(
            urlString: url("/small.bin").absoluteString,
            parts: 1,
            startImmediately: true,
            speedLimitBytesPerSecond: 128 * 1024
        )
        var maximumObservedSpeed: Double = 0
        let deadline = Date().addingTimeInterval(12)
        while Date() < deadline {
            if let current = manager.item(id: id) {
                maximumObservedSpeed = max(maximumObservedSpeed, current.speedBytesPerSecond)
                if current.status == .completed || current.status == .failed { break }
            }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        let item = try XCTUnwrap(manager.item(id: id))
        XCTAssertEqual(item.status, .completed, item.errorMessage ?? "")
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(started), 3.0)
        XCTAssertLessThan(maximumObservedSpeed, 200 * 1024, "reported live speed не должна быть сильно выше per-download limit")
    }

    func testPauseDoesNotAllowThrottledWritesAfterStop() async throws {
        let manager = try makeManager()
        manager.settings.globalSpeedLimitBytesPerSecond = 512 * 1024
        let id = try await manager.addDownload(urlString: url("/file.bin").absoluteString, parts: 2, startImmediately: true)
        try await waitUntil(timeout: 5) {
            (manager.item(id: id)?.downloadedBytes ?? 0) > 128 * 1024
        }
        manager.pauseDownload(id: id)
        try await Task.sleep(nanoseconds: 700_000_000)
        let item = try XCTUnwrap(manager.item(id: id))
        XCTAssertEqual(item.status, .paused)
        let diskBytes = item.segments.reduce(Int64(0)) { partial, segment in
            let url = SegmentDownloader.segmentFileURL(for: segment)
            let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
            return partial + size
        }
        XCTAssertEqual(item.downloadedBytes, diskBytes)
    }

    func testTorrentFileSelectionIsPersistedBeforeStart() async throws {
        let manager = try makeManager()
        let testFile = URL(fileURLWithPath: #filePath)
        let fixture = testFile
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/big-buck-bunny.torrent")
        let id = try await manager.addTorrentFile(at: fixture, selectedFileIndices: [2, 0], startImmediately: false)
        XCTAssertEqual(manager.item(id: id)?.torrentSelectedFileIndices, [0, 2])
        XCTAssertEqual(manager.item(id: id)?.totalBytes, 310_520)
        XCTAssertEqual(manager.item(id: id)?.status, .paused)
    }

    func testTorrentFileSelectionCanToggleWhilePaused() async throws {
        let manager = try makeManager()
        let testFile = URL(fileURLWithPath: #filePath)
        let fixture = testFile
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/big-buck-bunny.torrent")
        let id = try await manager.addTorrentFile(at: fixture, startImmediately: false)
        XCTAssertNil(manager.item(id: id)?.torrentSelectedFileIndices)

        XCTAssertTrue(manager.toggleTorrentFileSelection(index: 1, for: id))
        XCTAssertEqual(manager.item(id: id)?.torrentSelectedFileIndices, [0, 2])
        XCTAssertEqual(manager.item(id: id)?.totalBytes, 310_520)

        XCTAssertTrue(manager.toggleTorrentFileSelection(index: 0, for: id))
        XCTAssertEqual(manager.item(id: id)?.torrentSelectedFileIndices, [2])
        XCTAssertFalse(manager.toggleTorrentFileSelection(index: 2, for: id))
        XCTAssertEqual(manager.item(id: id)?.torrentSelectedFileIndices, [2])

        XCTAssertTrue(manager.toggleTorrentFileSelection(index: 0, for: id))
        XCTAssertTrue(manager.toggleTorrentFileSelection(index: 1, for: id))
        XCTAssertNil(manager.item(id: id)?.torrentSelectedFileIndices)
    }

    func testUnselectedTorrentCleanupOnlyRemovesArtifactsCreatedByCurrentDownload() async throws {
        let manager = try makeManager()
        let testFile = URL(fileURLWithPath: #filePath)
        let fixture = testFile
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/multi-video-test.torrent")
        let metadata = try TorrentMetadataParser.parse(fileAt: fixture)
        let unselectedPath = try XCTUnwrap(metadata.files.dropFirst().first?.path)

        func runScenario(preexisting: Bool) throws {
            let destination = FileManager.default.temporaryDirectory
                .appendingPathComponent("SwiftLoadTorrentCleanup-\(UUID().uuidString)", isDirectory: true)
            let root = destination.appendingPathComponent(metadata.name, isDirectory: true)
            let candidate = root.appendingPathComponent(unselectedPath)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            if preexisting {
                try Data("user-owned".utf8).write(to: candidate)
            }
            let item = DownloadItem(
                url: fixture,
                fileName: "multi-video-test",
                destinationDirectory: destination,
                finalPath: root,
                torrentSelectedFileIndices: [0, 2],
                externalDownloadKind: .magnet
            )

            manager.prepareUnselectedTorrentArtifactOwnership(for: item, kind: .magnet)
            if !preexisting {
                try Data("partial-artifact".utf8).write(to: candidate)
            }
            manager.removeUnselectedTorrentFiles(for: item)
            XCTAssertEqual(FileManager.default.fileExists(atPath: candidate.path), preexisting)
            try? FileManager.default.removeItem(at: destination)
        }

        try runScenario(preexisting: true)
        try runScenario(preexisting: false)
    }

    func testWebTorrentDoesNotModifyPreexistingUnselectedFile() async throws {
        try XCTSkipUnless(ExternalToolLocator.locate("node") != nil, "node не установлен")
        let testFile = URL(fileURLWithPath: #filePath)
        let repoRoot = testFile.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let fixture = repoRoot.appendingPathComponent("Tests/Fixtures/big-buck-bunny.torrent")
        let bridgeDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("SwiftLoadShadowBridge-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: bridgeDirectory, withIntermediateDirectories: true)
        try FileManager.default.copyItem(
            at: repoRoot.appendingPathComponent("Resources/WebTorrentBridge/helper.mjs"),
            to: bridgeDirectory.appendingPathComponent("helper.mjs")
        )
        let extract = Process()
        extract.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        extract.arguments = [
            "-xzf",
            repoRoot.appendingPathComponent("Resources/WebTorrentBridge/webtorrent-node_modules.tar.gz").path,
            "-C",
            bridgeDirectory.path
        ]
        try extract.run()
        extract.waitUntilExit()
        XCTAssertEqual(extract.terminationStatus, 0)
        let helper = bridgeDirectory.appendingPathComponent("helper.mjs")
        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent("SwiftLoadShadowCollision-\(UUID().uuidString)", isDirectory: true)
        let root = destination.appendingPathComponent("Big Buck Bunny", isDirectory: true)
        let protectedFile = root.appendingPathComponent("Big Buck Bunny.mp4")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let sentinel = Data(String(repeating: "sentinel-user-data", count: 1000).utf8)
        try sentinel.write(to: protectedFile)
        defer {
            try? FileManager.default.removeItem(at: destination)
            try? FileManager.default.removeItem(at: bridgeDirectory)
        }

        let logURL = destination.appendingPathComponent("helper.log")
        FileManager.default.createFile(atPath: logURL.path, contents: nil)
        let logHandle = try FileHandle(forWritingTo: logURL)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: try XCTUnwrap(ExternalToolLocator.locate("node")))
        process.arguments = [
            helper.path,
            fixture.path,
            destination.path,
            "0,2",
            "0",
            "0",
            "1",
            "",
            "0",
            "0",
            "1",
            "1",
            "55",
            "-1"
        ]
        process.standardOutput = logHandle
        process.standardError = logHandle
        try process.run()
        let deadline = Date().addingTimeInterval(75)
        while process.isRunning && Date() < deadline {
            try await Task.sleep(nanoseconds: 250_000_000)
        }
        if process.isRunning {
            process.terminate()
            XCTFail("WebTorrent helper завис в collision regression test; log: \(logURL.path)")
            return
        }
        try? logHandle.close()
        XCTAssertEqual(process.terminationStatus, 0, "helper log: \(logURL.path)")
        XCTAssertEqual(try Data(contentsOf: protectedFile), sentinel)
        XCTAssertEqual((try? Data(contentsOf: root.appendingPathComponent("Big Buck Bunny.en.srt")).count) ?? 0, 140)
        XCTAssertEqual((try? Data(contentsOf: root.appendingPathComponent("poster.jpg")).count) ?? 0, 310_380)
    }

    func testWebTorrentStreamingProvidesHeaderDuringActiveDownload() async throws {
        try XCTSkipUnless(ExternalToolLocator.locate("node") != nil, "node не установлен")
        let testFile = URL(fileURLWithPath: #filePath)
        let repoRoot = testFile.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let fixtureDirectory = try makeTempDirectory()
        let generator = Process()
        generator.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        generator.arguments = [
            "python3",
            repoRoot.appendingPathComponent("TestServer/make_webseed_torrent.py").path,
            fixtureDirectory.path,
            url("/webseed/").absoluteString
        ]
        try generator.run()
        generator.waitUntilExit()
        XCTAssertEqual(generator.terminationStatus, 0)
        let fixture = fixtureDirectory.appendingPathComponent("big-buck-bunny-local.torrent")
        let manager = try makeManager()
        let id = try await manager.addTorrentFile(
            at: fixture,
            selectedFileIndices: [1],
            speedLimitBytesPerSecond: 512 * 1024,
            startImmediately: true
        )
        defer {
            manager.cancelDownload(id: id)
        }

        var streamURL: URL?
        try await waitUntil(timeout: 20) {
            streamURL = manager.streamingURL(for: id)
            return streamURL != nil || manager.item(id: id)?.status == .failed
        }
        let url = try XCTUnwrap(streamURL)
        XCTAssertEqual(manager.item(id: id)?.status, .downloading)

        try await waitUntil(timeout: 8) {
            !(manager.torrentFileProgress[id] ?? []).isEmpty && !(manager.torrentPieceMaps[id] ?? []).isEmpty
        }
        let fileProgress = try XCTUnwrap(manager.torrentFileProgress[id])
        XCTAssertEqual(fileProgress.count, 3)
        XCTAssertNotNil(fileProgress.first?.path)
        XCTAssertTrue(fileProgress.contains { !$0.selected })
        XCTAssertEqual(manager.torrentPieceMaps[id]?.count ?? 0, 128)

        var request = URLRequest(url: url)
        request.setValue("bytes=0-99", forHTTPHeaderField: "Range")
        let (data, response) = try await URLSession.shared.data(for: request)
        let statusCode = (response as? HTTPURLResponse)?.statusCode
        XCTAssertTrue(statusCode == 200 || statusCode == 206)
        XCTAssertGreaterThanOrEqual(data.count, 20)
        XCTAssertEqual(String(data: data[4..<8], encoding: .ascii), "ftyp")

        var continuousRequest = URLRequest(url: url)
        continuousRequest.setValue("bytes=0-1048575", forHTTPHeaderField: "Range")
        continuousRequest.timeoutInterval = 20
        let (continuousData, continuousResponse) = try await URLSession.shared.data(for: continuousRequest)
        XCTAssertTrue((continuousResponse as? HTTPURLResponse)?.statusCode == 206)
        XCTAssertEqual(continuousData.count, 1_048_576)
        XCTAssertEqual(manager.item(id: id)?.status, .downloading)

        var seekRequest = URLRequest(url: url)
        seekRequest.setValue("bytes=100000000-100999999", forHTTPHeaderField: "Range")
        seekRequest.timeoutInterval = 20
        let (seekData, seekResponse) = try await URLSession.shared.data(for: seekRequest)
        XCTAssertTrue((seekResponse as? HTTPURLResponse)?.statusCode == 206)
        XCTAssertEqual(seekData.count, 1_000_000)
        XCTAssertEqual(manager.item(id: id)?.status, .downloading)

        var farSeekRequest = URLRequest(url: url)
        farSeekRequest.setValue("bytes=230000000-231999999", forHTTPHeaderField: "Range")
        farSeekRequest.timeoutInterval = 24
        let (farSeekData, farSeekResponse) = try await URLSession.shared.data(for: farSeekRequest)
        XCTAssertTrue((farSeekResponse as? HTTPURLResponse)?.statusCode == 206)
        XCTAssertEqual(farSeekData.count, 2_000_000)
        XCTAssertEqual(manager.item(id: id)?.status, .downloading)
    }

    func testTorrentPlaybackFilePrefersLargestSelectedVideo() async throws {
        let manager = try makeManager()
        let testFile = URL(fileURLWithPath: #filePath)
        let fixture = testFile
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/big-buck-bunny.torrent")
        let id = try await manager.addTorrentFile(at: fixture, selectedFileIndices: [0, 1, 2], startImmediately: false)
        let item = try XCTUnwrap(manager.item(id: id))
        let root = item.destinationDirectory.appendingPathComponent("Big Buck Bunny", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let video = root.appendingPathComponent("Big Buck Bunny.mp4")
        try Data(repeating: 7, count: 1024).write(to: video)
        XCTAssertEqual(manager.playbackFileURL(for: item)?.path, video.path)
        XCTAssertNotNil(manager.streamingURL(for: id))
    }

    func testTorrentPlaybackFileUsesExplicitPreferredVideo() async throws {
        let manager = try makeManager()
        let testFile = URL(fileURLWithPath: #filePath)
        let fixture = testFile
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/multi-video-test.torrent")
        let id = try await manager.addTorrentFile(at: fixture, selectedFileIndices: [0, 1, 2], preferredPlaybackFileIndex: 0, startImmediately: false)
        let item = try XCTUnwrap(manager.item(id: id))
        XCTAssertEqual(item.preferredPlaybackFileIndex, 0)
        let root = item.destinationDirectory.appendingPathComponent("Multi Video Test", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let small = root.appendingPathComponent("small.mp4")
        let large = root.appendingPathComponent("large.mp4")
        try Data(repeating: 1, count: 100).write(to: small)
        try Data(repeating: 2, count: 200).write(to: large)
        XCTAssertEqual(manager.playbackFileURL(for: item)?.path, small.path)
    }

    func testInvalidURLIsRejected() async throws {
        let manager = try makeManager()
        do {
            _ = try await manager.addDownload(urlString: "notaurl")
            XCTFail("Некорректный URL не должен добавляться")
        } catch {
            XCTAssertEqual(error as? DownloadManagerError, .invalidURL)
        }
    }

    func testRapidBatchAddRespectsSingleConcurrentDownload() async throws {
        let manager = try makeManager(maxConcurrent: 1)
        _ = try await manager.addDownload(urlString: url("/slow.bin").absoluteString, parts: 1, startImmediately: true)
        _ = try await manager.addDownload(urlString: url("/slow.bin").absoluteString, parts: 1, startImmediately: true)

        try await Task.sleep(nanoseconds: 300_000_000)
        let active = manager.downloads.filter { $0.status.isActive }
        XCTAssertLessThanOrEqual(active.count, 1, "batch add запустил \(active.count) загрузки при лимите 1")
        XCTAssertEqual(manager.downloads.filter { $0.status == .waiting }.count, 1)
        XCTAssertEqual(manager.downloads.filter { $0.status == .scheduled }.count, 0)
        manager.pauseAll()
        manager.downloads.forEach { manager.removeDownload(id: $0.id) }
    }

    func testStartImmediatelyFalseDoesNotAutoStartFromQueue() async throws {
        let manager = try makeManager()
        let id = try await manager.addDownload(urlString: url("/small.bin").absoluteString, startImmediately: false)
        manager.processQueue()
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(manager.item(id: id)?.status, .paused)
        XCTAssertEqual(manager.item(id: id)?.downloadedBytes, 0)

        await manager.startDownload(id: id)
        try await waitUntil(timeout: 10) {
            manager.item(id: id)?.status == .completed
        }
    }

    func testAppearanceAndUISettingsSurviveStateReload() async throws {
        let temp = try makeTempDirectory()
        let store = DownloadStore(stateURL: temp.appendingPathComponent("state.json"))
        let manager = try makeManager(temp: temp, store: store)
        manager.settings.appearance = .dark
        manager.settings.compactRows = true
        manager.settings.showMenuBarSpeed = false
        manager.settings.proxy = ProxySettings(isEnabled: true, type: .http, host: "127.0.0.1", port: 8877)
        manager.settings.videoFormat = .p720
        manager.settings.torrentSeedMinutes = 15
        manager.saveNow()

        let reloaded = DownloadManager(store: store, startRuntimeServices: false)
        XCTAssertEqual(reloaded.settings.appearance, .dark)
        XCTAssertTrue(reloaded.settings.compactRows)
        XCTAssertFalse(reloaded.settings.showMenuBarSpeed)
        XCTAssertEqual(reloaded.settings.proxy.host, "127.0.0.1")
        XCTAssertEqual(reloaded.settings.proxy.port, 8877)
        XCTAssertTrue(reloaded.settings.proxy.isEnabled)
        XCTAssertEqual(reloaded.settings.videoFormat, .p720)
        XCTAssertEqual(reloaded.settings.torrentSeedMinutes, 15)
    }

    func testCompletedByteCountSurvivesStateReload() async throws {
        let temp = try makeTempDirectory()
        let store = DownloadStore(stateURL: temp.appendingPathComponent("state.json"))
        let manager = try makeManager(temp: temp, store: store)
        let id = try await manager.addDownload(urlString: url("/small.bin").absoluteString, parts: 2, startImmediately: true)
        try await waitUntil(timeout: 10) {
            manager.item(id: id)?.status == .completed
        }
        manager.saveNow()

        let reloaded = try makeManager(temp: temp, store: store)
        let item = try XCTUnwrap(reloaded.item(id: id))
        XCTAssertEqual(item.status, .completed)
        XCTAssertEqual(item.downloadedBytes, item.totalBytes)
        XCTAssertEqual(item.downloadedBytes, 512 * 1024)
    }

    func testPauseAndResumeDoesNotCorruptFile() async throws {
        let manager = try makeManager()
        let id = try await manager.addDownload(urlString: url("/slow.bin").absoluteString, parts: 4, startImmediately: true)

        try await waitUntil(timeout: 8) {
            (manager.item(id: id)?.downloadedBytes ?? 0) > 128 * 1024
        }
        manager.pauseDownload(id: id)
        XCTAssertEqual(manager.item(id: id)?.status, .paused)
        let pausedBytes = manager.item(id: id)?.downloadedBytes ?? 0
        XCTAssertGreaterThan(pausedBytes, 0)

        await manager.startDownload(id: id)
        try await waitUntil(timeout: 30) {
            manager.item(id: id)?.status == .completed
        }

        let item = try XCTUnwrap(manager.item(id: id))
        XCTAssertEqual(item.downloadedBytes, 6 * 1024 * 1024)
        let finalPath = try XCTUnwrap(item.finalPath)
        XCTAssertEqual(try URLHelpers.sha256(fileAt: finalPath), "36dc1ad9bb29fd33fd56bb6f93ecb42f0525a981262718236a29d3552cea2e07")
    }

    func testReplaceDownloadURLPreservesPartialResumeWhenSizeMatches() async throws {
        let manager = try makeManager()
        let id = try await manager.addDownload(urlString: url("/slow.bin").absoluteString, parts: 4, startImmediately: true)
        try await waitUntil(timeout: 8) {
            (manager.item(id: id)?.downloadedBytes ?? 0) > 128 * 1024
        }
        manager.pauseDownload(id: id)
        XCTAssertEqual(manager.item(id: id)?.status, .paused)
        let pausedBytes = manager.item(id: id)?.downloadedBytes ?? 0
        XCTAssertGreaterThan(pausedBytes, 0)

        try await manager.replaceDownloadURL(id: id, urlString: url("/file.bin").absoluteString)
        let replaced = try XCTUnwrap(manager.item(id: id))
        XCTAssertEqual(replaced.url.path, "/file.bin")
        XCTAssertEqual(replaced.status, .paused)
        XCTAssertEqual(replaced.downloadedBytes, pausedBytes)
        XCTAssertFalse(replaced.segments.isEmpty)

        await manager.startDownload(id: id)
        try await waitUntil(timeout: 30) {
            manager.item(id: id)?.status == .completed
        }
        XCTAssertEqual(try URLHelpers.sha256(fileAt: XCTUnwrap(manager.item(id: id)?.finalPath)), "36dc1ad9bb29fd33fd56bb6f93ecb42f0525a981262718236a29d3552cea2e07")
    }

    func testReplaceDownloadURLResetsPartialProgressWhenSizeDiffers() async throws {
        let manager = try makeManager()
        let id = try await manager.addDownload(urlString: url("/slow.bin").absoluteString, parts: 4, startImmediately: true)
        try await waitUntil(timeout: 8) {
            (manager.item(id: id)?.downloadedBytes ?? 0) > 128 * 1024
        }
        manager.pauseDownload(id: id)
        XCTAssertGreaterThan(manager.item(id: id)?.downloadedBytes ?? 0, 0)

        try await manager.replaceDownloadURL(id: id, urlString: url("/small.bin").absoluteString)
        let replaced = try XCTUnwrap(manager.item(id: id))
        XCTAssertEqual(replaced.url.path, "/small.bin")
        XCTAssertEqual(replaced.downloadedBytes, 0)
        XCTAssertTrue(replaced.segments.isEmpty)
        XCTAssertEqual(replaced.totalBytes, 512 * 1024)
        manager.removeDownload(id: id)
    }

    func testCancelDownloadRemovesTemporarySegmentFiles() async throws {
        let manager = try makeManager()
        let id = try await manager.addDownload(urlString: url("/slow.bin").absoluteString, parts: 4, startImmediately: true)
        try await waitUntil(timeout: 8) {
            (manager.item(id: id)?.downloadedBytes ?? 0) > 64 * 1024
        }
        let segmentURLs = (manager.item(id: id)?.segments ?? []).map { SegmentDownloader.segmentFileURL(for: $0) }
        XCTAssertFalse(segmentURLs.isEmpty)

        manager.cancelDownload(id: id)
        XCTAssertEqual(manager.item(id: id)?.status, .canceled)
        for segmentURL in segmentURLs {
            XCTAssertFalse(FileManager.default.fileExists(atPath: segmentURL.path), "cancel оставил временный сегмент \(segmentURL.lastPathComponent)")
        }
    }

    func testRemoveCompletedPreservesOrDeletesOutputDependingOnFlag() async throws {
        for deleteFile in [false, true] {
            let manager = try makeManager()
            let id = try await manager.addDownload(urlString: url("/small.bin").absoluteString, parts: 1, startImmediately: true)
            try await waitUntil(timeout: 10) {
                manager.item(id: id)?.status == .completed
            }
            let finalPath = try XCTUnwrap(manager.item(id: id)?.finalPath)
            XCTAssertTrue(FileManager.default.fileExists(atPath: finalPath.path))

            manager.removeDownload(id: id, deleteFile: deleteFile)
            XCTAssertNil(manager.item(id: id))
            XCTAssertEqual(FileManager.default.fileExists(atPath: finalPath.path), !deleteFile)
        }
    }

    func testPermanentHTTPFailureDoesNotEnterRetryLoop() async throws {
        let manager = try makeManager()
        let id = try await manager.addDownload(urlString: url("/missing.bin").absoluteString, parts: 1, startImmediately: true)
        try await waitUntil(timeout: 3) {
            manager.item(id: id)?.status == .failed
        }
        XCTAssertEqual(manager.item(id: id)?.errorMessage, "HTTP 404")
    }

    func testZeroConfiguredNetworkRetriesFailsTransientDownloadImmediately() async throws {
        let manager = try makeManager()
        manager.settings.maxNetworkRetries = 0
        let id = try await manager.addDownload(urlString: url("/flaky.bin").absoluteString, parts: 1, startImmediately: true)
        try await waitUntil(timeout: 5) {
            manager.item(id: id)?.status == .failed
        }
        XCTAssertFalse(manager.item(id: id)?.errorMessage?.contains("Автоматический повтор") == true)
    }

    func testServerOutageHonorsRetryBackoffInsteadOfQueueRestartLoop() async throws {
        let manager = try makeManager()
        let id = try await manager.addDownload(urlString: url("/slow.bin").absoluteString, parts: 4, startImmediately: true)
        try await waitUntil(timeout: 5) {
            (manager.item(id: id)?.downloadedBytes ?? 0) > 64 * 1024
        }

        serverProcess?.terminate()
        serverProcess = nil
        for _ in 0..<12 {
            try await Task.sleep(nanoseconds: 500_000_000)
            manager.processQueue()
        }

        let item = try XCTUnwrap(manager.item(id: id))
        XCTAssertEqual(item.status, .waiting, "retry backoff был обойден очередью: \(item.errorMessage ?? "")")
        XCTAssertTrue(item.errorMessage?.contains("Автоматический повтор") == true, item.errorMessage ?? "")
        XCTAssertGreaterThan(item.downloadedBytes, 0)
        manager.cancelDownload(id: id)
    }

    func testGlobalSpeedLimitSlowsLargeDownload() async throws {
        let manager = try makeManager()
        manager.settings.globalSpeedLimitBytesPerSecond = 512 * 1024
        let started = Date()
        let id = try await manager.addDownload(urlString: url("/file.bin").absoluteString, parts: 4, startImmediately: true)
        try await waitUntil(timeout: 25) {
            manager.item(id: id)?.status == .completed || manager.item(id: id)?.status == .failed
        }
        let item = try XCTUnwrap(manager.item(id: id))
        XCTAssertEqual(item.status, .completed, item.errorMessage ?? "")
        XCTAssertGreaterThan(Date().timeIntervalSince(started), 5.0)
    }

    func testScheduleDefersAndThenAllowsDownload() async throws {
        let manager = try makeManager()
        let calendar = Calendar.current
        let now = Date()
        let currentHour = calendar.component(.hour, from: now)
        manager.settings.schedule.isEnabled = true
        manager.settings.schedule.startHour = (currentHour + 2) % 24
        manager.settings.schedule.endHour = (currentHour + 3) % 24
        manager.settings.schedule.pauseOutsideWindow = true

        let id = try await manager.addDownload(urlString: url("/small.bin").absoluteString, startImmediately: true)
        manager.processQueue()
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(manager.item(id: id)?.status, .scheduled)
        XCTAssertEqual(manager.item(id: id)?.downloadedBytes, 0)

        manager.settings.schedule.isEnabled = false
        manager.processQueue()
        try await waitUntil(timeout: 10) {
            manager.item(id: id)?.status == .completed
        }
    }

    func testQueueRespectsSingleConcurrentDownload() async throws {
        let manager = try makeManager(maxConcurrent: 1)
        let first = try await manager.addDownload(urlString: url("/slow.bin").absoluteString, fileName: "first.bin", parts: 2, startImmediately: false)
        let second = try await manager.addDownload(urlString: url("/small.bin").absoluteString, fileName: "second.bin", parts: 2, startImmediately: false)

        await manager.startDownload(id: first)
        try await waitUntil(timeout: 5) {
            manager.item(id: first)?.status == .downloading
        }
        XCTAssertNotEqual(manager.item(id: second)?.status, .downloading)

        await manager.startDownload(id: second)
        try await waitUntil(timeout: 35) {
            manager.item(id: first)?.status == .completed && manager.item(id: second)?.status == .completed
        }
        XCTAssertEqual(manager.item(id: first)?.progress, 1)
        XCTAssertEqual(manager.item(id: second)?.progress, 1)
    }

    func testPersistenceReloadsInterruptedDownloadAsPaused() async throws {
        let temp = try makeTempDirectory()
        let storeURL = temp.appendingPathComponent("state.json")
        let store = DownloadStore(stateURL: storeURL)
        let manager = try makeManager(temp: temp, store: store)
        let id = try await manager.addDownload(urlString: url("/slow.bin").absoluteString, parts: 2, startImmediately: true)
        try await waitUntil(timeout: 8) {
            (manager.item(id: id)?.downloadedBytes ?? 0) > 64 * 1024
        }
        manager.pauseDownload(id: id)
        manager.saveNow()

        let reloaded = DownloadManager(store: store, startRuntimeServices: false)
        XCTAssertEqual(reloaded.item(id: id)?.status, .paused)
        XCTAssertGreaterThan(reloaded.item(id: id)?.downloadedBytes ?? 0, 0)
        XCTAssertEqual(reloaded.item(id: id)?.segments.count, 2)
    }

    func testCustomFileNameSurvivesContentDispositionProbe() async throws {
        let manager = try makeManager()
        let id = try await manager.addDownload(urlString: url("/file.bin").absoluteString, fileName: "custom-name.bin", startImmediately: false)
        XCTAssertEqual(manager.item(id: id)?.fileName, "custom-name.bin")
        try await manager.refreshProbe(id: id)
        XCTAssertEqual(manager.item(id: id)?.fileName, "custom-name.bin")
    }

    func testExportAndImportStateMergesWithoutDuplicates() async throws {
        let temp = try makeTempDirectory()
        let first = try makeManager(temp: temp)
        let id = try await first.addDownload(urlString: url("/small.bin").absoluteString, startImmediately: false)
        let exportURL = temp.appendingPathComponent("export.json")
        try first.exportState(to: exportURL)

        let second = try makeManager()
        let added = try second.importState(from: exportURL)
        XCTAssertEqual(added, 1)
        XCTAssertEqual(second.item(id: id)?.url, url("/small.bin"))
        let addedAgain = try second.importState(from: exportURL)
        XCTAssertEqual(addedAgain, 0)
    }

    func testWebsiteCopierDownloadsPagesAndAssets() async throws {
        let destination = try makeTempDirectory().appendingPathComponent("site", isDirectory: true)
        let result = try await WebsiteCopier.copy(rootURL: url("/index.html"), destination: destination, options: WebsiteCopyOptions(maxDepth: 1, maxPages: 20))

        XCTAssertTrue(result.errors.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: destination.appendingPathComponent("index.html").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: destination.appendingPathComponent("about.html").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: destination.appendingPathComponent("style.css").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: destination.appendingPathComponent("script.js").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: destination.appendingPathComponent("pixel.png").path))
        XCTAssertGreaterThanOrEqual(result.pages.count, 2)
        XCTAssertGreaterThanOrEqual(result.assets.count, 3)
    }

    func testMagnetDownloadThroughAriaCompletes() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SWIFTLOAD_TORRENT_E2E"] == "1" || FileManager.default.fileExists(atPath: "/tmp/swiftload_torrent_e2e"), "Большой сетевой torrent E2E выключен")
        try XCTSkipUnless(ExternalToolInstaller.isInstalled(.aria2), "aria2 не установлен")
        let manager = try makeManager()
        let magnet = "magnet:?xt=urn:btih:dd8255ecdc7ca55fb0bbf81323d87062db1f6d1c&dn=Big+Buck+Bunny"
        let id = try await manager.addDownload(urlString: magnet, category: "Прочее", startImmediately: true, probeMetadata: false)

        try await waitUntil(timeout: 120) {
            manager.item(id: id)?.status == .completed || manager.item(id: id)?.status == .failed
        }
        let item = try XCTUnwrap(manager.item(id: id))
        XCTAssertEqual(item.status, .completed, item.errorMessage ?? "")
        XCTAssertEqual(item.progress, 1)
        let finalPath = try XCTUnwrap(item.finalPath)
        XCTAssertTrue(FileManager.default.fileExists(atPath: finalPath.path))
        let contents = try FileManager.default.contentsOfDirectory(atPath: finalPath.path)
        XCTAssertFalse(contents.isEmpty)
    }

    func testFTPDownloadThroughCurlCompletesAndHashesCorrectly() async throws {
        let (ftpProcess, ftpPort) = try startPythonServer(named: "ftp_server.py")
        defer { ftpProcess.terminate() }
        let manager = try makeManager()
        let id = try await manager.addDownload(
            urlString: "ftp://127.0.0.1:\(ftpPort)/file.bin",
            startImmediately: true,
            checksumSHA256: "b2ddaab147f39120d9dc2fccc201a7b587e6ba3e3cd695118ac0365fed0e8342",
            probeMetadata: false
        )

        try await waitUntil(timeout: 20) {
            manager.item(id: id)?.status == .completed || manager.item(id: id)?.status == .failed
        }
        let item = try XCTUnwrap(manager.item(id: id))
        XCTAssertEqual(item.status, .completed, item.errorMessage ?? "")
        XCTAssertEqual(item.totalBytes, 245760)
        XCTAssertEqual(item.downloadedBytes, 245760)
        let finalPath = try XCTUnwrap(item.finalPath)
        XCTAssertEqual(fileSize(finalPath), 245760)
        XCTAssertEqual(try URLHelpers.sha256(fileAt: finalPath), "b2ddaab147f39120d9dc2fccc201a7b587e6ba3e3cd695118ac0365fed0e8342")
    }

    func testFTPDownloadRejectsWrongChecksum() async throws {
        let (ftpProcess, ftpPort) = try startPythonServer(named: "ftp_server.py")
        defer { ftpProcess.terminate() }
        let manager = try makeManager()
        let id = try await manager.addDownload(
            urlString: "ftp://127.0.0.1:\(ftpPort)/file.bin",
            startImmediately: true,
            checksumSHA256: String(repeating: "0", count: 64),
            probeMetadata: false
        )

        try await waitUntil(timeout: 20) {
            manager.item(id: id)?.status == .failed
        }
        XCTAssertEqual(manager.item(id: id)?.errorMessage, DownloadManagerError.checksumMismatch.localizedDescription)
    }

    func testTorrentFileThroughAriaCompletes() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SWIFTLOAD_TORRENT_E2E"] == "1" || FileManager.default.fileExists(atPath: "/tmp/swiftload_torrent_file_e2e"), "Большой сетевой .torrent E2E выключен")
        try XCTSkipUnless(ExternalToolInstaller.isInstalled(.aria2), "aria2 не установлен")
        let testFile = URL(fileURLWithPath: #filePath)
        let repoRoot = testFile.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let fixture = repoRoot.appendingPathComponent("Tests/Fixtures/big-buck-bunny.torrent")
        let manager = try makeManager()
        let id = try await manager.addTorrentFile(at: fixture, category: "Видео", startImmediately: true)

        try await waitUntil(timeout: 150) {
            manager.item(id: id)?.status == .completed || manager.item(id: id)?.status == .failed
        }
        let item = try XCTUnwrap(manager.item(id: id))
        XCTAssertEqual(item.status, .completed, item.errorMessage ?? "")
        let finalPath = try XCTUnwrap(item.finalPath)
        XCTAssertTrue(FileManager.default.fileExists(atPath: finalPath.path))
    }

    func testVideoDownloadThroughYtDlpCompletes() async throws {
        try XCTSkipUnless(ExternalToolInstaller.isInstalled(.ytDlp), "yt-dlp не установлен")
        let manager = try makeManager()
        let id = try await manager.addDownload(
            urlString: "https://archive.org/download/dicksonfilmtwo/DicksonFilm_Low.mov",
            category: "Видео",
            startImmediately: true,
            probeMetadata: false
        )

        try await waitUntil(timeout: 90) {
            manager.item(id: id)?.status == .completed || manager.item(id: id)?.status == .failed
        }
        let item = try XCTUnwrap(manager.item(id: id))
        XCTAssertEqual(item.status, .completed, item.errorMessage ?? "")
        XCTAssertEqual(item.progress, 1)
        let finalPath = try XCTUnwrap(item.finalPath)
        XCTAssertTrue(FileManager.default.fileExists(atPath: finalPath.path))
        XCTAssertGreaterThan(fileSize(finalPath), 100 * 1024)
    }

    func testRemoteControlAcceptsListsAndControlsDownloads() async throws {
        let manager = try makeManager()
        let serverPort = UInt16(49000 + Int.random(in: 0...1000))
        let server = RemoteControlServer(
            addDownload: { options in
                try await manager.addDownload(
                    urlString: options.url,
                    fileName: options.fileName,
                    category: options.category ?? "Прочее",
                    parts: options.parts,
                    startImmediately: true,
                    headers: options.headers,
                    checksumSHA256: options.checksumSHA256,
                    speedLimitBytesPerSecond: options.speedLimitBytesPerSecond
                )
            },
            listDownloads: {
                let downloads = await manager.downloads.map { item in
                    var copy = item
                    copy.customHeaders = copy.customHeaders.mapValues { _ in "•••" }
                    return copy
                }
                let data = try JSONEncoder().encode(downloads)
                return String(data: data, encoding: .utf8) ?? "[]"
            },
            performAction: { id, action in
                switch action {
                case "pause": await manager.pauseDownload(id: id)
                case "resume": await manager.startDownload(id: id)
                case "cancel": await manager.cancelDownload(id: id)
                default: throw DownloadManagerError.invalidResponse
                }
            },
            getStatistics: {
                "{\"totalBytesDownloaded\":123,\"completedDownloads\":1,\"failedDownloads\":0,\"currentSpeedBytesPerSecond\":0,\"activeDownloads\":0,\"activeConnections\":2,\"torrentPeers\":3}"
            },
            getDiagnostics: {
                "{\"internetReachable\":true,\"activeConnections\":2,\"torrentPeers\":3,\"checks\":[]}"
            },
            getStreamURL: { _ in
                URL(string: "http://127.0.0.1:9999/stream/test-file.mp4")
            }
        )
        try server.start(port: serverPort)
        defer { server.stop() }

        var browserLikePost = URLRequest(url: URL(string: "http://127.0.0.1:\(serverPort)/downloads")!)
        browserLikePost.httpMethod = "POST"
        browserLikePost.setValue("text/plain", forHTTPHeaderField: "Content-Type")
        browserLikePost.setValue("https://evil.example", forHTTPHeaderField: "Origin")
        browserLikePost.httpBody = Data("{\"url\":\"\(url("/small.bin").absoluteString)\"}".utf8)
        let (_, browserLikeResponse) = try await URLSession.shared.data(for: browserLikePost)
        XCTAssertEqual((browserLikeResponse as? HTTPURLResponse)?.statusCode, 403)
        XCTAssertTrue(manager.downloads.isEmpty)

        let (unauthorizedListData, unauthorizedListResponse) = try await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(serverPort)/downloads")!)
        XCTAssertEqual((unauthorizedListResponse as? HTTPURLResponse)?.statusCode, 403)
        XCTAssertTrue(String(data: unauthorizedListData, encoding: .utf8)?.contains("missing SwiftLoad client header") == true)

        var request = remoteAPIRequest(port: serverPort, path: "/downloads", method: "POST")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("https://evil.example", forHTTPHeaderField: "Origin")
        request.httpBody = Data("{\"url\":\"\(url("/small.bin").absoluteString)\",\"fileName\":\"api-small.bin\",\"category\":\"Документы\",\"parts\":2,\"checksumSHA256\":\"666cd6cac48f82f1e13d89115ebd5b916a3611b4849cc1a1420b16dc9fb11c6b\",\"speedLimitBytesPerSecond\":131072,\"headers\":{\"X-API-Test\":\"yes\"}}".utf8)
        let (data, response) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertNil((response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Access-Control-Allow-Origin"))
        XCTAssertTrue(String(data: data, encoding: .utf8)?.contains("\"ok\":true") == true)

        var preflight = URLRequest(url: URL(string: "http://127.0.0.1:\(serverPort)/downloads")!)
        preflight.httpMethod = "OPTIONS"
        preflight.setValue("https://evil.example", forHTTPHeaderField: "Origin")
        preflight.setValue("Content-Type", forHTTPHeaderField: "Access-Control-Request-Headers")
        let (_, preflightResponse) = try await URLSession.shared.data(for: preflight)
        XCTAssertEqual((preflightResponse as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertNil((preflightResponse as? HTTPURLResponse)?.value(forHTTPHeaderField: "Access-Control-Allow-Origin"))

        try await waitUntil(timeout: 15) {
            manager.downloads.contains { $0.status == .completed }
        }

        let (listData, listResponse) = try await URLSession.shared.data(for: remoteAPIRequest(port: serverPort, path: "/downloads"))
        XCTAssertEqual((listResponse as? HTTPURLResponse)?.statusCode, 200)
        let decoded = try JSONDecoder().decode([DownloadItem].self, from: listData)
        XCTAssertEqual(decoded.count, 1)
        XCTAssertEqual(decoded.first?.fileName, "api-small.bin")
        XCTAssertEqual(decoded.first?.category, "Документы")
        XCTAssertEqual(decoded.first?.checksumSHA256, "666cd6cac48f82f1e13d89115ebd5b916a3611b4849cc1a1420b16dc9fb11c6b")
        XCTAssertEqual(decoded.first?.speedLimitBytesPerSecond, 131072)
        XCTAssertEqual(decoded.first?.customHeaders["X-API-Test"], "•••")

        let (statsData, statsResponse) = try await URLSession.shared.data(for: remoteAPIRequest(port: serverPort, path: "/stats"))
        XCTAssertEqual((statsResponse as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertTrue(String(data: statsData, encoding: .utf8)?.contains("\"totalBytesDownloaded\":123") == true)
        XCTAssertTrue(String(data: statsData, encoding: .utf8)?.contains("\"activeConnections\":2") == true)

        let (diagnosticsData, diagnosticsResponse) = try await URLSession.shared.data(for: remoteAPIRequest(port: serverPort, path: "/diagnostics"))
        XCTAssertEqual((diagnosticsResponse as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertTrue(String(data: diagnosticsData, encoding: .utf8)?.contains("\"internetReachable\":true") == true)

        let id = try XCTUnwrap(decoded.first?.id)
        let (streamData, streamResponse) = try await URLSession.shared.data(for: remoteAPIRequest(port: serverPort, path: "/downloads/\(id.uuidString)/stream"))
        XCTAssertEqual((streamResponse as? HTTPURLResponse)?.statusCode, 200)
        let streamObject = try XCTUnwrap(JSONSerialization.jsonObject(with: streamData) as? [String: Any])
        XCTAssertEqual(streamObject["url"] as? String, "http://127.0.0.1:9999/stream/test-file.mp4")

        let pause = remoteAPIRequest(port: serverPort, path: "/downloads/\(id.uuidString)/pause", method: "POST")
        let (_, pauseResponse) = try await URLSession.shared.data(for: pause)
        XCTAssertEqual((pauseResponse as? HTTPURLResponse)?.statusCode, 200)
    }

    // MARK: Helpers

    private func remoteAPIRequest(port: UInt16, path: String, method: String = "GET") -> URLRequest {
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)\(path)")!)
        request.httpMethod = method
        request.setValue("swiftload-macos", forHTTPHeaderField: "X-SwiftLoad-Client")
        return request
    }

    private func makeManager(maxConcurrent: Int = 3, temp: URL? = nil, store: DownloadStore? = nil) throws -> DownloadManager {
        let tempDirectory: URL
        if let temp {
            tempDirectory = temp
        } else {
            tempDirectory = try makeTempDirectory()
        }
        let store = store ?? DownloadStore(stateURL: tempDirectory.appendingPathComponent("state.json"))
        let manager = DownloadManager(store: store, startRuntimeServices: false)
        var settings = AppSettings(downloadDirectory: tempDirectory.appendingPathComponent("Downloads", isDirectory: true))
        settings.remoteControlEnabled = false
        settings.monitorClipboard = false
        settings.autoAddClipboardDownloads = false
        settings.preventSleepWhileDownloading = false
        settings.minimumSegmentBytes = 256 * 1024
        settings.maxConcurrentDownloads = maxConcurrent
        settings.defaultParts = 4
        settings.maximumParts = 8
        manager.settings = settings
        return manager
    }

    private func makeTempDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("SwiftLoadTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func startServer() throws {
        let (process, port) = try startPythonServer(named: "range_server.py")
        serverProcess = process
        serverPort = port
    }

    private func startPythonServer(named scriptName: String) throws -> (process: Process, port: Int) {
        let testFile = URL(fileURLWithPath: #filePath)
        let repoRoot = testFile.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let script = repoRoot.appendingPathComponent("TestServer/\(scriptName)").path
        let pipe = Pipe()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["python3", script, "--port", "0"]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()

        let data = pipe.fileHandleForReading.availableData
        guard let line = String(data: data, encoding: .utf8),
              let portText = line.split(separator: " ").last,
              let port = Int(portText.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            process.terminate()
            throw NSError(domain: "SwiftLoadTests", code: 1, userInfo: [NSLocalizedDescriptionKey: "Не удалось запустить \(scriptName)"])
        }
        return (process, port)
    }

    private func url(_ path: String) -> URL {
        URL(string: "http://127.0.0.1:\(serverPort)\(path)")!
    }

    private func waitUntil(timeout: TimeInterval, condition: @escaping () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        XCTFail("Условие не выполнено за \(timeout) секунд")
    }

    private func fileSize(_ url: URL) -> Int64 {
        Int64((try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0)
    }
}

extension DownloadManager {
    func item(id: UUID) -> DownloadItem? {
        downloads.first { $0.id == id }
    }
}
