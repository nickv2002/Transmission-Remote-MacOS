import XCTest

final class FormattersTests: XCTestCase {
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

    func testDurationUsesTimeForZero() {
        XCTAssertEqual(Formatters.duration(0), "0s")
        XCTAssertEqual(Formatters.duration(90_000), "1d 1h")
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

    func testRelativeDatesUseNumericUnitsInEnglishAndRussian() {
        let reference = Date(timeIntervalSince1970: 1_700_000_000)
        let twoHoursEarlier = reference.timeIntervalSince1970 - 7_200
        let english = Formatters.relativeDateFormatter(locale: Locale(identifier: "en_US"))
        let russian = Formatters.relativeDateFormatter(locale: Locale(identifier: "ru_RU"))
        XCTAssertEqual(Formatters.relativeDate(twoHoursEarlier, relativeTo: reference, formatter: english), "2 hours ago")
        XCTAssertEqual(Formatters.relativeDate(twoHoursEarlier, relativeTo: reference, formatter: russian), "2 часа назад")
        let later = reference.addingTimeInterval(3_600)
        XCTAssertEqual(Formatters.relativeDate(twoHoursEarlier, relativeTo: later, formatter: english), "3 hours ago")
    }

    func testRelativeDatesShowDashForMissingOrNonFiniteEpoch() {
        let formatter = Formatters.relativeDateFormatter()
        let reference = Date(timeIntervalSince1970: 1_700_000_000)
        for epoch: Double in [0, -1, .nan, .infinity] {
            XCTAssertEqual(Formatters.relativeDate(epoch, relativeTo: reference, formatter: formatter), "—")
        }
    }

    func testRelativeDatesUseRussianMinuteForms() {
        let reference = Date(timeIntervalSince1970: 1_700_000_000)
        let russian = Formatters.relativeDateFormatter(locale: Locale(identifier: "ru_RU"))
        for (minutes, expected) in [(1, "1 минуту назад"), (2, "2 минуты назад"), (5, "5 минут назад")] {
            let epoch = reference.timeIntervalSince1970 - Double(minutes * 60)
            XCTAssertEqual(Formatters.relativeDate(epoch, relativeTo: reference, formatter: russian), expected)
        }
    }

    func testPeerCountWithKnownTotal() {
        XCTAssertEqual(Formatters.peerCount(connected: 3, total: 12), "3/12")
    }

    func testPeerCountWithUnknownTotal() {
        XCTAssertEqual(Formatters.peerCount(connected: 3, total: -1), "3")
    }
}
