import AppKit
import Testing

@Suite("Sidebar multi-select trackers and folders")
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

    @Test func checkingMultipleTrackersAndFoldersUpdatesFilterAndFacetedCounts() throws {
        let sidebar = SidebarController()
        var reported: [SidebarFilter] = []
        sidebar.onFilterChange = { reported.append($0) }
        sidebar.update(with: sampleTorrents())
        sidebar.outlineView.expandItem(nil, expandChildren: true)

        // Tracker and folder rows use checkbox cells and are not outline-selectable.
        let alphaNode = try #require(node(in: sidebar, matching: .tracker("alpha.example")))
        #expect(!sidebar.outlineView(sidebar.outlineView, shouldSelectItem: alphaNode))
        let alphaCell = try #require(
            sidebar.outlineView(sidebar.outlineView, viewFor: nil, item: alphaNode) as? CheckFilterCellView
        )
        #expect(alphaCell.checkbox.state == .off)

        // Check alpha.example via its checkbox.
        alphaCell.checkbox.performClick(nil)
        #expect(sidebar.selectedFilter == SidebarFilter(status: .all, trackers: ["alpha.example"], folders: []))
        #expect(reported.last == sidebar.selectedFilter)

        // Faceted counts: Status reflects alpha.example (2 torrents: 1 downloading, 1 completed);
        // Trackers still show beta.example = 2 (available to add);
        // Folders reflect alpha.example (movies=1, tv=1, music=0).
        #expect(node(in: sidebar, matching: .status(.all))?.count == 2)
        #expect(node(in: sidebar, matching: .status(.downloading))?.count == 1)
        #expect(node(in: sidebar, matching: .tracker("beta.example"))?.count == 2)
        #expect(node(in: sidebar, matching: .folder("/data/movies"))?.count == 1)
        #expect(node(in: sidebar, matching: .folder("/data/tv"))?.count == 1)
        #expect(node(in: sidebar, matching: .folder("/data/music"))?.count == 0)

        // Check a second tracker (OR within Trackers) and a folder (AND across groups).
        sidebar.toggleTracker("beta.example")
        sidebar.toggleFolder("/data/movies")
        #expect(sidebar.selectedFilter == SidebarFilter(
            status: .all,
            trackers: ["alpha.example", "beta.example"],
            folders: ["/data/movies"]
        ))
        #expect(node(in: sidebar, matching: .status(.all))?.count == 2)
        #expect(node(in: sidebar, matching: .tracker("alpha.example"))?.count == 1)
        #expect(node(in: sidebar, matching: .tracker("beta.example"))?.count == 1)
    }

    @Test func headerClearButtonShowsOnlyWhenSectionHasCheckedItemsAndClearsThatSectionOnly() throws {
        let sidebar = SidebarController()
        sidebar.update(with: sampleTorrents())
        sidebar.outlineView.expandItem(nil, expandChildren: true)

        let trackersGroup = try #require(groupNode(in: sidebar, .trackers))
        let foldersGroup = try #require(groupNode(in: sidebar, .folders))
        let statusGroup = try #require(groupNode(in: sidebar, .status))

        // Initially all Clear buttons are hidden.
        let initialTrackersHeader = try #require(
            sidebar.outlineView(sidebar.outlineView, viewFor: nil, item: trackersGroup) as? SidebarHeaderCellView
        )
        #expect(initialTrackersHeader.clearButton.isHidden)

        // Check one tracker and one folder, and switch status to Downloading.
        sidebar.select(SidebarFilter(status: .downloading, trackers: ["alpha.example"], folders: ["/data/movies"]))

        let statusHeader = try #require(
            sidebar.outlineView(sidebar.outlineView, viewFor: nil, item: statusGroup) as? SidebarHeaderCellView
        )
        let trackersHeader = try #require(
            sidebar.outlineView(sidebar.outlineView, viewFor: nil, item: trackersGroup) as? SidebarHeaderCellView
        )
        let foldersHeader = try #require(
            sidebar.outlineView(sidebar.outlineView, viewFor: nil, item: foldersGroup) as? SidebarHeaderCellView
        )
        #expect(statusHeader.clearButton.isHidden)
        #expect(!trackersHeader.clearButton.isHidden)
        #expect(!foldersHeader.clearButton.isHidden)

        // Clicking Clear on Trackers clears only trackers, preserving status & folders.
        trackersHeader.clearButton.performClick(nil)
        #expect(sidebar.selectedFilter == SidebarFilter(status: .downloading, trackers: [], folders: ["/data/movies"]))
        #expect(!trackersGroup.hasActiveFilter)
        #expect(foldersGroup.hasActiveFilter)
    }

    @Test func headerClearButtonDoesNotOverlapGroupDisclosureButton() throws {
        let sidebar = SidebarController()
        sidebar.update(with: sampleTorrents())
        sidebar.toggleTracker("alpha.example")

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 150, height: 320),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        sidebar.scrollView.frame = window.contentView!.bounds
        window.contentView?.addSubview(sidebar.scrollView)
        sidebar.outlineView.expandItem(nil, expandChildren: true)
        window.layoutIfNeeded()
        sidebar.outlineView.layoutSubtreeIfNeeded()

        let trackersGroup = try #require(groupNode(in: sidebar, .trackers))
        let row = sidebar.outlineView.row(forItem: trackersGroup)
        let rowView = try #require(sidebar.outlineView.rowView(atRow: row, makeIfNecessary: true))
        let headerCell = try #require(rowView.view(atColumn: 0) as? SidebarHeaderCellView)
        let clearInRow = headerCell.convert(headerCell.clearButton.frame, to: rowView)

        if let disclosure = rowView.subviews.first(where: { $0.identifier?.rawValue == "NSOutlineViewShowHideButtonKey" }) {
            #expect(clearInRow.maxX <= disclosure.frame.minX,
                    "Clear button (\(clearInRow)) overlapped disclosure button (\(disclosure.frame))")
        }
        if let title = headerCell.textField {
            let titleInRow = headerCell.convert(title.frame, to: rowView)
            #expect(titleInRow.maxX <= clearInRow.minX)
        }
    }

    @Test func selectAllClearsTrackersAndFoldersEvenWhenStatusWasAlreadyAll() {
        let sidebar = SidebarController()
        var reported: [SidebarFilter] = []
        sidebar.onFilterChange = { reported.append($0) }
        sidebar.update(with: sampleTorrents())

        sidebar.toggleTracker("alpha.example")
        sidebar.toggleFolder("/data/movies")
        #expect(sidebar.selectedFilter.status == .all)

        reported.removeAll()
        sidebar.select(.all)
        #expect(sidebar.selectedFilter == .all)
        #expect(reported == [.all])
    }

    @Test func pruningDropsOnlyVanishedSelectionsAndNotifies() {
        let sidebar = SidebarController()
        var reported: [SidebarFilter] = []
        sidebar.onFilterChange = { reported.append($0) }
        let all = sampleTorrents()
        sidebar.update(with: all)

        sidebar.select(SidebarFilter(
            status: .all,
            trackers: ["alpha.example", "beta.example"],
            folders: ["/data/movies", "/data/music"]
        ))
        reported.removeAll()

        // Remove beta.example's /data/music torrent (id 4); /data/music vanishes,
        // while beta.example still has id 3 in /data/movies.
        sidebar.update(with: all.filter { $0.id != 4 })
        #expect(sidebar.selectedFilter == SidebarFilter(
            status: .all,
            trackers: ["alpha.example", "beta.example"],
            folders: ["/data/movies"]
        ))
        #expect(reported == [sidebar.selectedFilter])
    }

    @Test func mainWindowFiltersDisplayedListFreeSpaceTargetAndReveal() {
        let controller = MainWindowController(config: .default)
        defer { controller.window?.close() }
        controller.refresh.onTorrents?(sampleTorrents())
        #expect(controller.displayed.count == 4)

        // Checking one folder narrows displayed list and targets free-space at that folder.
        controller.sidebar.toggleFolder("/data/movies")
        #expect(controller.displayed.map(\.id) == [1, 3])
        #expect(controller.refresh.freeSpacePath == "/data/movies")

        // Checking a second folder expands displayed list (OR) and clears single-folder free-space target.
        controller.sidebar.toggleFolder("/data/tv")
        #expect(controller.displayed.map(\.id) == [1, 2, 3])
        #expect(controller.refresh.freeSpacePath == nil)

        // Adding a tracker narrows across facets (AND).
        controller.sidebar.toggleTracker("alpha.example")
        #expect(controller.displayed.map(\.id) == [1, 2])

        // Revealing a torrent hidden by multi-select filters resets the sidebar filter.
        controller.reveal(hashes: ["bbb2"])
        #expect(controller.sidebar.selectedFilter == .all)
        #expect(controller.displayed.count == 4)
        #expect(controller.selectedTorrents.map(\.id) == [4])
    }

    @Test func contextMenuExcludesOneAndInvertsSelectionOnTrackersAndFolders() throws {
        let sidebar = SidebarController()
        let torrents = sampleTorrents() + [
            TorrentFactory.make([
                "id": 5, "name": "Doc C", "hashString": "ccc1",
                "status": TorrentStatus.seeding.rawValue, "percentDone": 1.0,
                "trackers": [["announce": "https://gamma.example/announce"]],
                "downloadDir": "/data/docs",
            ]),
        ]
        sidebar.update(with: torrents)
        sidebar.outlineView.expandItem(nil, expandChildren: true)

        // Right-clicking an unchecked tracker in an unfiltered section offers Exclude (enabled)
        // and Invert Selection (disabled until something is checked).
        let alphaNode = try #require(node(in: sidebar, matching: .tracker("alpha.example")))
        let menu = NSMenu()
        menu.autoenablesItems = false
        sidebar.populateContextMenu(menu, for: alphaNode)
        let excludeItem = try #require(menu.items.first)
        #expect(excludeItem.title == "Exclude “alpha.example”")
        #expect(excludeItem.isEnabled)
        #expect(menu.items.count == 2)
        #expect(!menu.items[1].isEnabled) // Invert Selection disabled when empty

        // Invoking Exclude selects every tracker except alpha.example.
        NSApp.sendAction(try #require(excludeItem.action), to: excludeItem.target, from: excludeItem)
        #expect(sidebar.selectedFilter.trackers == ["beta.example", "gamma.example"])

        // Right-clicking beta.example now also excludes beta.example, leaving gamma.example.
        let betaNode = try #require(node(in: sidebar, matching: .tracker("beta.example")))
        menu.removeAllItems()
        sidebar.populateContextMenu(menu, for: betaNode)
        let excludeBeta = try #require(menu.items.first)
        NSApp.sendAction(try #require(excludeBeta.action), to: excludeBeta.target, from: excludeBeta)
        #expect(sidebar.selectedFilter.trackers == ["gamma.example"])

        // Invert Selection is now enabled and reverses back to alpha + beta.
        menu.removeAllItems()
        sidebar.populateContextMenu(menu, for: betaNode)
        let invertItem = try #require(menu.items.first(where: { $0.title == "Invert Selection" }))
        #expect(invertItem.isEnabled)
        NSApp.sendAction(try #require(invertItem.action), to: invertItem.target, from: invertItem)
        #expect(sidebar.selectedFilter.trackers == ["alpha.example", "beta.example"])

        // Same Exclude workflow works on Folders using the disambiguated label in the title.
        let moviesNode = try #require(node(in: sidebar, matching: .folder("/data/movies")))
        menu.removeAllItems()
        sidebar.populateContextMenu(menu, for: moviesNode)
        let excludeMovies = try #require(menu.items.first)
        #expect(excludeMovies.title == "Exclude “movies”")
        NSApp.sendAction(try #require(excludeMovies.action), to: excludeMovies.target, from: excludeMovies)
        #expect(sidebar.selectedFilter.folders == ["/data/tv", "/data/music", "/data/docs"])
        // Trackers selection stayed intact while excluding a folder.
        #expect(sidebar.selectedFilter.trackers == ["alpha.example", "beta.example"])
    }

    @Test func contextMenuDisablesExcludeWhenSectionHasOnlyOneItem() throws {
        let sidebar = SidebarController()
        sidebar.update(with: [
            TorrentFactory.make([
                "id": 1, "trackers": [["announce": "https://only.example/announce"]],
                "downloadDir": "/data/only",
            ]),
        ])
        sidebar.outlineView.expandItem(nil, expandChildren: true)

        let onlyTracker = try #require(node(in: sidebar, matching: .tracker("only.example")))
        let menu = NSMenu()
        menu.autoenablesItems = false
        sidebar.populateContextMenu(menu, for: onlyTracker)
        #expect(menu.items.first?.isEnabled == false)
    }

    @Test func labelContextMenuUsesSelectOtherLabelsAndMatchesCheckedLabels() throws {
        defer { UserDefaults.standard.removeObject(forKey: "SidebarLabelsExpanded") }
        let controller = MainWindowController(config: .default)
        defer { controller.window?.close() }
        controller.refresh.onTorrents?([
            TorrentFactory.make(["id": 1, "name": "Only A", "hashString": "h1", "labels": ["A"]]),
            TorrentFactory.make(["id": 2, "name": "A and B", "hashString": "h2", "labels": ["A", "B"]]),
            TorrentFactory.make(["id": 3, "name": "Only B", "hashString": "h3", "labels": ["B"]]),
            TorrentFactory.make(["id": 4, "name": "None", "hashString": "h4", "labels": []]),
        ])
        controller.sidebar.setShowsLabels(true)
        controller.sidebar.outlineView.expandItem(nil, expandChildren: true)

        let labelANode = try #require(node(in: controller.sidebar, matching: .label("A")))
        let menu = NSMenu()
        menu.autoenablesItems = false
        controller.sidebar.populateContextMenu(menu, for: labelANode)
        let actionItem = try #require(menu.items.first)
        #expect(actionItem.title == "Select Other Labels")
        #expect(actionItem.isEnabled)

        // Selecting other labels checks B; displayed rows and Select All match every torrent carrying B.
        NSApp.sendAction(try #require(actionItem.action), to: actionItem.target, from: actionItem)
        #expect(controller.sidebar.selectedFilter.labels == ["B"])
        #expect(controller.displayed.map(\.id) == [2, 3])
        controller.tableView.selectAll(nil)
        #expect(controller.selectedTorrents.map(\.id) == [2, 3])
    }

    @Test func facetCheckboxRemainsKeyboardFocusableWithoutStealingFocusOnClick() throws {
        let controller = MainWindowController(config: .default)
        let window = try #require(controller.window)
        defer { window.close() }
        controller.refresh.onTorrents?(sampleTorrents())
        controller.sidebar.outlineView.expandItem(nil, expandChildren: true)

        let alphaNode = try #require(node(in: controller.sidebar, matching: .tracker("alpha.example")))
        let cell = try #require(
            controller.sidebar.outlineView(controller.sidebar.outlineView, viewFor: nil, item: alphaNode) as? CheckFilterCellView
        )
        // Standard NSButton does not refuse first responder (keyboard navigation works when enabled).
        #expect(!cell.checkbox.refusesFirstResponder)
        #expect(type(of: cell.checkbox) == NSButton.self)

        // Clicking a facet while the torrent table has focus toggles the filter without stealing focus.
        window.makeFirstResponder(controller.tableView)
        cell.checkbox.performClick(nil)
        #expect(controller.sidebar.selectedFilter.trackers == ["alpha.example"])
        #expect(window.firstResponder === controller.tableView)
    }

    @Test func clearingCollapsedLabelFilterDropsLabelsFromFieldGroups() throws {
        UserDefaults.standard.removeObject(forKey: "SidebarLabelsExpanded")
        defer { UserDefaults.standard.removeObject(forKey: "SidebarLabelsExpanded") }

        let controller = MainWindowController(config: .default)
        defer { controller.window?.close() }
        // Select Files tab so Info tab doesn't force `.labels`, and keep Labels column hidden.
        controller.detailTabView.selectTabViewItem(withIdentifier: "files")
        controller.applyFieldGroups()
        controller.refresh.onTorrents?([
            TorrentFactory.make(["id": 1, "name": "Debian", "labels": ["linux"]]),
        ])
        controller.sidebar.setShowsLabels(true)

        let labelsGroup = try #require(groupNode(in: controller.sidebar, .labels))
        controller.sidebar.outlineView.expandItem(labelsGroup)
        #expect(controller.refresh.fieldGroups.contains(.labels))

        controller.sidebar.toggleLabel("linux")
        controller.sidebar.outlineView.collapseItem(labelsGroup)
        // Collapsed section with an active label filter keeps polling labels.
        #expect(controller.sidebar.needsLabels)
        #expect(controller.refresh.fieldGroups.contains(.labels))

        // Clearing the collapsed Labels section stops polling labels immediately.
        let header = try #require(
            controller.sidebar.outlineView(controller.sidebar.outlineView, viewFor: nil, item: labelsGroup) as? SidebarHeaderCellView
        )
        header.clearButton.performClick(nil)
        #expect(!controller.sidebar.needsLabels)
        #expect(!controller.refresh.fieldGroups.contains(.labels))
    }
}
