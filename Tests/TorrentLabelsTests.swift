import AppKit
import XCTest

/// Labels are opt-in: the logic that plans edits, and the proof that with the setting off
/// nothing about them reaches the wire, the sidebar, the column or the menus.
@MainActor
final class TorrentLabelsTests: XCTestCase {
    private func torrent(_ id: Int, _ labels: [String]) -> Torrent {
        TorrentFactory.make(["id": id, "hashString": "hash\(id)", "labels": labels])
    }

    // MARK: Parsing and planning

    func testNormalizedTrimsAndRefusesWhatTheDaemonWouldMangle() {
        XCTAssertEqual(TorrentLabels.normalized("  linux iso \n"), "linux iso")
        XCTAssertEqual(TorrentLabels.normalized("тег"), "тег")
        XCTAssertNil(TorrentLabels.normalized("   "))
        XCTAssertNil(TorrentLabels.normalized("a,b"))
        XCTAssertNil(TorrentLabels.normalized("a\u{07}b"))
    }

    func testCountsCountEachTorrentOncePerLabel() {
        let counts = TorrentLabels.counts(in: [torrent(1, ["a", "b", "a"]), torrent(2, ["a"]), torrent(3, [])])
        XCTAssertEqual(counts, ["a": 2, "b": 1])
    }

    func testAddPlansOneWritePerDistinctResultAndSkipsTorrentsThatHaveIt() {
        let torrents = [torrent(1, []), torrent(2, []), torrent(3, ["x"]), torrent(4, ["new"])]
        XCTAssertEqual(TorrentLabels.plan(.add("new"), for: torrents), [
            .init(labels: ["new"], hashes: ["hash1", "hash2"]),
            .init(labels: ["x", "new"], hashes: ["hash3"]),
        ])
    }

    func testRemoveKeepsTheOtherLabelsInOrder() {
        let torrents = [torrent(1, ["a", "b", "c"]), torrent(2, ["b"]), torrent(3, ["a"])]
        XCTAssertEqual(TorrentLabels.plan(.remove("b"), for: torrents), [
            .init(labels: ["a", "c"], hashes: ["hash1"]),
            .init(labels: [], hashes: ["hash2"]),
        ])
    }

    func testPlanIsEmptyWhenNothingChanges() {
        XCTAssertTrue(TorrentLabels.plan(.add("a"), for: [torrent(1, ["a"])]).isEmpty)
        XCTAssertTrue(TorrentLabels.plan(.remove("z"), for: [torrent(1, ["a"])]).isEmpty)
    }

    // MARK: Wire

    func testTorrentDecodesLabelsAndDefaultsToNone() {
        XCTAssertEqual(torrent(1, ["a", "b"]).labels, ["a", "b"])
        XCTAssertEqual(TorrentFactory.make().labels, [])
    }

    func testLabelsAreRequestedOnlyWithTheirGroup() {
        XCTAssertFalse(Torrent.fields(for: .all).contains("labels"))
        XCTAssertFalse(Torrent.requestedFields.contains("labels"))
        XCTAssertTrue(Torrent.fields(for: [.labels]).contains("labels"))
    }

    func testSessionSupportFollowsTheRPCVersion() {
        XCTAssertFalse(SessionInfo(version: "2.94", rpcVersion: 15).supportsLabels)
        XCTAssertTrue(SessionInfo(version: "3.00", rpcVersion: 16).supportsLabels)
        XCTAssertTrue(SessionInfo(version: "4.1.0", rpcVersion: 18, rpcSemver: "5.4.0").supportsLabels)
        XCTAssertFalse(SessionInfo(version: "?").supportsLabels)
    }

    // MARK: Setting

