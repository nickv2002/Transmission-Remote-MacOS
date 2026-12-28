import AppKit
import Testing

@Suite("Sidebar multi-selection")
@MainActor
struct SidebarMultiSelectTests {
    private func sampleTorrents() -> [Torrent] {
        [
            TorrentFactory.make([
                "id": 1, "name": "Movie A", "hashString": "aaa1",
                "status": TorrentStatus.downloading.rawValue, "percentDone": 0.4,
                "trackers": [["announce": "https://alpha.example/announce"]],
                "downloadDir": "/data/movies",
            ]),
            TorrentFactory.make([
                "id": 2, "name": "Show A", "hashString": "aaa2",
                "status": TorrentStatus.seeding.rawValue, "percentDone": 1.0,
                "trackers": [["announce": "https://alpha.example/announce"]],
                "downloadDir": "/data/tv",
            ]),
            TorrentFactory.make([
                "id": 3, "name": "Movie B", "hashString": "bbb1",
                "status": TorrentStatus.downloading.rawValue, "percentDone": 0.7,
                "trackers": [["announce": "https://beta.example/announce"]],
                "downloadDir": "/data/movies",
            ]),
            TorrentFactory.make([
                "id": 4, "name": "Album B", "hashString": "bbb2",
                "status": TorrentStatus.stopped.rawValue, "percentDone": 1.0,
                "trackers": [["announce": "https://beta.example/announce"]],
                "downloadDir": "/data/music",
            ]),
        ]
    }

    private func node(in sidebar: SidebarController, matching item: SidebarController.Item) -> SidebarController.Node? {
        let outline = sidebar.outlineView
        for row in 0..<outline.numberOfRows {
            if let node = outline.item(atRow: row) as? SidebarController.Node, node.item == item {
                return node
            }
        }
        return nil
    }

    private func groupNode(in sidebar: SidebarController, _ group: SidebarGroup) -> SidebarController.Node? {
        let outline = sidebar.outlineView
        for row in 0..<outline.numberOfRows {
            if let node = outline.item(atRow: row) as? SidebarController.Node, node.group == group {
                return node
            }
        }
        return nil
    }

    /// What a ⌘-click (`extending`) or plain click on the row does.
    private func click(_ sidebar: SidebarController, _ item: SidebarController.Item, extending: Bool = false) throws {
        let outline = sidebar.outlineView
        let row = outline.row(forItem: node(in: sidebar, matching: item))
        var proposed = extending ? outline.selectedRowIndexes : []
        proposed.formSymmetricDifference([row])
        outline.selectRowIndexes(
            sidebar.outlineView(outline, selectionIndexesForProposedSelection: proposed),
            byExtendingSelection: false)
    }

    private func loaded() -> SidebarController {
        let sidebar = SidebarController()
        sidebar.update(with: sampleTorrents())
        sidebar.outlineView.expandItem(nil, expandChildren: true)
        return sidebar
    }

