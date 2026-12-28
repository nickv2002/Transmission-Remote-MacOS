import AppKit
import XCTest

/// Labels are opt-in: the logic that plans edits, and the proof that with the setting off
/// nothing about them reaches the wire, the sidebar, the column or the menus.
@MainActor
final class TorrentLabelsTests: XCTestCase {
    private func item(_ id: Int, _ labels: [String]) -> (hash: String, labels: [String]) { ("hash\(id)", labels) }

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
        let torrents = [item(1, []), item(2, []), item(3, ["x"]), item(4, ["new"])]
        XCTAssertEqual(TorrentLabels.plan(.add("new"), for: torrents), [
            .init(labels: ["new"], hashes: ["hash1", "hash2"]),
            .init(labels: ["x", "new"], hashes: ["hash3"]),
        ])
    }

    func testRemoveKeepsTheOtherLabelsInOrder() {
        let torrents = [item(1, ["a", "b", "c"]), item(2, ["b"]), item(3, ["a"])]
        XCTAssertEqual(TorrentLabels.plan(.remove("b"), for: torrents), [
            .init(labels: ["a", "c"], hashes: ["hash1"]),
            .init(labels: [], hashes: ["hash2"]),
        ])
    }

    func testPlanIsEmptyWhenNothingChanges() {
        XCTAssertTrue(TorrentLabels.plan(.add("a"), for: [item(1, ["a"])]).isEmpty)
        XCTAssertTrue(TorrentLabels.plan(.remove("z"), for: [item(1, ["a"])]).isEmpty)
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

    func testSidebarShowsLabelsOnlyForADaemonThatHasThem() {
        let sidebar = SidebarController()
        sidebar.update(with: [torrent(1, ["a"])])
        XCTAssertFalse(groupTitles(sidebar).contains("Labels"), "an unsupported daemon has no Labels section")
        sidebar.setShowsLabels(true)
        XCTAssertEqual(groupTitles(sidebar).last, "Labels")
        sidebar.setShowsLabels(false)
        XCTAssertFalse(groupTitles(sidebar).contains("Labels"))
    }

    func testNewLabelKeepsCollapsedSectionsCollapsed() {
        let sidebar = SidebarController()
        sidebar.setShowsLabels(true)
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

    func testSelectedLabelFallsBackToAllWhenTheDaemonLosesLabels() {
        let sidebar = SidebarController()
        sidebar.setShowsLabels(true)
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

    func testLabelsAreOnlyFetchedWhileSomethingShowsThem() {
        // Before the sidebar reads it: other sidebar tests leave the section expanded.
        UserDefaults.standard.removeObject(forKey: "SidebarLabelsExpanded")
        let sidebar = SidebarController()
        XCTAssertFalse(sidebar.needsLabels, "unsupported daemon")
        sidebar.setShowsLabels(true)
        var changes = 0
        sidebar.onLabelsExpansionChange = { changes += 1 }
        sidebar.update(with: [torrent(1, ["a"])])
        XCTAssertFalse(sidebar.needsLabels, "the section starts collapsed")
        let labels = (0..<sidebar.outlineView.numberOfRows)
            .compactMap { sidebar.outlineView.item(atRow: $0) as? SidebarController.Node }.first { $0.group == .labels }
        sidebar.outlineView.expandItem(labels)
        XCTAssertTrue(sidebar.needsLabels)
        XCTAssertEqual(changes, 1)
        sidebar.outlineView.collapseItem(labels)
        XCTAssertFalse(sidebar.needsLabels)
        XCTAssertEqual(changes, 2)
        UserDefaults.standard.removeObject(forKey: "SidebarLabelsExpanded")
    }

    func testLabelFilterKeepsLabelsFlowingEvenIfTheSectionIsCollapsed() {
        let sidebar = SidebarController()
        sidebar.setShowsLabels(true)
        sidebar.update(with: [torrent(1, ["a"])])
        sidebar.select(.label("a"))
        XCTAssertTrue(sidebar.needsLabels)
    }

    func testFieldGroupsAskForLabelsOnlyWhereTheyShow() throws {
        let c = MainWindowController(config: .default)
        defer { c.window?.close() }
        XCTAssertFalse(c.refresh.fieldGroups.contains(.labels), "nothing on screen shows labels")
    }

    func testLabelsAppearInTheInfoPaneOnlyWhenPresent() {
        let with = InfoGridView.fields(for: torrent(1, ["a", "b"]))
        XCTAssertTrue(with.contains { $0.caption == "Labels" && $0.value == "a, b" })
        XCTAssertFalse(InfoGridView.fields(for: torrent(2, [])).contains { $0.caption == "Labels" })
    }

    func testLabelMenuItemsAreHiddenWithoutDaemonSupport() throws {
        let c = MainWindowController(config: .default)
        defer { c.window?.close() }
        XCTAssertFalse(c.labelsAvailable)
        let headerMenu = try XCTUnwrap(c.tableView.headerView?.menu)
        c.menuNeedsUpdate(headerMenu)
        XCTAssertEqual(headerMenu.items.first { $0.representedObject as? String == "labels" }?.isHidden, true)
        for title in ["Add Label…", "Remove Label…"] {
            let item = try XCTUnwrap(c.rowContextMenu().items.first { $0.title == title })
            _ = c.validateMenuItem(item)
            XCTAssertTrue(item.isHidden, title)
        }
        XCTAssertTrue(try XCTUnwrap(c.tableView.tableColumn(withIdentifier: .init("labels"))).isHidden)
    }
}
