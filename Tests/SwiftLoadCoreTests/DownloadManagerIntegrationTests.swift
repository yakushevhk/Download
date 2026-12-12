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

        let wrongManager = try makeManager()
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
        let id = try await manager.addDownload(urlString: "ftp://127.0.0.1:\(ftpPort)/file.bin", startImmediately: true, probeMetadata: false)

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
            addDownload: { urlString, _ in
                try await manager.addDownload(urlString: urlString, parts: 2, startImmediately: true)
            },
            listDownloads: {
                let downloads = await manager.downloads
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
            }
        )
        try server.start(port: serverPort)
        defer { server.stop() }

        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(serverPort)/downloads")!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data("{\"url\":\"\(url("/small.bin").absoluteString)\"}".utf8)
        let (data, response) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertTrue(String(data: data, encoding: .utf8)?.contains("\"ok\":true") == true)

        try await waitUntil(timeout: 15) {
            manager.downloads.contains { $0.status == .completed }
        }

        let (listData, listResponse) = try await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(serverPort)/downloads")!)
        XCTAssertEqual((listResponse as? HTTPURLResponse)?.statusCode, 200)
        let decoded = try JSONDecoder().decode([DownloadItem].self, from: listData)
        XCTAssertEqual(decoded.count, 1)

        let id = try XCTUnwrap(decoded.first?.id)
        var pause = URLRequest(url: URL(string: "http://127.0.0.1:\(serverPort)/downloads/\(id.uuidString)/pause")!)
        pause.httpMethod = "POST"
        let (_, pauseResponse) = try await URLSession.shared.data(for: pause)
        XCTAssertEqual((pauseResponse as? HTTPURLResponse)?.statusCode, 200)
    }

    // MARK: Helpers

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
