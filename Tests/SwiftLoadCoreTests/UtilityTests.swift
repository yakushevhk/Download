import XCTest
@testable import SwiftLoadCore

final class UtilityTests: XCTestCase {
    func testByteFormatting() {
        XCTAssertEqual(ByteFormat.string(0), "0 Б")
        XCTAssertEqual(ByteFormat.string(1024), "1.0 КБ")
        XCTAssertEqual(ByteFormat.string(2 * 1024 * 1024), "2.0 МБ")
        XCTAssertEqual(ByteFormat.string(nil), "—")
    }

    func testContentRangeParsing() {
        XCTAssertEqual(URLProber.parseContentRangeTotal("bytes 0-0/12345"), 12345)
        XCTAssertEqual(URLProber.parseContentRangeTotal("bytes 100-199/42"), 42)
        XCTAssertNil(URLProber.parseContentRangeTotal("bytes 100-199/*"))
    }

    func testFileNameExtraction() {
        XCTAssertEqual(URLHelpers.fileName(from: URL(string: "https://example.com/a%20b.zip")!), "a b.zip")
        XCTAssertEqual(
            URLHelpers.fileName(from: URL(string: "https://example.com/download")!, contentDisposition: "attachment; filename=\"report.pdf\""),
            "report.pdf"
        )
        XCTAssertEqual(URLHelpers.sanitizedFileName("a/b\\c.zip"), "a_b_c.zip")
        XCTAssertEqual(URLHelpers.sanitizedFileName("slow-60mb.bin"), "slow-60mb.bin")
        XCTAssertEqual(URLHelpers.sanitizedFileName("a\nb"), "a_b")
        XCTAssertEqual(URLHelpers.sanitizedFileName(".."), "download")
    }

    func testWebsiteCopierKeepsGeneratedPathsInsideDestination() {
        let destination = URL(fileURLWithPath: "/tmp/SwiftLoadWebsiteCopy")
        let directTraversal = WebsiteCopier.localFileURL(
            for: URL(string: "http://example.com/../evil.txt")!,
            rootHost: "example.com",
            destination: destination,
            forceHTML: false
        )
        XCTAssertEqual(directTraversal.path, "/tmp/SwiftLoadWebsiteCopy/download/evil.txt")

        let encodedTraversal = WebsiteCopier.localFileURL(
            for: URL(string: "http://example.com/a/%2e%2e/evil.txt")!,
            rootHost: "example.com",
            destination: destination,
            forceHTML: false
        )
        XCTAssertEqual(encodedTraversal.path, "/tmp/SwiftLoadWebsiteCopy/a/download/evil.txt")
        XCTAssertTrue(encodedTraversal.standardizedFileURL.path.hasPrefix(destination.standardizedFileURL.path + "/"))
    }

    func testClipboardURLParserExtractsUniqueDownloadableLines() {
        let parsed = ClipboardURLParser.downloadableURLs(in: "https://example.com/file.zip\nnot a url\nmagnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567\nhttps://example.com/file.zip\thttps://example.com/other.iso")
        XCTAssertEqual(parsed, [
            "https://example.com/file.zip",
            "magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567",
            "https://example.com/other.iso"
        ])
    }

    func testDroppedURLParserExtractsLinksFromHTMLAndURIList() {
        XCTAssertEqual(
            DroppedURLParser.downloadableURLs(in: "<a href=\"http://example.com/about.html\">About</a>"),
            ["http://example.com/about.html"]
        )
        XCTAssertEqual(
            DroppedURLParser.downloadableURLs(in: "# comment\nhttp://example.com/file.zip\nhttp://example.com/file.zip"),
            ["http://example.com/file.zip"]
        )
        XCTAssertEqual(
            DroppedURLParser.downloadableURLs(in: "download <https://example.com/a(1).zip>."),
            ["https://example.com/a(1).zip"]
        )
    }

