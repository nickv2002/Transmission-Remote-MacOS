import AppKit
import Testing


@Suite("Actions keep their target", .serialized)
@MainActor
struct StaleTargetTests {
    private let a = TorrentFactory.make(["id": 1, "name": "A", "hashString": "aaa"])
    private let b = TorrentFactory.make(["id": 2, "name": "B", "hashString": "bbb"])

    private func controller() -> MainWindowController {
        let c = MainWindowController(config: .default)
        c.refresh.onTorrents?([a, b])
        return c
    }

    private func select(_ name: String, in c: MainWindowController) throws {
        let row = try #require(c.displayed.firstIndex { $0.name == name })
        c.tableView.selectRowIndexes([row], byExtendingSelection: false)
    }

    @Test func rowMenuItemsKeepTheRowsTheMenuOpenedOn() throws {
        let c = controller()
        defer { c.window?.close() }
        try select("A", in: c)
        let menu = try #require(c.tableView.menu)
        c.menuNeedsUpdate(menu)
        try select("B", in: c)

        let rename = try #require(menu.items.first { $0.title == "Rename…" })
        #expect(c.selectionForAction(rename).map(\.name) == ["A"])
        let queued = try #require(menu.items.first { $0.title == "Queue" }?.submenu?.items.first)
        #expect(c.selectionForAction(queued).map(\.name) == ["A"])
        #expect(c.selectionForAction().map(\.name) == ["B"])

        // Gone by the time of the click: nothing, never whatever else is selected.
        c.refresh.onTorrents?([b])
        #expect(c.selectionForAction(rename).isEmpty)
    }

    @Test func aClosedRowMenuLeavesNoShortcutOnItsOldRows() throws {
        let c = controller()
        defer { c.window?.close() }
        try select("A", in: c)
        c.menuNeedsUpdate(try #require(c.tableView.menu))
        try select("B", in: c)

        let save = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
            windowNumber: c.window?.windowNumber ?? 0, context: nil,
            characters: "s", charactersIgnoringModifiers: "s", isARepeat: false, keyCode: 1))
        #expect(!c.tableView.performKeyEquivalent(with: save))
        #expect(c.window?.performKeyEquivalent(with: save) == false)
    }

    @Test func aReconnectingSettingsSaveDropsTheOldTorrents() throws {
        let c = controller()
        defer { c.window?.close() }
        let files = try #require(c.detailTabView.tabViewItems.first { ($0.identifier as? String) == "files" })
        c.detailTabView.selectTabViewItem(files)
        try select("A", in: c)
        #expect(c.filesTorrentId == 1)

        var config = AppConfig.default
        c.applyConfig(config)
        #expect(c.displayed.count == 2)

        config.servers[0].port += 1
        let pinned = try #require(c.tableView.menu)
        c.menuNeedsUpdate(pinned)
        c.applyConfig(config)
        c.refresh.stop()
        // The same hashes on the new server aren't what the menu was opened on.
        c.refresh.onTorrents?([a, b])
        #expect(c.selectionForAction(pinned.items.first).isEmpty)
        config.servers[0].port += 1
        c.applyConfig(config)
        c.refresh.stop()
        #expect(c.displayed.isEmpty)
        #expect(c.selectionForAction().isEmpty)
        #expect(c.filesTorrentId == nil)
    }
}
