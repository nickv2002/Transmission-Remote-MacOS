import AppKit
import XCTest

@MainActor
final class TorrentDateCellTests: XCTestCase {
    func testDateCellKeepsRelativeTextOnResizeAndClearsExactDateOnReuse() {
        let epoch = 1_700_000_000.0
        let cell = AddedDateCellView(frame: NSRect(x: 0, y: 0, width: 60, height: 22))
        cell.configure(epoch: epoch, midThreshold: 100, fullThreshold: 200, relativeText: "2 hours ago")
        XCTAssertEqual(cell.textField?.stringValue, "2 hours ago")
        XCTAssertEqual(cell.toolTip, Formatters.dateTime(epoch))
        XCTAssertEqual(cell.textField?.accessibilityHelp(), Formatters.dateTime(epoch))
        cell.setFrameSize(NSSize(width: 220, height: 22))
        cell.layoutSubtreeIfNeeded()
        XCTAssertEqual(cell.textField?.stringValue, "2 hours ago")

        cell.configure(epoch: 0, midThreshold: 100, fullThreshold: 200, relativeText: "—")
        XCTAssertEqual(cell.textField?.stringValue, "—")
        XCTAssertNil(cell.toolTip)
        XCTAssertNil(cell.textField?.accessibilityHelp())

        cell.configure(epoch: epoch, midThreshold: 100, fullThreshold: 200, relativeText: "2 hours ago")
        cell.configure(epoch: epoch, midThreshold: 100, fullThreshold: 200)
        XCTAssertEqual(cell.textField?.stringValue, Formatters.date(epoch))
        XCTAssertNil(cell.toolTip)
        XCTAssertNil(cell.textField?.accessibilityHelp())
        cell.setFrameSize(NSSize(width: 60, height: 22))
        cell.layoutSubtreeIfNeeded()
        XCTAssertEqual(cell.textField?.stringValue, Formatters.compactDate(epoch))
    }
}
