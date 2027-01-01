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

    private func folderTorrents(_ dirs: [String]) -> [Torrent] {
        dirs.enumerated().map { index, dir in
            TorrentFactory.make(["id": index + 1, "hashString": "f\(index)", "downloadDir": dir])
        }
    }

    private let shows = [
        "/data/movies",
        "/data/tv/X-Files/Season 1", "/data/tv/X-Files/Season 2",
        "/data/tv/Twin Peaks/Season 1",
    ]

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

    @Test func foldersNestStartClosedAndCountDescendants() throws {
        let sidebar = SidebarController()
        sidebar.update(with: folderTorrents(shows))
        let tv = try #require(node(in: sidebar, matching: .folder("/data/tv")))
        #expect(tv.count == 3)
        #expect(tv.children.map(\.title) == ["Twin Peaks/Season 1", "X-Files"])
        #expect(tv.children.map(\.count) == [1, 2])
        #expect(!sidebar.outlineView.isItemExpanded(tv))
        #expect(node(in: sidebar, matching: .folder("/data/tv/X-Files")) == nil)
    }

    @Test func openFoldersSurvivePollsAndReloads() throws {
        let sidebar = SidebarController()
        let outline = sidebar.outlineView
        sidebar.update(with: folderTorrents(shows))
        func row(_ dir: String) -> SidebarController.Node? { node(in: sidebar, matching: .folder(dir)) }
        outline.expandItem(row("/data/tv"))
        outline.expandItem(row("/data/tv/X-Files"))

        // Same structure: the rows stay, only counts change.
        let tv = try #require(row("/data/tv"))
        sidebar.update(with: folderTorrents(shows + ["/data/tv/X-Files/Season 2"]))
        #expect(row("/data/tv") === tv)
        #expect(tv.count == 4)
        #expect(row("/data/tv/X-Files/Season 2")?.count == 2)

        // A new folder reloads the outline.
        sidebar.update(with: folderTorrents(shows + ["/data/music"]))
        #expect(row("/data/tv/X-Files/Season 1") != nil)

        // A closed parent remembers what was open inside it, through a reload too.
        outline.collapseItem(row("/data/tv"))
        sidebar.update(with: folderTorrents(shows))
        outline.expandItem(row("/data/tv"))
        #expect(row("/data/tv/X-Files/Season 1") != nil)

        // So does a closed section header.
        let folders = try #require(groupNode(in: sidebar, .folders))
        outline.collapseItem(folders)
        sidebar.update(with: folderTorrents(shows + ["/data/music"]))
        outline.expandItem(groupNode(in: sidebar, .folders))
        outline.expandItem(row("/data/tv"))
        #expect(row("/data/tv/X-Files/Season 1") != nil)

        outline.collapseItem(row("/data/tv/X-Files"))
        sidebar.update(with: folderTorrents(shows + ["/data/music"]))
        #expect(row("/data/tv/X-Files") != nil)
        #expect(row("/data/tv/X-Files/Season 1") == nil)
    }

    @Test func aClosedFolderKeepsItsSelectedRowsThroughCommandClick() throws {
        let sidebar = SidebarController()
        sidebar.update(with: folderTorrents(shows))
        sidebar.outlineView.expandItem(nil, expandChildren: true)
        let season: SidebarController.Item = .folder("/data/tv/X-Files/Season 1")
        try click(sidebar, season)
        let tv = try #require(node(in: sidebar, matching: .folder("/data/tv")))
        sidebar.outlineView.collapseItem(tv)
        #expect(sidebar.selectedFilter == .folder("/data/tv/X-Files/Season 1"))

        // The click's modifiers come from the current event.
        let event = try #require(NSEvent.keyEvent(
            with: .flagsChanged, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: 0,
            context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 55))
        NSApplication.shared.postEvent(event, atStart: true)
        _ = NSApp.nextEvent(matching: .flagsChanged, until: .distantPast, inMode: .default, dequeue: true)
        try #require(NSApp.currentEvent?.modifierFlags.contains(.command) == true)
        defer {
            if let clear = NSEvent.keyEvent(
                with: .flagsChanged, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 55) {
                NSApp.postEvent(clear, atStart: true)
                _ = NSApp.nextEvent(matching: .flagsChanged, until: .distantPast, inMode: .default, dequeue: true)
            }
        }

        try click(sidebar, .folder("/data/movies"), extending: true)
        #expect(sidebar.selectedFilter.folders == ["/data/movies", "/data/tv/X-Files/Season 1"])
        sidebar.outlineView.expandItem(tv)
        #expect(sidebar.selectedItems().count == 2)
    }

    @Test func aSelectedFolderFollowsChainCompression() {
        let sidebar = SidebarController()
        sidebar.update(with: folderTorrents(shows))
        sidebar.select(.folder("/data/tv"))
        sidebar.update(with: folderTorrents(shows.filter { !$0.contains("Twin Peaks") }))
        #expect(sidebar.selectedFilter == .folder("/data/tv/X-Files"))
    }

    @Test func invertingAFolderSkipsItsSubtreeAndAncestors() {
        let sidebar = SidebarController()
        sidebar.update(with: folderTorrents(shows))
        sidebar.invertSelection(clicked: .folder("/data/tv/X-Files/Season 1"))
        #expect(sidebar.selectedFilter.folders == [
            "/data/movies", "/data/tv/Twin Peaks/Season 1", "/data/tv/X-Files/Season 2",
        ])
        sidebar.select(.folder("/data/tv"))
        sidebar.invertSelection(clicked: .folder("/data/tv"))
        #expect(sidebar.selectedFilter.folders == ["/data/movies"])
    }

    @Test func flatFolderListLabelsBySuffixAndMatchesExactly() {
        let dirs = ["/d/Movies", "/d/Movies/4K", "/d/X/Season 1", "/d/Y/Season 1"]
        let torrents = folderTorrents(dirs)
        let sidebar = SidebarController()
        sidebar.update(with: torrents)
        sidebar.select(.folder("/d/Movies"))
        #expect(torrents.filter { sidebar.selectedFilter.matches($0) }.count == 2)

        sidebar.setShowsFolderTree(false)
        let titles = (0..<sidebar.outlineView.numberOfRows).compactMap { row -> String? in
            guard let node = sidebar.outlineView.item(atRow: row) as? SidebarController.Node,
                  case .folder = node.item else { return nil }
            return node.title
        }
        #expect(titles == ["4K", "Movies", "X/Season 1", "Y/Season 1"])
        #expect(torrents.filter { sidebar.selectedFilter.matches($0) }.count == 1)
        sidebar.invertSelection(clicked: .folder("/d/Movies"))
        #expect(sidebar.selectedFilter.folders == Set(dirs).subtracting(["/d/Movies"]))

        sidebar.select(.all)
        #expect(sidebar.selectedFilter == .all)
        #expect(AppConfig.default.showFolderTree)
    }
}
