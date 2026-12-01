import AppKit
import XCTest

/// Switching servers clears the torrent model; the sidebar must follow, or the
/// previous server's Status / Tracker / Folder counts linger while the new
/// server is unreachable (`MainWindowController.selectServer` calls
/// `sidebar.update(with: [])`).
@MainActor
final class SidebarResetTests: XCTestCase {
    private func statusCounts(_ sidebar: SidebarController) -> [Int] {
        let outline = sidebar.outlineView
        var counts: [Int] = []
        for row in 0..<outline.numberOfRows {
            if let node = outline.item(atRow: row) as? SidebarController.Node, !node.isGroup {
                counts.append(node.count)
            }
        }
        return counts
    }

    func testUpdatingWithNoTorrentsZeroesEveryCount() {
        let sidebar = SidebarController()
        sidebar.outlineView.expandItem(nil, expandChildren: true)
        sidebar.update(with: [TorrentFactory.make(["id": 1]), TorrentFactory.make(["id": 2])])
        sidebar.outlineView.expandItem(nil, expandChildren: true)
        XCTAssertTrue(statusCounts(sidebar).contains { $0 > 0 }, "precondition: counts populated")

        sidebar.update(with: [])
        sidebar.outlineView.expandItem(nil, expandChildren: true)
        XCTAssertFalse(statusCounts(sidebar).isEmpty)
        XCTAssertTrue(statusCounts(sidebar).allSatisfy { $0 == 0 })
    }

    func testTrackerAndFolderRowsDisappearWhenTorrentsAreCleared() {
        let sidebar = SidebarController()
        sidebar.update(with: [TorrentFactory.make(["id": 1])])
        sidebar.outlineView.expandItem(nil, expandChildren: true)
        let populated = statusCounts(sidebar).count
        sidebar.update(with: [])
        sidebar.outlineView.expandItem(nil, expandChildren: true)
        XCTAssertLessThan(statusCounts(sidebar).count, populated)
    }

    func testSidebarLabelRowsCountTorrentsAndDistinguishExactStrings() {
        let sidebar = SidebarController(defaults: nil)
        let tor = TorrentFactory.make(["labels": ["Linux", "Linux", "linux", "é", "e\u{301}", "é [U+00E9]"]])
        sidebar.update(with: [tor, TorrentFactory.make(["id": 2, "labels": ["Linux"]])])
        XCTAssertTrue(labelRows(in: sidebar).isEmpty)

        sidebar.setShowsLabels(true)
        let rows = labelRows(in: sidebar)
        XCTAssertEqual(rows.count, 5)
        let counts = Dictionary(rows.map { ($0.label, $0.count) }, uniquingKeysWith: +)
        XCTAssertEqual(counts, [TorrentLabel("Linux"): 2, TorrentLabel("linux"): 1,
                                TorrentLabel("é"): 1, TorrentLabel("e\u{301}"): 1, TorrentLabel("é [U+00E9]"): 1])
        XCTAssertEqual(Set(rows.map(\.title)), ["Linux", "linux", "é [U+00E9] (2)", "e\u{301} [U+0065 U+0301]", "é [U+00E9]"])
        XCTAssertEqual(rows.first(where: { $0.label == TorrentLabel("é") })?.title, "é [U+00E9] (2)")

        sidebar.update(with: [TorrentFactory.make(["labels": ["é"]])])
        XCTAssertEqual(labelRows(in: sidebar).map(\.title), ["é"])
    }

    func testHiddenOrVanishedLabelRestoresAllAndVisibilityPersists() throws {
        let suite = "SidebarResetTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let sidebar = SidebarController(defaults: defaults)
        var filters: [SidebarFilter] = []
        sidebar.onFilterChange = { filters.append($0) }
        let label = TorrentLabel("Linux")
        let tor = TorrentFactory.make(["labels": [label.name]])

        XCTAssertFalse(sidebar.showsLabels)
        sidebar.setShowsLabels(true)
        XCTAssertTrue(SidebarController(defaults: defaults).showsLabels)
        sidebar.update(with: [tor])
        let row = try XCTUnwrap(labelRows(in: sidebar).first?.row)
        sidebar.outlineView.selectRowIndexes([row], byExtendingSelection: false)
        sidebar.update(with: [TorrentFactory.make()])
        XCTAssertEqual(sidebar.selectedFilter, .all)

        sidebar.update(with: [tor])
        let restoredRow = try XCTUnwrap(labelRows(in: sidebar).first?.row)
        sidebar.outlineView.selectRowIndexes([restoredRow], byExtendingSelection: false)
        sidebar.setShowsLabels(false)
        XCTAssertEqual(sidebar.selectedFilter, .all)
        XCTAssertEqual(filters, [.label(label), .all, .label(label), .all])
        XCTAssertFalse(SidebarController(defaults: defaults).showsLabels)
    }

    private func labelRows(in sidebar: SidebarController) -> [(label: TorrentLabel, title: String, count: Int, row: Int)] {
        let outline = sidebar.outlineView
        return (0..<outline.numberOfRows).compactMap { row in
            guard let node = outline.item(atRow: row) as? SidebarController.Node,
                  case .label(let label) = node.filter else { return nil }
            return (label, node.title, node.count, row)
        }
    }
}
