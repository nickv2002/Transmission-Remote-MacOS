import AppKit
import Testing


@Suite("Torrent list error and empty-search presentation", .serialized)
@MainActor
struct TorrentErrorRowTests {
    @Test func reusedNameCellClearsTheWarning() {
        let cell = TorrentNameCellView()
        cell.configure(name: "Broken", error: "Disk unavailable")
        #expect(cell.imageView?.isHidden == false)
        #expect(cell.imageView?.toolTip == "Disk unavailable")
        cell.configure(name: "Ordinary", error: nil)
        #expect(cell.imageView?.isHidden == true)
        #expect(cell.textField?.stringValue == "Ordinary")
    }

    @Test func aSearchWithNoRowsOffersToClearItself() throws {
        let c = MainWindowController(config: .default)
        defer { c.window?.close() }
        c.refresh.onTorrents?([TorrentFactory.make(["id": 1, "name": "A"])])
        #expect(c.searchEmptyState.isHidden)
        c.setSearchText("zzz")
        #expect(!c.searchEmptyState.isHidden)
        let clear = try #require(c.searchEmptyState.views.last as? NSButton)
        clear.performClick(nil)
        #expect(c.searchEmptyState.isHidden)
        #expect(c.displayed.count == 1)
    }
}