    func testScheduleWindow() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        var settings = ScheduleSettings(isEnabled: true, startHour: 23, startMinute: 0, endHour: 6, endMinute: 0)
        let night = calendar.date(from: DateComponents(year: 2026, month: 1, day: 1, hour: 23, minute: 30))!
        let morning = calendar.date(from: DateComponents(year: 2026, month: 1, day: 2, hour: 5, minute: 59))!
        let day = calendar.date(from: DateComponents(year: 2026, month: 1, day: 2, hour: 12, minute: 0))!
        XCTAssertTrue(ScheduleEvaluator.isWithinWindow(now: night, settings: settings, calendar: calendar))
        XCTAssertTrue(ScheduleEvaluator.isWithinWindow(now: morning, settings: settings, calendar: calendar))
        XCTAssertFalse(ScheduleEvaluator.isWithinWindow(now: day, settings: settings, calendar: calendar))

        settings.isEnabled = false
        XCTAssertTrue(ScheduleEvaluator.isWithinWindow(now: day, settings: settings, calendar: calendar))
    }

    func testDiskSpacePreflightUsesVolumeCapacity() throws {
        let temporaryDirectory = FileManager.default.temporaryDirectory
        let freeBytes = try XCTUnwrap(URLHelpers.freeDiskSpaceBytes(at: temporaryDirectory))
        XCTAssertGreaterThan(freeBytes, 0)
        XCTAssertTrue(URLHelpers.hasEnoughDiskSpace(at: temporaryDirectory, requiredBytes: 1024, safetyMarginBytes: 0))
        XCTAssertFalse(URLHelpers.hasEnoughDiskSpace(at: temporaryDirectory, requiredBytes: freeBytes + 1, safetyMarginBytes: 0))
        XCTAssertTrue(URLHelpers.hasEnoughDiskSpace(at: temporaryDirectory, requiredBytes: 0))
    }

    func testBandwidthLimiter() {
        let limiter = BandwidthLimiter(limitBytesPerSecond: 1000)
        let firstDelay = limiter.reserve(bytes: 500)
        XCTAssertGreaterThan(firstDelay, 0.4)
        XCTAssertGreaterThan(limiter.reserve(bytes: 600), firstDelay)
        limiter.setLimit(0)
        XCTAssertEqual(limiter.reserve(bytes: 100000), 0)
    }

    func testAppSettingsDecodeMissingNewKeysWithDefaults() throws {
        let settings = try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8))
        XCTAssertEqual(settings.appearance, .system)
        XCTAssertFalse(settings.compactRows)
        XCTAssertTrue(settings.showMenuBarSpeed)
        XCTAssertEqual(settings.remoteControlPort, 46123)
        XCTAssertEqual(settings.maxNetworkRetries, 8)
        XCTAssertEqual(settings.additionalVideoDomains, [])
        XCTAssertEqual(AppSettings(maxNetworkRetries: 99).maxNetworkRetries, 20)
        XCTAssertEqual(AppSettings(maxNetworkRetries: -2).maxNetworkRetries, 0)
        XCTAssertEqual(AppSettings(additionalVideoDomains: [" HTTPS://Videos.Example.org/watch ", "*.peertube.example", "bad domain"]).additionalVideoDomains, ["videos.example.org", "peertube.example"])
    }

    func testVideoPageDetectorCoversExpandedSitesAndCustomDomains() {
        let positives = [
            "https://www.youtube.com/watch?v=dQw4w9WgXcQ",
            "https://x.com/user/status/123",
            "https://www.instagram.com/reel/abc/",
            "https://fb.watch/abc/",
            "https://www.reddit.com/r/videos/comments/abc/video/",
            "https://ok.ru/video/123",
            "https://vk.com/video123_456",
            "https://www.bilibili.com/video/BV123",
            "https://soundcloud.com/artist/track",
            "https://rumble.com/vabc.html",
            "https://www.ted.com/talks/example",
            "https://tv.naver.com/v/123",
            "https://odysee.com/@channel/video",
            "https://yandex.ru/video/preview/123456",
            "https://t.me/example_channel/123",
            "https://bsky.app/profile/example.bsky.social/post/abc",
            "https://www.cnn.com/2024/01/01/world/video/example",
            "https://www.ardmediathek.de/video/example"
        ]
        for value in positives {
            XCTAssertTrue(VideoPageDetector.isVideoPage(URL(string: value)!), value)
        }
        XCTAssertFalse(VideoPageDetector.isVideoPage(URL(string: "https://example.com/video.mp4")!))
        XCTAssertFalse(VideoPageDetector.isVideoPage(URL(string: "ftp://example.com/video.mp4")!))
        XCTAssertFalse(VideoPageDetector.isVideoPage(URL(string: "https://yandex.ru/search/?text=test")!))
        XCTAssertFalse(VideoPageDetector.isVideoPage(URL(string: "https://videos.example.org/watch/123")!))
        XCTAssertTrue(VideoPageDetector.isVideoPage(URL(string: "https://videos.example.org/watch/123")!, additionalDomains: ["videos.example.org"]))
        XCTAssertEqual(VideoPageDetector.parseAdditionalDomains(" https://videos.example.org/watch, *.peertube.example\nbad domain "), ["videos.example.org", "peertube.example"])
    }

    func testBatchURLExpanderSupportsPaddingStepsAndDescendingRanges() {
        XCTAssertEqual(
            BatchURLExpander.expand("https://example.com/file[001-003].zip"),
            ["https://example.com/file001.zip", "https://example.com/file002.zip", "https://example.com/file003.zip"]
        )
        XCTAssertEqual(
            BatchURLExpander.expand("https://example.com/file[1-5:2].bin"),
            ["https://example.com/file1.bin", "https://example.com/file3.bin", "https://example.com/file5.bin"]
        )
        XCTAssertEqual(
            BatchURLExpander.expand("https://example.com/file[3-1].bin"),
            ["https://example.com/file3.bin", "https://example.com/file2.bin", "https://example.com/file1.bin"]
        )
    }

    func testTorrentMetadataParserReadsFixture() throws {
        let testFile = URL(fileURLWithPath: #filePath)
        let fixture = testFile
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/big-buck-bunny.torrent")
        let metadata = try TorrentMetadataParser.parse(fileAt: fixture)
        XCTAssertEqual(metadata.name, "Big Buck Bunny")
        XCTAssertEqual(metadata.files.count, 3)
        XCTAssertEqual(metadata.totalSize, 276445467)
        XCTAssertTrue(metadata.files.contains { $0.path == "Big Buck Bunny.mp4" && $0.size == 276134947 })
        XCTAssertEqual(metadata.size(forFileIndices: [0, 2]), 310_520)
        XCTAssertEqual(metadata.size(forFileIndices: nil), 276_445_467)
    }

    func testNestedBandwidthLimiterUsesStricterPerDownloadLimit() {
        let parent = BandwidthLimiter(limitBytesPerSecond: 2000)
        let child = BandwidthLimiter(limitBytesPerSecond: 500, parent: parent)
        XCTAssertGreaterThan(child.reserve(bytes: 500), 0.9)
    }

    func testPersistedStateDecodeMissingStatisticsUsesDefaults() throws {
        let json = "{\"downloads\":[],\"settings\":{}}"
        let state = try JSONDecoder().decode(PersistedState.self, from: Data(json.utf8))
        XCTAssertEqual(state.statistics.completedDownloads, 0)
        XCTAssertEqual(state.statistics.totalBytesDownloaded, 0)
    }

    func testCorruptedDownloadStoreStateIsBackedUpBeforeFallback() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("SwiftLoadStoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let stateURL = directory.appendingPathComponent("state.json")
        try Data("not-json".utf8).write(to: stateURL)

        let state = DownloadStore(stateURL: stateURL).load()
        XCTAssertTrue(state.downloads.isEmpty)
        let backups = try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { $0.contains("corrupted-") }
        XCTAssertEqual(backups.count, 1)
        let backupPermissions = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: directory.appendingPathComponent(backups[0]).path)[.posixPermissions] as? NSNumber)
        XCTAssertEqual(backupPermissions.intValue & 0o777, 0o600)
    }

    func testAtomicJSONStoreWritesUserOnlyFilePermissions() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("SwiftLoadJSONTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("state.json")
        try AtomicJSONStore.write(["secret": "value"], to: file)
        let permissions = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber)
        XCTAssertEqual(permissions.intValue & 0o777, 0o600)
    }

    func testHTTPHeaderSupportDropsInvalidNamesAndNormalizesValues() {
        let headers = HTTPHeaderSupport.sanitizedHeaders([
            "Cookie": "session=test",
            "X-Test": " yes\nno ",
            "Bad Header": "drop",
            "Bad\nHeader": "drop",
            "": "drop",
            "X-Empty": ""
        ])
        XCTAssertEqual(headers["Cookie"], "session=test")
        XCTAssertEqual(headers["X-Test"], "yes no")
        XCTAssertNil(headers["Bad Header"])
        XCTAssertNil(headers["Bad\nHeader"])
        XCTAssertNil(headers["X-Empty"])
    }

    func testMagnetURLAndDisplayName() {
        let magnet = "magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567&dn=ubuntu.iso"
        XCTAssertTrue(URLHelpers.isDownloadableURL(magnet))
        XCTAssertEqual(URLHelpers.fileName(from: URL(string: magnet)!), "ubuntu.iso")
    }

    func testMediaStreamingServerSupportsRangesSuffixesAndHead() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("SwiftLoadMediaTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("movie.mp4")
        let bytes = Data((0..<4096).map { UInt8($0 % 251) })
        try bytes.write(to: file)

        let id = UUID()
        let registry = MediaFileRegistry()
        registry.set(file, for: id)
        let server = MediaStreamingServer(fileResolver: { registry.url(for: $0) })
        try server.start(port: 47321)
        defer { server.stop() }
        let base = try XCTUnwrap(server.streamingURL(for: id))
        let session = URLSession(configuration: .ephemeral)

        var rangeRequest = URLRequest(url: base)
        rangeRequest.setValue("bytes=10-19", forHTTPHeaderField: "Range")
        let (rangeData, rangeResponse) = try await session.data(for: rangeRequest)
        let rangeHTTP = try XCTUnwrap(rangeResponse as? HTTPURLResponse)
        XCTAssertEqual(rangeHTTP.statusCode, 206)
        XCTAssertEqual(rangeHTTP.value(forHTTPHeaderField: "Content-Range"), "bytes 10-19/4096")
        XCTAssertEqual(rangeHTTP.value(forHTTPHeaderField: "Content-Type"), "video/mp4")
        XCTAssertNil(rangeHTTP.value(forHTTPHeaderField: "Access-Control-Allow-Origin"))
        XCTAssertEqual(rangeData, bytes.subdata(in: 10..<20))

        var suffixRequest = URLRequest(url: base)
        suffixRequest.setValue("bytes=-16", forHTTPHeaderField: "Range")
        let (suffixData, suffixResponse) = try await session.data(for: suffixRequest)
        XCTAssertEqual((suffixResponse as? HTTPURLResponse)?.statusCode, 206)
        XCTAssertEqual(suffixData.count, 16)
        XCTAssertEqual(suffixData, bytes.suffix(16))

        var headRequest = URLRequest(url: base)
        headRequest.httpMethod = "HEAD"
        let (headData, headResponse) = try await session.data(for: headRequest)
        let headHTTP = try XCTUnwrap(headResponse as? HTTPURLResponse)
        XCTAssertEqual(headHTTP.statusCode, 200)
        XCTAssertEqual(headHTTP.value(forHTTPHeaderField: "Content-Length"), "4096")
        XCTAssertEqual(headHTTP.value(forHTTPHeaderField: "Accept-Ranges"), "bytes")
        XCTAssertTrue(headData.isEmpty)

        var invalidRequest = URLRequest(url: base)
        invalidRequest.setValue("bytes=99999-", forHTTPHeaderField: "Range")
        let (_, invalidResponse) = try await session.data(for: invalidRequest)
        XCTAssertEqual((invalidResponse as? HTTPURLResponse)?.statusCode, 416)

        var malformedRequest = URLRequest(url: base)
        malformedRequest.setValue("bytes=abc-def", forHTTPHeaderField: "Range")
        let (_, malformedResponse) = try await session.data(for: malformedRequest)
        XCTAssertEqual((malformedResponse as? HTTPURLResponse)?.statusCode, 416)

        var emptySuffixRequest = URLRequest(url: base)
        emptySuffixRequest.setValue("bytes=-0", forHTTPHeaderField: "Range")
        let (_, emptySuffixResponse) = try await session.data(for: emptySuffixRequest)
        XCTAssertEqual((emptySuffixResponse as? HTTPURLResponse)?.statusCode, 416)
    }

    func testVideoStreamResolverReturnsPlayableURL() async throws {
        try XCTSkipUnless(ExternalToolInstaller.isInstalled(.ytDlp), "yt-dlp не установлен")
        let url = URL(string: "https://archive.org/download/dicksonfilmtwo/DicksonFilm_Low.mov")!
        let resolved = try await VideoStreamResolver.resolve(url: url)
        XCTAssertTrue(resolved.scheme == "http" || resolved.scheme == "https")
        XCTAssertFalse(resolved.absoluteString.isEmpty)
    }

    func testVideoLauncherPassesCustomHeadersToYtDlp() throws {
        try XCTSkipUnless(ExternalToolInstaller.isInstalled(.ytDlp), "yt-dlp не установлен")
        let destination = FileManager.default.temporaryDirectory.appendingPathComponent("SwiftLoadVideoHeaders-\(UUID().uuidString)", isDirectory: true)
        let launched = try ExternalDownloadLauncher.launch(
            kind: .video,
            url: URL(string: "https://videos.example.org/watch/123")!,
            destination: destination,
            customHeaders: ["Cookie": "session=test", "X-Test": "yes", "Bad Header": "skip"]
        )
        let arguments = launched.process.arguments ?? []
        launched.process.terminate()
        XCTAssertTrue(zip(arguments, arguments.dropFirst()).contains { $0 == "--config-locations" && $1 == "-" })
        XCTAssertFalse(arguments.contains { $0.contains("session=test") || $0.contains("X-Test") || $0.contains("Bad Header") })
        let configuration = try XCTUnwrap(ExternalDownloadLauncher.ytDlpHeaderConfiguration(["Cookie": "session=test", "X-Test": "yes", "Bad Header": "skip"]))
        XCTAssertTrue(configuration.contains("--add-headers 'Cookie: session=test'"))
        XCTAssertTrue(configuration.contains("--add-headers 'X-Test: yes'"))
        XCTAssertFalse(configuration.contains("Bad Header"))
        try? FileManager.default.removeItem(at: destination)
    }

    func testExternalOutputParsing() {
        let aria = ExternalOutputParser.parseProgress("[#abc123 1.5MiB/6.0MiB(25%) CN:4 DL:2.0MiB]")
        XCTAssertEqual(aria?.percent, 25)
        XCTAssertEqual(aria?.totalBytes, 6 * 1024 * 1024)
        XCTAssertEqual(aria?.downloadedBytes, Int64(1.5 * 1024 * 1024))
        XCTAssertEqual(aria?.speedBytesPerSecond, 2 * 1024 * 1024)

        let ytdlp = ExternalOutputParser.parseProgress("[download]  42.5% of   10.00MiB at  1.00MiB/s ETA 00:05")
        XCTAssertEqual(ytdlp?.percent, 42.5)
        XCTAssertEqual(ytdlp?.totalBytes, 10 * 1024 * 1024)
        XCTAssertEqual(ytdlp?.downloadedBytes, Int64(Double(10 * 1024 * 1024) * 0.425))
        XCTAssertEqual(ytdlp?.speedBytesPerSecond, 1024 * 1024)

        XCTAssertEqual(ExternalOutputParser.parseFinalPath("Download complete: /tmp/file.iso"), "/tmp/file.iso")
        XCTAssertEqual(ExternalOutputParser.parseFinalPath("[download] Destination: /tmp/video.mp4"), "/tmp/video.mp4")

        let bridgeProgress = ExternalOutputParser.parseProgress(#"{"type":"progress","downloaded":1024,"total":2048,"speed":512,"progress":0.5,"peers":7,"playbackDownloaded":768,"playbackTotal":2048,"files":[{"index":0,"downloaded":768,"total":2048,"selected":true},{"index":1,"downloaded":0,"total":512,"selected":false}],"pieceMap":[1,0.5,0]}"#)
        XCTAssertEqual(bridgeProgress?.percent, 50)
        XCTAssertEqual(bridgeProgress?.totalBytes, 2048)
        XCTAssertEqual(bridgeProgress?.downloadedBytes, 1024)
        XCTAssertEqual(bridgeProgress?.speedBytesPerSecond, 512)
        XCTAssertEqual(bridgeProgress?.peerCount, 7)
        XCTAssertEqual(bridgeProgress?.playbackDownloadedBytes, 768)
        XCTAssertEqual(bridgeProgress?.playbackTotalBytes, 2048)
        XCTAssertEqual(bridgeProgress?.fileProgress.count, 2)
        XCTAssertEqual(bridgeProgress?.fileProgress.first?.progress, 0.375)
        XCTAssertEqual(bridgeProgress?.fileProgress.last?.selected, false)
        XCTAssertEqual(bridgeProgress?.pieceMap, [1, 0.5, 0])
        XCTAssertEqual(ExternalOutputParser.parseStreamURL(#"{"type":"stream","url":"http://127.0.0.1:8000/webtorrent/hash/file.mp4"}"#)?.absoluteString, "http://127.0.0.1:8000/webtorrent/hash/file.mp4")
        XCTAssertEqual(ExternalOutputParser.parseFinalPath(#"{"type":"finalPath","path":"/tmp/Torrent"}"#), "/tmp/Torrent")
        XCTAssertTrue(ExternalOutputParser.parseDone(#"{"type":"done","path":"/tmp/Torrent"}"#))
    }

    func testNetworkClientIdentityFallsBackToDefault() {
        XCTAssertEqual(NetworkClientIdentity.effectiveUserAgent(""), NetworkClientIdentity.defaultUserAgent)
        XCTAssertEqual(NetworkClientIdentity.effectiveUserAgent("  Custom-Agent/1.0  "), "Custom-Agent/1.0")
    }

    func testTorrentTrackerListParsingAndMerging() throws {
        let parsed = TorrentTrackerList.parseTrackerList("""
        # comment
        udp://tracker.example:1337/announce

        https://tracker.example/announce
        udp://tracker.example:1337/announce
        javascript:bad
        """)
        XCTAssertEqual(parsed, ["udp://tracker.example:1337/announce", "https://tracker.example/announce"])

        let cache = FileManager.default.temporaryDirectory.appendingPathComponent("swiftload-trackers-\(UUID().uuidString).txt")
        setenv("SWIFTLOAD_TRACKER_CACHE", cache.path, 1)
        defer { unsetenv("SWIFTLOAD_TRACKER_CACHE") }
        try "udp://cached.example:1/announce\n".write(to: cache, atomically: true, encoding: .utf8)
        let merged = TorrentTrackerList.mergedTrackers(customTrackers: ["wss://custom.example/announce"], includeUpdatedList: true)
        XCTAssertEqual(merged.first, "wss://custom.example/announce")
        XCTAssertTrue(merged.contains("udp://cached.example:1/announce"))
        XCTAssertTrue(merged.contains("udp://tracker.opentrackr.org:1337/announce"))
        XCTAssertEqual(merged.count, Set(merged).count)
    }

    func testMagnetAddsMissingTrackersWithoutDuplicatingExisting() {
        let originalTracker = "udp://already.example:1/announce"
        let encodedOriginal = originalTracker.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
        let magnet = URL(string: "magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567&tr=\(encodedOriginal)")!
        let result = MagnetUtilities.magnetWithTrackers(magnet, trackers: [originalTracker, "udp://new.example:2/announce"])
        let components = URLComponents(url: result, resolvingAgainstBaseURL: false)
        let trackers = components?.queryItems?.filter { $0.name == "tr" }.compactMap(\.value) ?? []
        XCTAssertEqual(trackers.filter { $0 == originalTracker }.count, 1)
        XCTAssertTrue(trackers.contains("udp://new.example:2/announce"))
    }

    func testTorrentNetworkAndUserAgentSettingsDecodeWithDefaults() throws {
        let settings = try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8))
        XCTAssertEqual(settings.httpUserAgent, NetworkClientIdentity.defaultUserAgent)
        XCTAssertTrue(settings.torrentNetwork.autoUpdateTrackers)
        XCTAssertEqual(settings.torrentNetwork.torrentPort, 0)
        XCTAssertEqual(settings.torrentNetwork.maxConnections, 55)
        XCTAssertEqual(AppSettings(maximumParts: 100).maximumParts, 64)
    }

    func testSubtitleParserSupportsSRTAndVTT() {
        let srt = """
        1
        00:00:01,250 --> 00:00:03,500
        <i>Hello</i> cinema

        2
        00:00:04,000 --> 00:00:05,000
        Second line
        """
        let cues = SubtitleParser.parse(srt)
        XCTAssertEqual(cues.count, 2)
        XCTAssertEqual(cues[0].start, 1.25, accuracy: 0.001)
        XCTAssertEqual(cues[0].end, 3.5, accuracy: 0.001)
        XCTAssertEqual(cues[0].text, "Hello cinema")
        XCTAssertTrue(cues[1].contains(time: 4.5))
        XCTAssertFalse(cues[1].contains(time: 5.0))

        let vtt = """
        WEBVTT

        00:00:02.000 --> 00:00:04.000 align:start position:0%
        WebVTT cue
        """
        XCTAssertEqual(SubtitleParser.parse(vtt).first?.text, "WebVTT cue")
    }

    func testSubtitleFinderPrefersEnglishSibling() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("SwiftLoadSubtitleTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let video = directory.appendingPathComponent("Movie.mp4")
        try Data([1]).write(to: video)
        try Data([2]).write(to: directory.appendingPathComponent("Movie.ru.srt"))
        let english = directory.appendingPathComponent("Movie.en.srt")
        try Data([3]).write(to: english)
        XCTAssertEqual(SubtitleFinder.subtitleURL(forVideo: video)?.standardizedFileURL.path, english.standardizedFileURL.path)
    }

    func testNetworkDiagnosticReportEncodesConnectionAndPeerStats() throws {
        let report = NetworkDiagnosticReport(
            internetReachable: true,
            measuredBytesPerSecond: 12_345_678,
            activeDownloads: 2,
            activeConnections: 9,
            torrentPeers: 14,
            checks: [NetworkDiagnosticCheck(name: "internet", success: true, detail: "HTTP 200", durationMilliseconds: 42)]
        )
        let data = try XCTUnwrap(report.jsonString().data(using: .utf8))
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(NetworkDiagnosticReport.self, from: data)
        XCTAssertTrue(decoded.internetReachable)
        XCTAssertEqual(decoded.measuredBytesPerSecond, 12_345_678)
        XCTAssertEqual(decoded.activeDownloads, 2)
        XCTAssertEqual(decoded.activeConnections, 9)
        XCTAssertEqual(decoded.torrentPeers, 14)
        XCTAssertEqual(decoded.checks.first?.durationMilliseconds, 42)
    }

    func testTorrentMetadataParserReadsMultiVideoFixture() throws {
        let testFile = URL(fileURLWithPath: #filePath)
        let fixture = testFile
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/multi-video-test.torrent")
        let metadata = try TorrentMetadataParser.parse(fileAt: fixture)
        XCTAssertEqual(metadata.name, "Multi Video Test")
        XCTAssertEqual(metadata.files.map(\.path), ["small.mp4", "large.mp4", "notes.txt"])
        XCTAssertEqual(metadata.files.map(\.size), [100, 200, 10])
    }

    func testTorrentMetadataParserSanitizesTraversalAndEmptyPathComponents() throws {
        func bencodeString(_ value: String) -> String { "\(value.utf8.count):\(value)" }
        func torrentData(name: String, paths: [[String]]) -> Data {
            let files = "l" + paths.map { components in
                "d6:lengthi1e4:pathl" + components.map(bencodeString).joined() + "ee"
            }.joined() + "e"
            let info = "d4:name" + bencodeString(name) + "5:files" + files + "e"
            return Data(("d4:info" + info + "e").utf8)
        }

        let metadata = try TorrentMetadataParser.parse(data: torrentData(
            name: "../evil-root",
            paths: [["..", "evil.txt"], [""], ["nested", "..", "file.txt"], ["normal.txt"]]
        ))
        XCTAssertEqual(metadata.name, "__/evil-root")
        XCTAssertEqual(metadata.files.map(\.path), ["__/evil.txt", "_", "nested/__/file.txt", "normal.txt"])
        XCTAssertFalse(metadata.files.map(\.path).contains { $0.isEmpty })

        let singleFile = try TorrentMetadataParser.parse(data: Data("d4:infod4:name2:..6:lengthi1eee".utf8))
        XCTAssertEqual(singleFile.name, "__")
        XCTAssertEqual(singleFile.files.first?.path, "__")
    }
}
