import XCTest

final class FormattersTests: XCTestCase {
    func testRenameSelectionLength() {
        XCTAssertEqual(Formatters.renameSelectionLength("movie.mkv"), 5)
        XCTAssertEqual(Formatters.renameSelectionLength("a.tar.gz"), 5)
        XCTAssertEqual(Formatters.renameSelectionLength("noext"), 5)
        XCTAssertEqual(Formatters.renameSelectionLength(".bashrc"), 7)
        XCTAssertEqual(Formatters.renameSelectionLength("trailing."), 9)
        XCTAssertEqual(Formatters.renameSelectionLength(""), 0)
    }

    func testSizeNonNegative() {
        XCTAssertFalse(Formatters.size(0).isEmpty)
        XCTAssertTrue(Formatters.size(1_048_576).contains("MB"))
        // Negative byte counts are clamped to zero, never rendered as "-".
        XCTAssertFalse(Formatters.size(-100).contains("-"))
    }

    func testSpeedBlankWhenZero() {
        XCTAssertEqual(Formatters.speed(0), "")
        XCTAssertEqual(Formatters.speed(-5), "")
    }

    func testSpeedHasPerSecondSuffix() {
        XCTAssertTrue(Formatters.speed(1_048_576).hasSuffix("/s"))
    }

    func testPercentClamped() {
        XCTAssertEqual(Formatters.percent(0), "0%")
        XCTAssertEqual(Formatters.percent(0.5), "50%")
        XCTAssertEqual(Formatters.percent(1), "100%")
        XCTAssertEqual(Formatters.percent(1.5), "100%")
        XCTAssertEqual(Formatters.percent(-1), "0%")
    }

    func testPercentRoundsDown() {
        XCTAssertEqual(Formatters.percent(0.997), "99%")
        XCTAssertEqual(Formatters.percent(0.9996, precise: true), "99.9%")
        XCTAssertEqual(Formatters.percent(0.29), "29%")
        XCTAssertEqual(Formatters.percent(0.29, precise: true), "29.0%")
        XCTAssertEqual(Formatters.percent(1.0.nextDown), "99%")
        XCTAssertEqual(Formatters.percent(1.0.nextDown, precise: true), "99.9%")
        XCTAssertEqual(Formatters.percent(1), "100%")
        XCTAssertEqual(Formatters.percent(1, precise: true), "100.0%")
    }

    func testRatio() {
        XCTAssertEqual(Formatters.ratio(1.5), "1.50")
        XCTAssertEqual(Formatters.ratio(0), "0.00")
        XCTAssertEqual(Formatters.ratio(-1), "∞")
    }

    func testEtaSpecialValues() {
        XCTAssertEqual(Formatters.eta(-1), "∞")
        XCTAssertEqual(Formatters.eta(-2), "")
        XCTAssertEqual(Formatters.eta(0), "Done")
    }

    func testEtaDurations() {
        XCTAssertEqual(Formatters.eta(45), "45s")
        XCTAssertEqual(Formatters.eta(90), "1m 30s")
        XCTAssertEqual(Formatters.eta(3_600), "1h 0m")
        XCTAssertEqual(Formatters.eta(90_000), "1d 1h")
    }

    func testDatesEmptyForNonPositiveEpoch() {
        XCTAssertEqual(Formatters.compactDate(0), "—")
        XCTAssertEqual(Formatters.compactDateTime(0), "—")
        XCTAssertEqual(Formatters.date(0), "—")
        XCTAssertEqual(Formatters.dateTime(-1), "—")
    }

    func testDatesNonEmptyForRealEpoch() {
        let epoch = 1_700_000_000.0
        XCTAssertNotEqual(Formatters.compactDate(epoch), "—")
        XCTAssertNotEqual(Formatters.date(epoch), "—")
        // compactDateTime joins date + time with a plain space (no locale comma).
        XCTAssertFalse(Formatters.compactDateTime(epoch).contains(","))
    }

    @MainActor
    func testRelativeDateCountsBackFromNow() {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: "en_US")
        formatter.dateTimeStyle = .numeric
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let ago = { (seconds: Double) in
            Formatters.relativeDate(now.timeIntervalSince1970 - seconds, relativeTo: now, formatter: formatter)
        }
        XCTAssertEqual(ago(25 * 60), "25 minutes ago")
        XCTAssertEqual(ago(4 * 86_400), "4 days ago")
        // Just added, or ahead of the reference (daemon clock skew), never reads "in …".
        XCTAssertEqual(ago(0), "1 second ago")
        XCTAssertEqual(ago(-90), "1 second ago")
    }

    @MainActor
    func testRelativeDateShowsDashForMissingEpoch() {
        for epoch: Double in [0, -1, .nan, .infinity] {
            XCTAssertEqual(Formatters.relativeDate(epoch), "—")
        }
    }

    func testPeerCountWithKnownTotal() {
        XCTAssertEqual(Formatters.peerCount(connected: 3, total: 12), "3/12")
    }

    func testPeerCountWithUnknownTotal() {
        XCTAssertEqual(Formatters.peerCount(connected: 3, total: -1), "3")
    }
}