    @Test func clickReplacesAndCommandClickAdds() throws {
        let sidebar = loaded()
        try click(sidebar, .status(.downloading))
        try click(sidebar, .tracker("alpha.example"))
        #expect(sidebar.selectedFilter == .tracker("alpha.example"))

        try click(sidebar, .status(.downloading), extending: true)
        try click(sidebar, .status(.stopped), extending: true)
        try click(sidebar, .tracker("beta.example"), extending: true)
        #expect(sidebar.selectedFilter == SidebarFilter(
            statuses: [.downloading, .stopped], trackers: ["alpha.example", "beta.example"]))
        // Counts reflect the other sections only.
        #expect(node(in: sidebar, matching: .folder("/data/movies"))?.count == 2)

        try click(sidebar, .tracker("alpha.example"), extending: true)
        #expect(sidebar.selectedFilter.trackers == ["beta.example"])
    }

    @Test func allIsExclusive() throws {
        let sidebar = loaded()
        try click(sidebar, .tracker("alpha.example"), extending: true)
        #expect(sidebar.selectedItems() == [.tracker("alpha.example")])
        try click(sidebar, .status(.all), extending: true)
        #expect(sidebar.selectedItems() == [.status(.all)])
        #expect(sidebar.selectedFilter == .all)
    }

    @Test func rangeSkipsHeaders() throws {
        let sidebar = loaded()
        let outline = sidebar.outlineView
        let allRows = IndexSet(integersIn: 0..<outline.numberOfRows)
        outline.selectRowIndexes([1], byExtendingSelection: false)
        let rows = sidebar.outlineView(outline, selectionIndexesForProposedSelection: allRows)
        #expect(rows.allSatisfy { (outline.item(atRow: $0) as? SidebarController.Node)?.isGroup == false })
    }

    @Test func collapsingASectionKeepsItsFilterAndExpandingReselectsIt() throws {
        let sidebar = loaded()
        try click(sidebar, .status(.downloading))
        try click(sidebar, .tracker("alpha.example"), extending: true)
        let trackers = try #require(groupNode(in: sidebar, .trackers))
        defer { sidebar.outlineView.expandItem(trackers) }

        sidebar.outlineView.collapseItem(trackers)
        #expect(sidebar.selectedFilter == SidebarFilter(statuses: [.downloading], trackers: ["alpha.example"]))
        sidebar.outlineView.expandItem(trackers)
        #expect(sidebar.selectedItems() == [.status(.downloading), .tracker("alpha.example")])
    }

    @Test func collapsingTheOnlySelectedSectionKeepsItsFilter() throws {
        let sidebar = loaded()
        try click(sidebar, .tracker("alpha.example"))
        let trackers = try #require(groupNode(in: sidebar, .trackers))
        defer { sidebar.outlineView.expandItem(trackers) }

        sidebar.outlineView.collapseItem(trackers)
        #expect(sidebar.selectedFilter == .tracker("alpha.example"))
        sidebar.outlineView.expandItem(trackers)
        #expect(sidebar.selectedItems() == [.tracker("alpha.example")])
    }

    @Test func pruningDropsOnlyVanishedSelectionsQuietly() {
        let sidebar = loaded()
        var reported: [SidebarFilter] = []
        sidebar.onFilterChange = { reported.append($0) }
        sidebar.select(SidebarFilter(trackers: ["alpha.example"], folders: ["/data/movies", "/data/music"]))
        reported.removeAll()

        sidebar.update(with: sampleTorrents().filter { $0.id != 4 })
        #expect(sidebar.selectedFilter == SidebarFilter(trackers: ["alpha.example"], folders: ["/data/movies"]))
        #expect(reported.isEmpty)
        #expect(sidebar.selectedItems().count == 2)
    }

    @Test func mainWindowFiltersListFreeSpaceTargetAndReveal() throws {
        let controller = MainWindowController(config: .default)
        defer { controller.window?.close() }
        controller.refresh.onTorrents?(sampleTorrents())
        controller.sidebar.outlineView.expandItem(nil, expandChildren: true)

        try click(controller.sidebar, .folder("/data/movies"))
        #expect(controller.displayed.map(\.id) == [1, 3])
        #expect(controller.refresh.freeSpacePath == "/data/movies")

        try click(controller.sidebar, .folder("/data/tv"), extending: true)
        #expect(controller.displayed.map(\.id) == [1, 2, 3])
        #expect(controller.refresh.freeSpacePath == nil)

        controller.reveal(hashes: ["bbb2"])
        #expect(controller.sidebar.selectedFilter == .all)
        #expect(controller.selectedTorrents.map(\.id) == [4])
    }

    @Test func invertSelectsTheRestOfTheSection() throws {
        let sidebar = loaded()
        // An unselected row: everything but it.
        sidebar.invertSelection(clicked: .folder("/data/movies"))
        #expect(sidebar.selectedFilter.folders == ["/data/tv", "/data/music"])
        // A selected row: the opposite of the selection, leaving other sections alone.
        try click(sidebar, .tracker("alpha.example"), extending: true)
        sidebar.invertSelection(clicked: .folder("/data/tv"))
        #expect(sidebar.selectedFilter == SidebarFilter(trackers: ["alpha.example"], folders: ["/data/movies"]))
        #expect(sidebar.selectedItems() == [.tracker("alpha.example"), .folder("/data/movies")])
    }
}
