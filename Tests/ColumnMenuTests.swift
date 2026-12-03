import AppKit
import Testing


@Suite("Column header menu")
@MainActor
struct ColumnMenuTests {
    /// A column left out of the topic groups could never be shown or hidden.
    @Test func listsEveryColumnButNameOnce() throws {
        let c = MainWindowController(config: .default)
        defer { c.window?.close() }
        let menu = try #require(c.tableView.headerView?.menu)
        let listed = menu.items.compactMap { $0.representedObject as? String }
        #expect(listed.count == Set(listed).count)
        #expect(Set(listed) == Set(c.tableView.tableColumns.map(\.identifier.rawValue)).subtracting(["name"]))
    }

    @Test func worksWithNoTorrentSelected() throws {
        let c = MainWindowController(config: .default)
        defer { c.window?.close() }
        #expect(c.selectedTorrents.isEmpty)
        let items = try #require(c.tableView.headerView?.menu).items.filter { !$0.isSeparatorItem }
        #expect(items.allSatisfy { c.validateMenuItem($0) })
    }
}
