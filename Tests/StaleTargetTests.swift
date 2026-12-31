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

    @Test func thePeersTabFollowsTheHashNotTheNumericID() throws {
        let c = controller()
        defer { c.window?.close() }
        let peersTab = try #require(c.detailTabView.tabViewItems.first { ($0.identifier as? String) == "peers" })
        c.detailTabView.selectTabViewItem(peersTab)
        try select("A", in: c)
        let server = c.refresh.activeServerConfig.id
        #expect(c.peersTarget == .init(serverID: server, hash: "aaa"))
        // Never shown, so it retargets but doesn't fetch.
        #expect(!c.isDetailOnScreen)
        #expect(c.peersFetchTask == nil)

        // A restarted daemon hands id 1 to another torrent: a new target, rows dropped.
        c.peers = [TorrentPeer(address: "10.0.0.1", port: 1)]
        c.refresh.onTorrents?([TorrentFactory.make(["id": 1, "name": "A", "hashString": "ccc"]), b])
        #expect(c.peersTarget?.hash != "aaa")
        #expect(c.peers.isEmpty)

        c.detailTabView.selectTabViewItem(at: 0)
        #expect(c.peersTarget == nil)
    }

    /// The first list after connecting has no hashes. Nothing may then mistake one
    /// torrent for another, or name one by an empty hash.
    @Test func aListWithoutHashesTargetsOnlyWhatWasPicked() throws {
        let c = MainWindowController(config: .default)
        defer { c.window?.close() }
        let slim = [TorrentFactory.make(["id": 1, "name": "A", "hashString": ""]),
                    TorrentFactory.make(["id": 2, "name": "B", "hashString": ""])]
        c.refresh.onTorrents?(slim)
        try select("A", in: c)
        let menu = try #require(c.tableView.menu)
        c.menuNeedsUpdate(menu)
        func item(_ title: String) throws -> NSMenuItem { try #require(menu.items.first { $0.title == title }) }
        let remove = try item("Remove Torrent")
        #expect(c.selectionForAction(remove).map(\.name) == ["A"])
        #expect(c.identifiedSelection(remove).isEmpty)
        for title in ["Rename…", "Move…", "Remove Torrent", "Remove Torrent + Data…"] {
            #expect(!c.validateMenuItem(try item(title)), "\(title) needs the hash")
        }
        #expect(c.validateMenuItem(try item("Verify")))
        c.loadPropertiesIfNeeded()
        #expect(c.propertiesPane.target == nil)

        // The hashes arrive under the open menu.
        c.refresh.onTorrents?([a, b])
        #expect(c.identifiedSelection(remove).map(\.hashString) == ["aaa"])
        #expect(c.validateMenuItem(remove))
    }

    @Test func fileMenuItemsKeepTheFilesTheMenuOpenedOn() throws {
        let c = controller()
        defer { c.window?.close() }
        try select("A", in: c)
        c.applyFetchedFiles([TorrentFile(index: 0, name: "x", length: 1, bytesCompleted: 0, wanted: true, priorityRaw: FilePriority.low.rawValue),
                             TorrentFile(index: 1, name: "y", length: 2, bytesCompleted: 0, wanted: true, priorityRaw: FilePriority.high.rawValue)])
        c.filesOutline.selectRowIndexes([0], byExtendingSelection: false)
        let menu = try #require(c.filesOutline.menu)
        c.menuNeedsUpdate(menu)
        // A re-sort moves the rows, and the selection moves to the other file.
        c.filesOutline.sortDescriptors = [NSSortDescriptor(key: TorrentFileSortKey.size.rawValue, ascending: false)]
        c.applyFetchedFiles(c.files)
        c.filesOutline.selectRowIndexes([0], byExtendingSelection: false)
        #expect(c.targetedFileIndices() == [1])

        let rename = try #require(menu.items.first { $0.title == "Rename…" })
        #expect(c.targetedFileIndices(rename) == [0])
        #expect(c.targetedSingleNode(rename)?.path == "x")
        let high = try #require(menu.items.first { $0.title == "Priority" }?.submenu?.items.first)
        #expect(c.targetedFileIndices(high) == [0])
        #expect(c.targetedFilePriorities(high) == [.low])

        // Another torrent by the time of the click: nothing.
        try select("B", in: c)
        #expect(c.targetedFileIndices(rename).isEmpty)
        #expect(c.targetedSingleNode(rename) == nil)
    }

    @Test func copyRemotePathInTheFilesListTakesFilesAndFolders() throws {
        let c = controller()
        defer { c.window?.close() }
        try select("A", in: c)
        c.applyFetchedFiles(["dir/x", "y"].enumerated().map {
            TorrentFile(index: $0.offset, name: $0.element, length: 1, bytesCompleted: 0, wanted: true,
                        priorityRaw: FilePriority.normal.rawValue)
        })
        let expected = (0..<c.filesOutline.numberOfRows).compactMap { c.filesOutline.item(atRow: $0) as? FileNode }
            .map { a.remotePath(fileName: $0.path) }
        c.filesOutline.selectRowIndexes(IndexSet(0..<c.filesOutline.numberOfRows), byExtendingSelection: false)

        // Never `.general`: that is the user's own clipboard.
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        c.copyFilePaths(nil, to: pasteboard)
        #expect(pasteboard.string(forType: .string) == expected.joined(separator: "\n"))
        #expect(expected.contains(a.remotePath(fileName: "dir")))

        // ⌘C and ⇧⌘C reach the outline before the window controller's torrent copies.
        #expect(c.filesOutline.responds(to: #selector(NSText.copy(_:))))
        #expect(c.filesOutline.responds(to: #selector(MainWindowController.copyRemotePathSelected(_:))))
    }
}
