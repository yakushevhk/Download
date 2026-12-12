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
    }

    func testMagnetURLAndDisplayName() {
        let magnet = "magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567&dn=ubuntu.iso"
        XCTAssertTrue(URLHelpers.isDownloadableURL(magnet))
        XCTAssertEqual(URLHelpers.fileName(from: URL(string: magnet)!), "ubuntu.iso")
    }

    func testExternalOutputParsing() {
        let aria = ExternalOutputParser.parseProgress("[#abc123 1.5MiB/6.0MiB(25%) CN:4 DL:2.0MiB]")
        XCTAssertEqual(aria?.percent, 25)
        XCTAssertEqual(aria?.totalBytes, 6 * 1024 * 1024)
        XCTAssertEqual(aria?.downloadedBytes, Int64(1.5 * 1024 * 1024))

        let ytdlp = ExternalOutputParser.parseProgress("[download]  42.5% of   10.00MiB at  1.00MiB/s ETA 00:05")
        XCTAssertEqual(ytdlp?.percent, 42.5)
        XCTAssertEqual(ytdlp?.totalBytes, 10 * 1024 * 1024)
        XCTAssertEqual(ytdlp?.downloadedBytes, Int64(Double(10 * 1024 * 1024) * 0.425))

        XCTAssertEqual(ExternalOutputParser.parseFinalPath("Download complete: /tmp/file.iso"), "/tmp/file.iso")
        XCTAssertEqual(ExternalOutputParser.parseFinalPath("[download] Destination: /tmp/video.mp4"), "/tmp/video.mp4")
    }
}