    func testSettingDefaultsOffAndRoundTrips() throws {
        XCTAssertFalse(AppConfig.default.showLabels)
        let on = AppConfig(servers: [.localhost], refreshSeconds: 4, showLabels: true)
        let decoded = try JSONDecoder().decode(AppConfig.self, from: JSONEncoder().encode(on))
        XCTAssertTrue(decoded.showLabels)
        let legacy = try JSONDecoder().decode(AppConfig.self, from: Data(#"{"servers":[],"refreshSeconds":4}"#.utf8))
        XCTAssertFalse(legacy.showLabels)
    }

    func testSettingsEditorAppliesTheCheckboxImmediately() {
        var editor = SettingsEditor(.default)
        XCTAssertFalse(editor.showLabels)
        XCTAssertTrue(editor.setShowLabels(true).showLabels)
        XCTAssertTrue(editor.showLabels)
    }

    // MARK: Filter and sidebar

    func testLabelFilterMatchesOnlyTorrentsCarryingIt() {
        let filter = SidebarFilter.label("a")
        XCTAssertTrue(filter.matches(torrent(1, ["a", "b"])))
        XCTAssertFalse(filter.matches(torrent(2, ["b"])))
    }

    private func groupTitles(_ sidebar: SidebarController) -> [String] {
        sidebar.outlineView.expandItem(nil, expandChildren: true)
        return (0..<sidebar.outlineView.numberOfRows).compactMap {
            (sidebar.outlineView.item(atRow: $0) as? SidebarController.Node).flatMap { $0.isGroup ? $0.title : nil }
        }
    }

    func testSidebarHasNoLabelsGroupUntilEnabled() {
        let sidebar = SidebarController()
        sidebar.update(with: [torrent(1, ["a"])])
        XCTAssertFalse(groupTitles(sidebar).contains("Labels"))
        sidebar.setShowsLabels(true)
        XCTAssertEqual(groupTitles(sidebar).last, "Labels")
        sidebar.setShowsLabels(false)
        XCTAssertFalse(groupTitles(sidebar).contains("Labels"))
    }

    func testNewLabelKeepsCollapsedSectionsCollapsed() {
        let sidebar = SidebarController(showsLabels: true)
        sidebar.update(with: [torrent(1, ["a"])])
        sidebar.outlineView.expandItem(nil, expandChildren: true)
        let status = (0..<sidebar.outlineView.numberOfRows)
            .compactMap { sidebar.outlineView.item(atRow: $0) as? SidebarController.Node }
            .first { $0.group == .status }
        sidebar.outlineView.collapseItem(status)
        sidebar.update(with: [torrent(1, ["a", "brand new"])])   // adds a row: a structural rebuild
        let rebuilt = (0..<sidebar.outlineView.numberOfRows)
            .compactMap { sidebar.outlineView.item(atRow: $0) as? SidebarController.Node }
        let statusAfter = rebuilt.first { $0.group == .status }
        let labelsAfter = rebuilt.first { $0.group == .labels }
        XCTAssertFalse(sidebar.outlineView.isItemExpanded(statusAfter), "collapsed stays collapsed")
        XCTAssertTrue(sidebar.outlineView.isItemExpanded(labelsAfter))
        XCTAssertEqual(labelsAfter?.children.count, 2)
    }

    func testSelectedLabelFallsBackToAllWhenLabelsAreSwitchedOff() {
        let sidebar = SidebarController(showsLabels: true)
        sidebar.update(with: [torrent(1, ["a"])])
        sidebar.select(.label("a"))
        XCTAssertEqual(sidebar.selectedFilter, .label("a"))
        sidebar.setShowsLabels(false)
        XCTAssertEqual(sidebar.selectedFilter, .all)
    }

    func testLabelFieldCompletesFromExistingLabelsButTakesNewOnes() {
        let field = MainWindowController.makeLabelField(suggestions: ["SICK", "linux"])
        XCTAssertTrue(field.completes)
        XCTAssertEqual(field.numberOfItems, 2)
        XCTAssertTrue(field.isEditable)
        field.stringValue = "brand new"
        XCTAssertEqual(TorrentLabels.normalized(field.stringValue), "brand new")
    }

    // MARK: Main window

    func testLabelControlsStayOutOfSightWhileOff() throws {
        let c = MainWindowController(config: .default)
        defer { c.window?.close() }
        let column = try XCTUnwrap(c.tableView.tableColumn(withIdentifier: .init("labels")))
        XCTAssertTrue(column.isHidden)
        let headerMenu = try XCTUnwrap(c.tableView.headerView?.menu)
        c.menuNeedsUpdate(headerMenu)
        XCTAssertEqual(headerMenu.items.first { $0.representedObject as? String == "labels" }?.isHidden, true)
        let rowMenu = c.rowContextMenu()
        for title in ["Add Label…", "Remove Label…"] {
            let item = try XCTUnwrap(rowMenu.items.first { $0.title == title })
            _ = c.validateMenuItem(item)
            XCTAssertTrue(item.isHidden, title)
            XCTAssertFalse(c.labelsAvailable)
        }
    }

    func testTurningLabelsOnShowsTheMenuItemsAndColumnChoice() throws {
        let c = MainWindowController(config: AppConfig(servers: [.localhost], refreshSeconds: 4, showLabels: true))
        defer { c.window?.close() }
        let headerMenu = try XCTUnwrap(c.tableView.headerView?.menu)
        c.menuNeedsUpdate(headerMenu)
        XCTAssertEqual(headerMenu.items.first { $0.representedObject as? String == "labels" }?.isHidden, false)
        XCTAssertTrue(try XCTUnwrap(c.tableView.tableColumn(withIdentifier: .init("labels"))).isHidden, "opt-in column stays hidden")
        let add = try XCTUnwrap(c.rowContextMenu().items.first { $0.title == "Add Label…" })
        _ = c.validateMenuItem(add)
        XCTAssertFalse(add.isHidden)
    }
}
