import AppKit
import Quartz

/// Top-level window: a torrent table, a detail pane, a toolbar of actions, and a
/// status bar. Owns the `RefreshController` that drives live updates.
final class MainWindowController: NSWindowController {
    let refresh: RefreshController
    /// True while a toolbar group builds its member items (the server item is standalone otherwise).
    var buildingToolbarGroup = false

    let tableView = TorrentTableView()
    private let infoGrid = InfoGridView()
    /// The Info tab's piece-map row above the grid (`+Pieces.swift`).
    let pieceMap = PieceMapView()
    /// Status bar: the connection under the sidebar, list totals under the list.
    let connectionLabel = NSTextField(labelWithString: "")
    let statusLabel = NSTextField(labelWithString: "")
    /// Whole-server speed sparkline at the status bar's right edge.
    private let rateSparkline = RateSparklineView()

    /// Bottom-left fetch indicator: an animated spinner while a poll is in flight,
    /// a static dot (tinted by connection state) when idle.
    private let fetchSpinner = NSProgressIndicator()
    private let idleDot = NSImageView()

    /// The toast currently on screen, if any, so a new toast can replace it at once.
    private weak var activeToast: ToastView?

    /// Detail-pane tabs (Info / Files / Trackers / Peers), the per-file tree
    /// (NSOutlineView), and the trackers and peers tables (NSTableView).
    let detailTabView = NSTabView()
    let filesOutline = FilesOutlineView()
    let trackersTable = NSTableView()
    let peersTable = NSTableView()

    /// Source-list sidebar of status / tracker / folder filter groups.
    let sidebar: SidebarController
    /// Shown over the list when a search leaves no rows.
    let searchEmptyState = NSStackView()
    /// The active sidebar filter applied before the search filter.
    private var activeFilter: SidebarFilter { sidebar.selectedFilter }
    /// Lowercased hashes `reveal(hashes:)` is still waiting to select.
    private var pendingReveal: Set<String> = []

    /// Files currently shown in the Files tab, and which torrent they belong to.
    var files: [TorrentFile] = []
    var filesTorrentId: Int?
    /// In-flight files fetch, so a new selection can cancel a stale one.
    var filesFetchTask: Task<Void, Never>?
    /// Orders poll fetches against post-RPC refetches of the file list.
    var filesFetchSequence = FetchSequencer()
    /// Peers currently shown in the Peers tab, and which torrent they belong
    /// to. `peers` holds the daemon's own order; `displayedPeers` is what the
    /// table renders (after the header sort) — the same model/view split as
    /// `torrents`/`displayed`.
    var peers: [TorrentPeer] = []
    var displayedPeers: [TorrentPeer] = []
    var peersTarget: PeerTarget?
    /// In-flight peers fetch, so a new selection can cancel a stale one.
    var peersFetchTask: Task<Void, Never>?
    /// The piece bitfield shown by the Info tab's map, and which torrent it
    /// belongs to.
    var pieces: TorrentPieces?
    var piecesTorrentId: Int?
    /// In-flight pieces fetch, so a new selection can cancel a stale one.
    var piecesFetchTask: Task<Void, Never>?
    /// Trackers currently shown in the Trackers tab, and which torrent they
    /// belong to — same model/view split as `peers`/`displayedPeers`.
    var trackers: [TrackerStatsInfo] = []
    var displayedTrackers: [TrackerStatsInfo] = []
    var trackersTorrentId: Int?
    /// In-flight trackers fetch, so a new selection can cancel a stale one.
    var trackersFetchTask: Task<Void, Never>?
    /// Ticks the Update In countdown between polls.
    var trackersCountdownTimer: Timer?
    /// The Files tab's tree view of `files` (the outline's top-level items).
    var filesTopLevel: [FileNode] = []
    /// Relative paths of folders the user has expanded — the expansion identity
    /// that survives the tree rebuild each poll (session-only, not persisted).
    var expandedFolderPaths: Set<String> = []
    /// Open a newly selected torrent's single root folder once, on first build.
    var filesAutoExpandRoot = false

    /// The applied title bar + toolbar layout (see `applyToolbarLayout`).
    var toolbarLayout: ToolbarLayout = .default
    var onToolbarLayoutChange: ((ToolbarLayout) -> Void)?
    var displayModeObservation: NSKeyValueObservation?
    var displayModeMenuFilter: ToolbarDisplayModeMenuFilter?
    var toolbarVisibilityObservation: NSKeyValueObservation?
    /// Asks the app delegate to open Settings on the active server's Speed tab (Edit Presets…).
    var onEditPresets: (() -> Void)?
    /// Server Settings toolbar button: the active server's last-used Settings tab.
    var onServerSettings: (() -> Void)?
    /// Every new `session-get` for the active server (Settings follows speed limits).
    var onSessionObserved: ((SessionInfo?) -> Void)?

    /// Full sorted model — every torrent from the server.
    var torrents: [Torrent] = []

    /// Default disposition of a `.torrent` file after the daemon accepts it
    /// (from Settings); the Add dialog seeds its per-add dropdown from this.
    var removeTorrentFileMethod: TorrentFileRemoval = .none
    /// Settings: show the Add options sheet, or add straight away (see `AppConfig`).
    var showAddOptions = true
    /// Files tab: folders above files while a column sort is active.
    var filesFoldersFirst = true
    /// Settings → General: show the Info tab's piece-map row (`+Pieces.swift`).
    var showPieceMap = true
    /// View ▸ Show Status Icons.
    private var showStatusIcons = true
    /// View ▸ Show Seed Ratio Progress.
    private var showSeedRatioProgress = false
    /// Down/Up as shown in the list; passes raw rates through unless smoothing is on.
    private var speedHistory = TorrentSpeedHistory()
    var showPeerCountry = false
    /// Settings: pick up a torrent link copied to the clipboard on activation.
    var addLinksFromClipboard = false

    /// Adds waiting to be shown/performed, FIFO (see `MainWindowController+Add`).
    var pendingAdds: [AddRequest] = []
    /// The Properties tab of the detail pane; follows the table selection.
    let propertiesPane = TorrentPropertiesPane()
    /// True while an Add options sheet from the queue is on screen.
    var isPresentingQueuedAdd = false
    /// Links recently queued, so the same magnet arriving twice in quick
    /// succession (copied, then clicked) only opens one sheet.
    var recentAddLinks: [(link: String, at: Date)] = []
    /// `NSPasteboard.general.changeCount` last inspected by the clipboard pickup.
    var lastPasteboardChangeCount = NSPasteboard.general.changeCount

    /// Width thresholds (pt) for the Added and Completed columns' three date forms, measured once
    /// from representative strings so each form appears right as it starts to fit:
    /// below `mid` → numeric date; `mid`..<`full` → numeric date+time; ≥`full` →
    /// full date+time.
    private lazy var addedWidthThresholds: (mid: CGFloat, full: CGFloat) = {
        let epoch = Date(timeIntervalSince1970: 1_700_000_000).timeIntervalSince1970
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: NSFont.systemFontSize)]
        func width(_ s: String) -> CGFloat { (s as NSString).size(withAttributes: attrs).width + 16 }
        return (mid: width(Formatters.compactDateTime(epoch)), full: width(Formatters.date(epoch)))
    }()

    /// The rows are last time's, shown dimmed at launch until the server answers.
    /// They can't be selected or acted on: their ids may name other torrents by now.
    private(set) var showsSavedList = false {
        didSet { if showsSavedList != oldValue { tableView.alphaValue = showsSavedList ? 0.5 : 1 } }
    }

    /// What the table actually renders: `torrents` after applying `filterText`.
    /// Keeping this derived list lets the search filter the view without touching
    /// the model, the refresh loop, or the sort.
    private(set) var displayed: [Torrent] = []

    /// Current search text; empty means "show everything".
    private var filterText = ""

    /// How the search box matches: fuzzy subsequence (ranked) or exact substring.
    enum SearchMode: Int { case fuzzy, exact }

    /// The Move dialog's combo box, held only while that sheet is open so its
    /// "Browse…" button (a plain target-action `NSButton`) can reach it.
    var pendingMoveCombo: NSComboBox?

    /// UserDefaults key persisting the chosen match mode across launches.
    private static let searchModeDefaultsKey = "SearchMode"

    /// Restored from UserDefaults so the choice survives relaunch; when the key
    /// has never been written the mode defaults to `.exact`.
    private(set) var searchMode: SearchMode = {
        guard let raw = UserDefaults.standard.object(forKey: searchModeDefaultsKey) as? Int,
              let mode = SearchMode(rawValue: raw) else { return .exact }
        return mode
    }()

    /// Switch match mode (from the search field's magnifying-glass menu) and re-filter.
    func setSearchMode(_ mode: SearchMode) {
        guard mode != searchMode else { return }
        searchMode = mode
        UserDefaults.standard.set(mode.rawValue, forKey: Self.searchModeDefaultsKey)
        let ids = selectedTorrentIds()
        rebuildDisplayed()
        tableView.reloadData()
        restoreSelection(ids)
        updateDetail()
        updateStatusBar(state: refresh.state)
        updateSearchPlaceholder()
        window?.toolbar?.validateVisibleItems()
    }

    /// Reflect the active match mode in the search field's placeholder text.
    func updateSearchPlaceholder() {
        searchField?.placeholderString = searchMode == .fuzzy
            ? String(localized: "Fuzzy filter by name")
            : String(localized: "Exact filter by name")
    }

    /// The placeholder string for the current search mode (used when the search
    /// toolbar item is first created).
    var searchPlaceholder: String {
        searchMode == .fuzzy ? String(localized: "Fuzzy filter by name") : String(localized: "Exact filter by name")
    }

    /// The active search/filter text (e.g. for AppleScript's `search text`).
    var currentSearchText: String { filterText }

    /// Set the search/filter text directly (AppleScript's `search text`) and
    /// re-filter, mirroring `searchChanged(_:)` for a programmatic caller with no
    /// `NSSearchField` sender.
    func setSearchText(_ text: String) {
        let selectedIds = selectedTorrentIds()
        filterText = text
        rebuildDisplayed()
        tableView.reloadData()
        restoreSelection(selectedIds)
        updateDetail()
        updateStatusBar(state: refresh.state)
        window?.toolbar?.validateVisibleItems()
        searchField?.stringValue = text
    }

    /// Select the torrents with the given (RPC) ids — AppleScript's `select`
    /// command and the `selection` property setter.
    func selectTorrents(withIds ids: Set<Int>) {
        restoreSelection(ids)
        updateDetail()
        window?.toolbar?.validateVisibleItems()
    }

    /// Brings the window forward and selects these torrents (a clicked download
    /// notification), clearing the search and sidebar filter if they hide one.
    func reveal(hashes: [String]) {
        bringToFront()
        pendingReveal = Set(hashes.map { $0.lowercased() })
        revealPending(waitForMissing: true)
    }

    /// A torrent added while the window was minimized isn't in the list until
    /// the next refresh, so a reveal missing one waits for that once.
    private func revealPending(waitForMissing: Bool) {
        // A list without hashes can't say whether they are there.
        guard !pendingReveal.isEmpty, torrents.allSatisfy(\.isIdentified) else { return }
        let matches = torrents.filter { pendingReveal.contains($0.hashString.lowercased()) }
        if waitForMissing, matches.count < pendingReveal.count { return }
        pendingReveal = []
        let ids = Set(matches.map(\.id))
        guard !ids.isEmpty else { return }
        func allShown() -> Bool { ids.isSubset(of: displayed.map(\.id)) }
        if !allShown(), !filterText.isEmpty { setSearchText("") }
        if !allShown() { sidebar.select(.all) }
        selectTorrents(withIds: ids)
        if let row = displayed.firstIndex(where: { ids.contains($0.id) }) { tableView.scrollRowToVisible(row) }
        window?.makeFirstResponder(tableView)
    }

    /// The toolbar's search field, retained so ⌘F can focus it.
    weak var searchField: NSSearchField?

    /// Make the toolbar search field first responder (wired to the ⌘F Find menu).
    func focusSearch() {
        guard let searchField else { return }
        window?.makeFirstResponder(searchField)
    }

    // Column identifiers double as sort keys.
    private enum Column: String, CaseIterable {
        case queue, name, size, remaining, status, progress, down, up, eta, ratio, uploaded, ratioLimit
        case added, addedRelative, completed, seedingTime, lastActivity, tracker, location, error, seeds, peers, priority, labels

        /// The header menu, by topic. Every column but Name, which can't be hidden.
        static let menuGroups: [[Column]] = [
            [.size, .remaining, .progress, .down, .up, .eta],
            [.ratio, .ratioLimit, .uploaded, .seedingTime],
            [.seeds, .peers, .tracker, .location],
            [.added, .addedRelative, .completed, .lastActivity],
            [.queue, .status, .priority, .error, .labels],
        ]

        var title: String {
            switch self {
            case .queue: return "#"
            case .name: return String(localized: "Name")
            case .size: return String(localized: "Size")
            case .remaining: return String(localized: "Remaining", comment: "Column: bytes still to download, not time")
            case .status: return String(localized: "Status")
            case .progress: return String(localized: "Progress")
            case .down: return String(localized: "↓ Speed")
            case .up: return String(localized: "↑ Speed")
            case .eta: return String(localized: "ETA")
            case .ratio: return String(localized: "Ratio")
            case .uploaded: return String(localized: "Uploaded")
            case .ratioLimit: return String(localized: "Ratio Limit")
            case .added: return String(localized: "Added")
            case .addedRelative: return String(localized: "Added (Relative)", comment: "Column: how long ago the torrent was added, e.g. “5 minutes ago”")
            case .completed: return String(localized: "Completed")
            case .seedingTime: return String(localized: "Seeding Time")
            case .lastActivity: return String(localized: "Last Activity")
            case .tracker: return String(localized: "Tracker")
            case .location: return String(localized: "Location")
            case .error: return String(localized: "Error")
            case .seeds: return String(localized: "Seeds")
            case .peers: return String(localized: "Peers")
            case .priority: return String(localized: "Priority")
            case .labels: return String(localized: "Labels")
            }
        }

        var width: CGFloat {
            switch self {
            case .queue: return 40
            case .name: return 260
            case .size: return 80
            case .remaining: return 80
            case .status: return 110
            case .progress: return 90
            case .down, .up: return 80
            case .eta: return 70
            case .ratio: return 60
            case .uploaded: return 80
            case .ratioLimit: return 80
            case .added, .completed, .lastActivity: return 130
            case .addedRelative: return 110
            case .seedingTime: return 100
            case .tracker: return 150
            case .location: return 200
            case .error: return 200
            case .seeds, .peers: return 70
            case .priority: return 70
            case .labels: return 140
            }
        }

        /// Columns hidden by default (still toggleable from the header menu).
        var hiddenByDefault: Bool {
            switch self {
            case .size, .remaining, .uploaded, .ratioLimit, .added, .addedRelative, .completed, .seedingTime, .lastActivity,
                 .tracker, .location, .error, .seeds, .peers, .priority, .labels: return true
            default: return false
            }
        }

        var identifier: NSUserInterfaceItemIdentifier { .init(rawValue) }
    }

    // MARK: - Init

    /// `refresh` is the controller launch already started connecting with, if any.
    init(config: AppConfig, refresh: RefreshController? = nil) {
        self.refresh = refresh ?? RefreshController(config: config)
        self.removeTorrentFileMethod = config.removeTorrentFileMethod
        self.showAddOptions = config.showAddOptions
        self.filesFoldersFirst = config.filesFoldersFirst
        self.showPieceMap = config.showPieceMap
        self.showStatusIcons = config.showStatusIcons
        self.showSeedRatioProgress = config.showSeedRatioProgress
        self.speedHistory = TorrentSpeedHistory(isEnabled: config.smoothTorrentSpeeds)
        self.showPeerCountry = config.showPeerCountry
        self.sidebar = SidebarController(showsFolderTree: config.showFolderTree)
        self.addLinksFromClipboard = config.addLinksFromClipboard

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 980, height: 620),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Transmission Remote"
        // The proxy icon puts the app icon beside the title. It only appears
        // with a `representedURL`; AppKit draws it from the bundle's own icon.
        window.representedURL = Bundle.main.bundleURL
        // Restore the saved frame if one exists; otherwise center on first launch.
        // The frame is also saved explicitly on terminate (see AppDelegate) —
        // relying on setFrameAutosaveName alone is unreliable under this app's
        // manual `main.swift` run loop, so changes weren't persisting.
        window.setFrameAutosaveName("MainWindow")
        if !window.setFrameUsingName("MainWindow") {
            window.center()
        }
        super.init(window: window)

        perfLog("  window created")
        buildToolbar()
        applyToolbarLayout(config.toolbarLayout)
        perfLog("  toolbar built")
        buildLayout()
        perfLog("  layout built")
        wireRefresh()
        propertiesPane.onApplied = { [weak self] in self?.refresh.refreshNow() }
        propertiesPane.onKeepEditing = { [weak self] hashes in self?.reselect(hashes: hashes) }
        observeWindow()
        updateServerPopup()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        window?.makeKeyAndOrderFront(sender)
        refresh.start()
    }

    /// Apply a freshly reloaded config without rebuilding the window.
    func applyConfig(_ config: AppConfig) {
        if refresh.updateConfig(config) { dropServerContents() }
        removeTorrentFileMethod = config.removeTorrentFileMethod
        showAddOptions = config.showAddOptions
        if filesFoldersFirst != config.filesFoldersFirst {
            filesFoldersFirst = config.filesFoldersFirst
            applyFetchedFiles(files)
        }
        if showPieceMap != config.showPieceMap {
            showPieceMap = config.showPieceMap
            loadPiecesIfNeeded()
            updatePieceMap()
        }
        if showStatusIcons != config.showStatusIcons {
            showStatusIcons = config.showStatusIcons
            reloadCells(of: .name)
        }
        if sidebar.showsFolderTree != config.showFolderTree {
            sidebar.setShowsFolderTree(config.showFolderTree)
            applyFilter()
        }
        if showSeedRatioProgress != config.showSeedRatioProgress {
            showSeedRatioProgress = config.showSeedRatioProgress
            applyFieldGroups()
            reloadCells(of: .progress)
        }
        if speedHistory.isEnabled != config.smoothTorrentSpeeds {
            // Start over from the current sample, and redraw and re-sort with it.
            speedHistory = TorrentSpeedHistory(isEnabled: config.smoothTorrentSpeeds)
            let selectedIds = selectedTorrentIds()
            sortTorrents()
            rebuildDisplayed()
            tableView.reloadData()
            restoreSelection(selectedIds)
        }
        if showPeerCountry != config.showPeerCountry {
            showPeerCountry = config.showPeerCountry
            applyPeerCountrySetting()
        }
        if config.addLinksFromClipboard && !addLinksFromClipboard {
            // Just enabled: only react to copies made from now on.
            lastPasteboardChangeCount = NSPasteboard.general.changeCount
        }
        addLinksFromClipboard = config.addLinksFromClipboard
        applyToolbarLayout(config.toolbarLayout)
        updateServerPopup()
    }

    /// Switch to a different server (from the Server menu). Clears the list to a
    /// "Connecting…" state; the existing connecting flow repaints once connected.
    func selectServer(_ name: String) {
        guard name != refresh.currentServerName else { return }
        refresh.selectServer(named: name)
        dropServerContents()
        updateServerPopup()
        updateSpeedLimitsItem()
    }

    /// Forget the old connection's torrents, so nothing can act on their ids against the new one.
    private func dropServerContents() {
        tableView.deselectAll(nil)
        showsSavedList = false
        applyTorrents([])
    }

    // MARK: - Layout

    private func buildLayout() {
        guard let window else { return }

        // Table inside a scroll view.
        configureColumns()
        tableView.usesAlternatingRowBackgroundColors = true
        tableView.allowsMultipleSelection = true
        tableView.rowHeight = 22
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.doubleAction = #selector(didDoubleClickRow)
        tableView.menu = rowContextMenu()
        tableView.onReturnKey = { [weak self] in
            guard let self, self.selectedTorrents.count == 1 else { return }
            self.renameSelected(nil)
        }
        tableView.onDeleteKey = { [weak self] in
            guard let self, !self.selectedTorrents.isEmpty else { return }
            self.removeSelected(nil)
        }
        tableView.quickLookOwner = self
        tableView.onSpaceKey = { [weak self] in
            guard let self else { return false }
            if self.currentPreviewURL() != nil {
                self.togglePreviewPanel()
                return true
            }
            // A torrent is targeted but didn't resolve to a local file — say so
            // instead of leaving Space looking like it did nothing.
            guard self.selectedTorrents.count == 1, let t = self.selectedTorrents.first else { return false }
            self.showToast(self.unavailableToastMessage(forRemotePath: self.remotePath(for: t)))
            return true
        }
        // Outside-app drag-out to Finder needs `.copy` granted via the
        // `NSDraggingSource` delegate method `TorrentTableView` overrides below
        // (`draggingSession(_:sourceOperationMaskFor:)`) — `setDraggingSourceOperationMask`
        // alone was tried first and confirmed live (via a synthetic OS-level drag) to still
        // leave Finder rejecting the drop with `NSDragOperation.none`.

        let scroll = NSScrollView()
        scroll.documentView = tableView
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true

        // Detail pane.
        infoGrid.onCopy = { [weak self] value in self?.showToast(String(localized: "Copied: \(value)")) }
        infoGrid.update(with: [])
        let detailScroll = NSScrollView()
        // Flipped so a short Info page sits at the TOP of a tall pane — a plain
        // (non-flipped) document view anchors to the clip view's bottom and left a
        // blank band above the grid.
        let detailContainer = FlippedView()
        detailContainer.addSubview(pieceMap)
        detailContainer.addSubview(infoGrid)
        pieceMap.translatesAutoresizingMaskIntoConstraints = false
        infoGrid.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            // The piece-map row sits above the grid; it collapses to zero height
            // (padding included) when no single torrent is selected.
            pieceMap.leadingAnchor.constraint(equalTo: detailContainer.leadingAnchor, constant: 10),
            pieceMap.trailingAnchor.constraint(equalTo: detailContainer.trailingAnchor, constant: -10),
            pieceMap.topAnchor.constraint(equalTo: detailContainer.topAnchor, constant: 8),
            infoGrid.leadingAnchor.constraint(equalTo: detailContainer.leadingAnchor, constant: 10),
            infoGrid.trailingAnchor.constraint(equalTo: detailContainer.trailingAnchor, constant: -10),
            infoGrid.topAnchor.constraint(equalTo: pieceMap.bottomAnchor),
            // Pin the bottom too so the scroll content fits the grid exactly (no
            // trailing blank space).
            infoGrid.bottomAnchor.constraint(equalTo: detailContainer.bottomAnchor, constant: -8),
        ])
        detailScroll.documentView = detailContainer
        detailScroll.hasVerticalScroller = true
        detailContainer.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            detailContainer.leadingAnchor.constraint(equalTo: detailScroll.contentView.leadingAnchor),
            detailContainer.trailingAnchor.constraint(equalTo: detailScroll.contentView.trailingAnchor),
            detailContainer.topAnchor.constraint(equalTo: detailScroll.contentView.topAnchor),
        ])

        // Detail tabs: Info (the text above) + Files (per-file tree) + Trackers
        // (per-tracker table) + Peers (per-peer table) + Properties (editable settings).
        // Delegate is wired AFTER setup so that addTabViewItem / selectTabViewItem
        // during init cannot overwrite the user's saved tab preference.
        let filesScroll = buildFilesOutline()
        let trackersScroll = buildTrackersTable()
        let peersScroll = buildPeersTable()
        let infoTab = NSTabViewItem(identifier: "info")
        infoTab.label = String(localized: "Info")
        infoTab.view = detailScroll
        let filesTab = NSTabViewItem(identifier: "files")
        filesTab.label = String(localized: "Files")
        filesTab.view = filesScroll
        let trackersTab = NSTabViewItem(identifier: "trackers")
        trackersTab.label = String(localized: "Trackers")
        trackersTab.view = trackersScroll
        let peersTab = NSTabViewItem(identifier: "peers")
        peersTab.label = String(localized: "Peers")
        peersTab.view = peersScroll
        detailTabView.addTabViewItem(infoTab)
        detailTabView.addTabViewItem(filesTab)
        detailTabView.addTabViewItem(trackersTab)
        let propertiesTab = NSTabViewItem(identifier: "properties")
        propertiesTab.label = String(localized: "Properties")
        propertiesTab.view = propertiesPane.view
        detailTabView.addTabViewItem(peersTab)
        detailTabView.addTabViewItem(propertiesTab)
        if let saved = UserDefaults.standard.string(forKey: "DetailTabIdentifier"),
           let item = detailTabView.tabViewItems.first(where: { ($0.identifier as? String) == saved }) {
            detailTabView.selectTabViewItem(item)
        }
        detailTabView.delegate = self

        let listPane = buildListPane(around: scroll)

        // Vertical split between table and detail.
        let split = NSSplitView()
        split.isVertical = false
        split.dividerStyle = .thin
        split.addArrangedSubview(listPane)
        split.addArrangedSubview(detailTabView)
        split.translatesAutoresizingMaskIntoConstraints = false
        split.autosaveName = "DetailSplit"

        // Sidebar filter groups, then the table/detail split, side by side.
        sidebar.onFilterChange = { [weak self] _ in self?.applyFilter() }
        sidebar.onLabelsExpansionChange = { [weak self] in self?.applyFieldGroups() }
        refresh.onSessionChanged = { [weak self] in
            guard let self else { return }
            self.updateSpeedLimitsItem()
            self.updateStatusBar(state: self.refresh.state)
            self.onSessionObserved?(self.refresh.session)
        }
        refresh.onFreeSpaceChanged = { [weak self] in
            guard let self else { return }
            self.updateStatusBar(state: self.refresh.state)
        }
        let mainSplit = NSSplitView()
        mainSplit.isVertical = true
        mainSplit.dividerStyle = .thin
        mainSplit.addArrangedSubview(sidebar.scrollView)
        mainSplit.addArrangedSubview(split)
        mainSplit.setHoldingPriority(.defaultLow, forSubviewAt: 0)
        mainSplit.translatesAutoresizingMaskIntoConstraints = false
        mainSplit.autosaveName = "MainSplit"
        sidebar.scrollView.widthAnchor.constraint(greaterThanOrEqualToConstant: 150).isActive = true

        // Status bar. Low compression resistance, so the labels truncate instead of
        // fighting a drag of the sidebar divider or the window edge.
        for label in [connectionLabel, statusLabel] {
            label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            label.textColor = .secondaryLabelColor
            label.lineBreakMode = .byTruncatingTail
            label.translatesAutoresizingMaskIntoConstraints = false
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        connectionLabel.stringValue = String(localized: "Connecting…")

        // Fetch indicator (spinner) + idle dot, occupying the same far-left slot.
        fetchSpinner.style = .spinning
        fetchSpinner.controlSize = .small
        fetchSpinner.isDisplayedWhenStopped = false
        fetchSpinner.translatesAutoresizingMaskIntoConstraints = false
        idleDot.image = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: String(localized: "Idle"))
        idleDot.contentTintColor = .systemGray
        idleDot.symbolConfiguration = .init(pointSize: 8, weight: .regular)
        idleDot.translatesAutoresizingMaskIntoConstraints = false
        idleDot.addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(dotClicked(_:))))

        let statusBar = NSView()
        statusBar.addSubview(fetchSpinner)
        statusBar.addSubview(idleDot)
        statusBar.addSubview(connectionLabel)
        statusBar.addSubview(statusLabel)
        statusBar.addSubview(rateSparkline)
        let columnSeparator = NSBox()
        columnSeparator.boxType = .separator
        columnSeparator.translatesAutoresizingMaskIntoConstraints = false
        statusBar.addSubview(columnSeparator)
        rateSparkline.translatesAutoresizingMaskIntoConstraints = false
        rateSparkline.menuProvider = { [weak self] in self?.makeSpeedLimitsMenu() ?? NSMenu() }
        NSLayoutConstraint.activate([
            fetchSpinner.leadingAnchor.constraint(equalTo: statusBar.leadingAnchor, constant: 10),
            fetchSpinner.centerYAnchor.constraint(equalTo: statusBar.centerYAnchor),
            fetchSpinner.widthAnchor.constraint(equalToConstant: 12),
            fetchSpinner.heightAnchor.constraint(equalToConstant: 12),
            idleDot.centerXAnchor.constraint(equalTo: fetchSpinner.centerXAnchor),
            idleDot.centerYAnchor.constraint(equalTo: statusBar.centerYAnchor),
            idleDot.widthAnchor.constraint(equalToConstant: 12),
            connectionLabel.leadingAnchor.constraint(equalTo: fetchSpinner.trailingAnchor, constant: 6),
            connectionLabel.trailingAnchor.constraint(lessThanOrEqualTo: columnSeparator.leadingAnchor, constant: -6),
            connectionLabel.centerYAnchor.constraint(equalTo: statusBar.centerYAnchor),
            columnSeparator.widthAnchor.constraint(equalToConstant: 1),
            columnSeparator.topAnchor.constraint(equalTo: statusBar.topAnchor),
            columnSeparator.bottomAnchor.constraint(equalTo: statusBar.bottomAnchor),
            statusLabel.leadingAnchor.constraint(equalTo: columnSeparator.trailingAnchor, constant: 10),
            rateSparkline.trailingAnchor.constraint(equalTo: statusBar.trailingAnchor, constant: -10),
            rateSparkline.centerYAnchor.constraint(equalTo: statusBar.centerYAnchor),
            rateSparkline.widthAnchor.constraint(equalToConstant: 110),
            rateSparkline.heightAnchor.constraint(equalToConstant: 16),
            statusLabel.trailingAnchor.constraint(lessThanOrEqualTo: rateSparkline.leadingAnchor, constant: -10),
            statusLabel.centerYAnchor.constraint(equalTo: statusBar.centerYAnchor),
        ])
        statusBar.translatesAutoresizingMaskIntoConstraints = false
        statusBar.heightAnchor.constraint(equalToConstant: 24).isActive = true

        // Explicit constraints: split fills the window above a fixed-height status
        // bar. (An NSStackView here collapsed the split — and the table inside it —
        // to zero height because the split view has no intrinsic content size.)
        let content = DropView()
        content.onDropFiles = { [weak self] urls in self?.addFiles(urls) }
        content.onDropText = { [weak self] text in self?.addDroppedText(text) }
        content.addSubview(mainSplit)
        content.addSubview(statusBar)
        let barSeparator = NSBox()
        barSeparator.boxType = .separator
        barSeparator.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(barSeparator)
        NSLayoutConstraint.activate([
            mainSplit.topAnchor.constraint(equalTo: content.topAnchor),
            mainSplit.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            mainSplit.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            mainSplit.bottomAnchor.constraint(equalTo: barSeparator.topAnchor),
            barSeparator.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            barSeparator.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            barSeparator.bottomAnchor.constraint(equalTo: statusBar.topAnchor),
            // The connection's column follows the sidebar divider.
            columnSeparator.leadingAnchor.constraint(equalTo: sidebar.scrollView.trailingAnchor),

            statusBar.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            statusBar.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            statusBar.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])
        window.contentView = content

        // Give the detail pane and sidebar sensible starting sizes once laid out —
        // but only when there's no autosaved divider position to restore.
        DispatchQueue.main.async {
            let defaults = UserDefaults.standard
            if defaults.object(forKey: "NSSplitView Subview Frames DetailSplit") == nil {
                let h = split.bounds.height
                if h > 200 { split.setPosition(h - 170, ofDividerAt: 0) }
            }
            if defaults.object(forKey: "NSSplitView Subview Frames MainSplit") == nil {
                mainSplit.setPosition(190, ofDividerAt: 0)
            }
        }
        applyFieldGroups()
    }

    private func configureColumns() {
        for column in Column.allCases {
            let col = NSTableColumn(identifier: column.identifier)
            col.title = column.title
            col.fitWidth(atLeast: column.width)
            col.minWidth = 36
            col.isHidden = column.hiddenByDefault
            col.sortDescriptorPrototype = NSSortDescriptor(key: column.rawValue, ascending: true)
            tableView.addTableColumn(col)
        }
        tableView.allowsColumnReordering = true
        tableView.allowsColumnResizing = true
        // Finder-like: dragging a column wider grows the total content width and
        // scrolls horizontally rather than shrinking the other columns. Columns
        // keep their exact widths; leftover window width shows as empty space.
        tableView.columnAutoresizingStyle = .noColumnAutoresizing
        // Persist column order / width / visibility across launches.
        tableView.autosaveName = "TorrentTable"
        tableView.autosaveTableColumns = true
        tableView.headerView?.menu = columnHeaderMenu()

        // Restore the saved sort order, if any.
        if let saved = UserDefaults.standard.stringArray(forKey: "TorrentSortOrder") {
            let descriptors = TorrentSortState.decode(saved)
            if !descriptors.isEmpty { tableView.sortDescriptors = descriptors }
        } else if let key = UserDefaults.standard.string(forKey: "TorrentSortKey") {
            // Pre-multi-column builds saved a single key + direction.
            let ascending = UserDefaults.standard.bool(forKey: "TorrentSortAscending")
            tableView.sortDescriptors = [NSSortDescriptor(key: key, ascending: ascending)]
        }
    }

    /// Right-click header menu to show/hide columns and auto-size widths.
    private func columnHeaderMenu() -> NSMenu {
        let menu = NSMenu()
        menu.delegate = self
        for group in Column.menuGroups {
            for column in group {
                let item = menu.addItem(withTitle: column.title, action: #selector(toggleColumn(_:)), keyEquivalent: "")
                item.representedObject = column.rawValue
                item.target = self
            }
            menu.addItem(.separator())
        }
        let fit = menu.addItem(withTitle: String(localized: "Auto-Size Columns"), action: #selector(autoSizeColumns(_:)), keyEquivalent: "")
        fit.target = self
        return menu
    }

    @objc func toggleColumn(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String,
              let col = tableView.tableColumns.first(where: { $0.identifier.rawValue == key }) else { return }
        col.isHidden.toggle()
        applyFieldGroups()
    }

    /// Refresh the header menu checkmarks to reflect current column visibility.
    func menuNeedsUpdate(_ menu: NSMenu) {
        updatePriorityMarks(in: menu)
        if menu === tableView.menu { pinRows(in: menu) }
        if menu === filesOutline.menu { pinFiles(in: menu) }
        for item in menu.items {
            if item.action == #selector(toggleColumn(_:)), item.representedObject as? String == Column.labels.rawValue {
                item.isHidden = !labelsAvailable
            }
            guard let key = item.representedObject as? String,
                  let col = tableView.tableColumns.first(where: { $0.identifier.rawValue == key }) else { continue }
            item.state = col.isHidden ? .off : .on
        }
    }

    /// Redraw one column; the rows and selection stay put.
    private func reloadCells(of column: Column) {
        let index = tableView.column(withIdentifier: NSUserInterfaceItemIdentifier(column.rawValue))
        tableView.reloadData(forRowIndexes: IndexSet(integersIn: 0..<tableView.numberOfRows),
                             columnIndexes: IndexSet(integer: index))
    }

    /// Size each visible column to fit its header and the widest displayed value.
    @objc func autoSizeColumns(_ sender: Any?) {
        let font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
        let attrs: [NSAttributedString.Key: Any] = [.font: font]
        for col in tableView.tableColumns where !col.isHidden {
            guard let column = Column(rawValue: col.identifier.rawValue) else { continue }
            if column == .progress { continue }   // fixed-style bar cell
            var maxWidth = (col.title as NSString).size(withAttributes: attrs).width + 16
            for t in displayed {
                let text = cellText(for: column, torrent: t)
                var w = (text as NSString).size(withAttributes: attrs).width + 16
                if column == .name && showStatusIcons { w += TorrentNameCellView.iconWidth }
                if w > maxWidth { maxWidth = w }
            }
            col.width = min(max(maxWidth, col.minWidth), 600)
        }
    }

    // MARK: - Refresh wiring

    private func wireRefresh() {
        refresh.onTorrents = { [weak self] torrents in
            self?.showsSavedList = false
            self?.applyTorrents(torrents)
        }
        refresh.onSavedTorrents = { [weak self] torrents in
            self?.showsSavedList = true
            self?.applyTorrents(torrents)
        }
        refresh.onState = { [weak self] state in
            if case .connected = state {} else { self?.speedHistory.reset() }
            self?.resetPropertiesForInactiveServer()
            self?.updateStatusBar(state: state)
            self?.drainPendingAdds()
        }
        refresh.onAccessSignInRequired = { [weak self] reason in
            self?.accessSignInRequiredChanged(reason)
        }
        refresh.onFetchingChanged = { [weak self] fetching in
            guard let self else { return }
            if fetching {
                self.idleDot.isHidden = true
                self.fetchSpinner.startAnimation(nil)
            } else {
                self.fetchSpinner.stopAnimation(nil)
                self.idleDot.isHidden = false
            }
        }
    }

    /// Dot color reflecting the connection state (a free connection cue when idle).
    private func connectionDotColor(for state: RefreshController.State) -> NSColor {
        switch state {
        case .connected: return .systemGreen
        case .failed: return .systemRed
        case .idle, .connecting: return .systemGray
        }
    }

    @objc private func dotClicked(_ sender: Any?) {
        refresh.refreshNow()
    }

    private func applyTorrents(_ incoming: [Torrent]) {
        // Preserve the user's selection across reloads by id.
        let selectedIds = selectedTorrentIds()
        // sidebar/table reloads can steal focus; save it so the files outline
        // trackers/peers table stays focused across polls when the user is working
        // there.
        let detailResponder = window?.firstResponder
        let previousIds = displayed.map(\.id)
        torrents = incoming
        speedHistory.observe(incoming)
        sortTorrents()
        // These can drop vanished selections from the filter without reporting it.
        sidebar.setShowsLabels(labelsAvailable)
        sidebar.update(with: torrents)
        refresh.fieldGroups = requiredFieldGroups()
        rebuildDisplayed()
        if displayed.map(\.id) == previousIds {
            // Same rows in the same order: refresh cell content in place.
            // A full reloadData() recreates every row view, which — if it
            // lands between the two mouse-downs of a double-click (every
            // poll, ~4s) — can silently swallow the double-click gesture.
            if !displayed.isEmpty {
                let rows = IndexSet(0..<displayed.count)
                let columns = IndexSet(0..<tableView.numberOfColumns)
                tableView.reloadData(forRowIndexes: rows, columnIndexes: columns)
            }
        } else {
            tableView.reloadData()
            restoreSelection(selectedIds)
        }
        updateDetail()
        updateFreeSpaceTarget()
        loadDetailTabsIfNeeded()
        updateStatusBar(state: refresh.state)
        window?.toolbar?.validateVisibleItems()
        if detailResponder === filesOutline || detailResponder === trackersTable || detailResponder === peersTable {
            window?.makeFirstResponder(detailResponder)
        }
        revealPending(waitForMissing: false)
    }

    /// Recompute the rendered list from `torrents` + `filterText` + `searchMode`.
    ///
    /// Empty filter: show everything in the current column-sort order. `.exact`:
    /// case-insensitive substring filter, keeping the column-sort order. `.fuzzy`:
    /// subsequence matching (see `FuzzyMatch`), ranked by match quality so the
    /// closest matches float to the top (e.g. `ppgrl` finds "papergirls").
    private func rebuildDisplayed() {
        // Sidebar filter first, then the search box.
        let base = activeFilter == .all ? torrents : torrents.filter { activeFilter.matches($0) }
        // Only when the search is what emptied the list: otherwise clearing it shows nothing.
        defer { searchEmptyState.isHidden = base.isEmpty || !displayed.isEmpty }
        guard !filterText.isEmpty else {
            displayed = base
            return
        }
        switch searchMode {
        case .exact:
            displayed = base.filter { $0.name.localizedCaseInsensitiveContains(filterText) }
        case .fuzzy:
            displayed = base
                .compactMap { t -> (Torrent, Int)? in
                    FuzzyMatch.score(query: filterText, candidate: t.name).map { (t, $0) }
                }
                .sorted { a, b in
                    a.1 != b.1
                        ? a.1 > b.1
                        : a.0.name.localizedCaseInsensitiveCompare(b.0.name) == .orderedAscending
                }
                .map(\.0)
        }
    }

    /// The torrent list with the empty-search message over it.
    private func buildListPane(around scroll: NSScrollView) -> NSView {
        let title = NSTextField(labelWithString: String(localized: "No matching torrents"))
        title.textColor = .secondaryLabelColor
        let clear = NSButton(title: String(localized: "Clear Search"), target: self, action: #selector(clearSearchFromList))
        searchEmptyState.setViews([title, clear], in: .center)
        searchEmptyState.orientation = .vertical
        searchEmptyState.isHidden = true
        let pane = NSView()
        pane.clipsToBounds = true
        for view in [scroll, searchEmptyState] {
            view.translatesAutoresizingMaskIntoConstraints = false
            pane.addSubview(view)
        }
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: pane.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: pane.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: pane.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: pane.bottomAnchor),
            searchEmptyState.centerXAnchor.constraint(equalTo: pane.centerXAnchor),
            searchEmptyState.centerYAnchor.constraint(equalTo: pane.centerYAnchor),
        ])
        return pane
    }

    @objc private func clearSearchFromList() {
        setSearchText("")
        window?.makeFirstResponder(tableView)
    }

    private func restoreSelection(_ ids: Set<Int>) {
        guard !ids.isEmpty else { return }
        let rows = IndexSet(displayed.enumerated()
            .filter { ids.contains($0.element.id) }
            .map { $0.offset })
        tableView.selectRowIndexes(rows, byExtendingSelection: false)
    }

    /// Re-render the list after the sidebar filter changes.
    private func applyFilter() {
        updateFreeSpaceTarget()
        applyFieldGroups()
        let ids = selectedTorrentIds()
        rebuildDisplayed()
        tableView.reloadData()
        restoreSelection(ids)
        updateDetail()
        loadDetailTabsIfNeeded()
        updateStatusBar(state: refresh.state)
    }

    /// Point the free-space figure at the folder in view (issue #20).
    private func updateFreeSpaceTarget() {
        let selection = selectedTorrentIds().compactMap { id in torrents.first { $0.id == id } }
        let path = FreeSpaceTarget.path(selection: selection, sidebarFolder: activeFilter.singleFolder, defaultDir: nil)
        refresh.freeSpacePath = path
    }

    /// Live filtering as the user types in the toolbar search field.
    @objc func searchChanged(_ sender: NSSearchField) {
        let selectedIds = selectedTorrentIds()
        filterText = sender.stringValue
        rebuildDisplayed()
        tableView.reloadData()
        restoreSelection(selectedIds)
        updateDetail()
        updateStatusBar(state: refresh.state)
        window?.toolbar?.validateVisibleItems()
    }

    func updateStatusBar(state: RefreshController.State) {
        idleDot.contentTintColor = connectionDotColor(for: state)
        // Under the sidebar there is only room for the version; a failure message
        // goes to the wider section instead, leaving the red dot here.
        var failure: String?
        let connection: String
        var tooltip: String?
        switch state {
        case .idle, .connecting:
            connection = String(localized: "Connecting…")
        case .connected(let version):
            // Without the daemon's build hash, which the tooltip keeps.
            connection = "Transmission \(version.prefix { $0 != " " })"
            tooltip = String(localized: "Connected — Transmission \(version)")
        case .failed(let message):
            connection = ""
            failure = "⚠︎ \(message)"
            tooltip = message
        }
        connectionLabel.stringValue = connection
        connectionLabel.toolTip = tooltip
        idleDot.toolTip = tooltip
        statusLabel.toolTip = failure

        let totalDown = torrents.reduce(Int64(0)) { $0 + $1.rateDownload }
        let totalUp = torrents.reduce(Int64(0)) { $0 + $1.rateUpload }
        let down = Formatters.speed(totalDown)
        let up = Formatters.speed(totalUp)
        // A limit in force is shown even when idle ("↓ 0 KB/s (500 KB/s)") so the
        // cap is always visible, as in the legacy status bar.
        let downLimit = SpeedMenuModel.statusSuffix(session: refresh.session, direction: .down)
        let upLimit = SpeedMenuModel.statusSuffix(session: refresh.session, direction: .up)
        let zeroSpeed = String(localized: "0 KB/s")
        let rates = [
            down.isEmpty && downLimit.isEmpty ? nil : "↓ \(down.isEmpty ? zeroSpeed : down)\(downLimit)",
            up.isEmpty && upLimit.isEmpty ? nil : "↑ \(up.isEmpty ? zeroSpeed : up)\(upLimit)",
        ].compactMap { $0 }.joined(separator: "   ")
        rateSparkline.update(refresh.rateHistory)

        let count = displayed.count == torrents.count
            ? String(localized: "\(torrents.count) torrents")
            : String(localized: "\(displayed.count) of \(torrents.count) torrents")

        // Aggregate counts per status group (only non-zero groups shown).
        var downloading = 0, seeding = 0, stopped = 0, checking = 0, errored = 0
        for t in torrents {
            if t.hasError { errored += 1 }
            switch t.status {
            case .downloading: downloading += 1
            case .seeding: seeding += 1
            case .stopped: stopped += 1
            case .checking, .checkWait: checking += 1
            default: break
            }
        }
        let breakdown = [
            downloading > 0 ? String(localized: "DL \(downloading)") : nil,
            seeding > 0 ? String(localized: "Seed \(seeding)") : nil,
            checking > 0 ? String(localized: "Check \(checking)") : nil,
            stopped > 0 ? String(localized: "Stopped \(stopped)") : nil,
            errored > 0 ? String(localized: "Err \(errored)") : nil,
        ].compactMap { $0 }.joined(separator: " · ")

        var parts = [failure, count].compactMap { $0 }
        if !breakdown.isEmpty { parts.append(breakdown) }
        if !rates.isEmpty { parts.append(rates) }
        if let free = refresh.freeSpace, free >= 0 {
            var text = String(localized: "Free: \(Formatters.size(free))")
            if let dir = refresh.freeSpacePath, dir != refresh.defaultDownloadDir {
                text += " (\((dir as NSString).lastPathComponent))"
            }
            parts.append(text)
        }
        statusLabel.stringValue = parts.joined(separator: "      ")
    }

    // MARK: - Sorting

    private func sortTorrents() {
        // Mac table semantics: `sortDescriptors` is primary-first (the last-clicked
        // header leads, earlier clicks follow as tie-breakers). Unknown keys are skipped.
        let levels: [(ascending: Bool, before: (Torrent, Torrent) -> Bool)] =
            tableView.sortDescriptors.compactMap { descriptor in
                guard let key = descriptor.key, let column = Column(rawValue: key) else { return nil }
                return (descriptor.ascending, Self.comparator(for: column, speeds: speedHistory))
            }
        guard !levels.isEmpty else {
            torrents.sort { $0.addedDate < $1.addedDate }
            return
        }
        torrents = Torrent.ordered(torrents, levels: levels)
    }

    private static func comparator(for column: Column, speeds: TorrentSpeedHistory) -> (Torrent, Torrent) -> Bool {
        switch column {
        case .queue: return { $0.queuePosition < $1.queuePosition }
        case .name: return { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        case .size: return { $0.totalSize < $1.totalSize }
        case .remaining: return { $0.leftUntilDone < $1.leftUntilDone }
        case .status: return { $0.statusSortRank < $1.statusSortRank }
        case .progress: return { $0.displayProgress < $1.displayProgress }
        case .down where speeds.isEnabled: return { speeds.rates(for: $0).down < speeds.rates(for: $1).down }
        case .up where speeds.isEnabled: return { speeds.rates(for: $0).up < speeds.rates(for: $1).up }
        case .down: return { $0.rateDownload < $1.rateDownload }
        case .up: return { $0.rateUpload < $1.rateUpload }
        case .eta: return { $0.eta < $1.eta }
        case .ratio: return { $0.uploadRatio < $1.uploadRatio }
        case .uploaded: return { $0.uploadedEver < $1.uploadedEver }
        case .ratioLimit: return { $0.effectiveRatioLimit < $1.effectiveRatioLimit }
        case .added, .addedRelative: return { $0.addedDate < $1.addedDate }
        case .completed: return { $0.doneDate < $1.doneDate }
        case .seedingTime: return { $0.secondsSeeding < $1.secondsSeeding }
        case .lastActivity: return { $0.activityDate < $1.activityDate }
        case .tracker: return { ($0.trackerHost ?? "").localizedCaseInsensitiveCompare($1.trackerHost ?? "") == .orderedAscending }
        // Most rows share a folder, and equality is far cheaper than a localized compare.
        case .location: return { $0.downloadDir != $1.downloadDir
            && $0.downloadDir.localizedStandardCompare($1.downloadDir) == .orderedAscending }
        case .error: return { $0.sortsBeforeByError($1) }
        case .seeds: return { $0.seedsConnected < $1.seedsConnected }
        case .peers: return { $0.peersConnectedForUpload < $1.peersConnectedForUpload }
        case .priority: return { $0.bandwidthPriorityRaw < $1.bandwidthPriorityRaw }
        case .labels: return { $0.labels.joined(separator: ", ").localizedStandardCompare($1.labels.joined(separator: ", ")) == .orderedAscending }
        }
    }

    // MARK: - Requested fields

    /// The `torrent-get` field groups the visible UI reads: a column's group while
    /// that column is shown (or is the sort key, which may be hidden), and the Info
    /// group while the Info tab is selected. The default order uses `addedDate`, so
    /// that group is kept when no sort key is set.
    private func requiredFieldGroups() -> Torrent.FieldGroups {
        var groups: Torrent.FieldGroups = []
        let shown = tableView.tableColumns
            .filter { !$0.isHidden }
            .compactMap { Column(rawValue: $0.identifier.rawValue) }
        let sortColumns = tableView.sortDescriptors.compactMap { $0.key.flatMap(Column.init(rawValue:)) }
        if sortColumns.isEmpty { groups.insert(.added) }
        for column in shown + sortColumns {
            switch column {
            case .seeds, .peers: groups.insert(.seedsAndPeers)
            case .uploaded: groups.insert(.uploaded)
            case .ratioLimit: groups.insert(.ratioLimit)
            case .progress where showSeedRatioProgress: groups.insert(.ratioLimit)
            case .added, .addedRelative: groups.insert(.added)
            case .completed: groups.insert(.completed)
            case .seedingTime: groups.insert(.seedingTime)
            case .labels: groups.insert(.labels)
            case .lastActivity: groups.insert(.lastActivity)
            default: break
            }
        }
        // Labels cost a field on every row, so ask only when something on screen shows them:
        // the Labels column (above), an open sidebar section or label filter, or the Info tab.
        if sidebar.needsLabels { groups.insert(.labels) }
        if detailTabView.selectedTabViewItem?.identifier as? String == "info" { groups.formUnion([.info, .labels]) }
        return groups
    }

    /// Re-reads which field groups the UI needs and triggers a poll straight away
    /// when that set changes, so a newly shown column fills in without waiting.
    func applyFieldGroups() {
        let groups = requiredFieldGroups()
        guard groups != refresh.fieldGroups else { return }
        refresh.fieldGroups = groups
        refresh.refreshNow()
    }

    // MARK: - Selection helpers

    private func selectedTorrentIds() -> Set<Int> {
        Set(selectedTorrents.map(\.id))
    }

    var selectedTorrents: [Torrent] {
        tableView.selectedRowIndexes.compactMap(torrentAt(row:))
    }

    /// The torrent in a row, for anything that acts on it: nil for a saved row.
    func torrentAt(row: Int) -> Torrent? {
        !showsSavedList && displayed.indices.contains(row) ? displayed[row] : nil
    }

    // MARK: - Toast

    /// Show a brief, non-modal message near the bottom of the window that fades out
    /// on its own. Used for soft warnings (e.g. a mapped local path that isn't
    /// mounted) where a modal alert would be too heavy. When `actionTitle`/`action`
    /// are given, a button appears alongside the message (e.g. "Open Share" to hand
    /// an unmounted `smb://` reference off to Finder's mount flow).
    func showToast(_ message: String, actionTitle: String? = nil, action: (() -> Void)? = nil) {
        guard let content = window?.contentView else { return }

        // Replace any visible toast immediately (e.g. copying a second value) rather
        // than letting the old one linger through its fade.
        activeToast?.removeFromSuperview()

        let label = NSTextField(labelWithString: message)
        label.translatesAutoresizingMaskIntoConstraints = false
        label.textColor = .labelColor   // black on light, white on dark — adapts to appearance
        label.font = .systemFont(ofSize: 18)
        label.alignment = .center
        // Wrap long messages over multiple lines instead of truncating.
        label.lineBreakMode = .byWordWrapping
        label.maximumNumberOfLines = 0
        label.preferredMaxLayoutWidth = max(200, content.bounds.width * 0.85 - 28)

        let bg = ToastView()
        bg.translatesAutoresizingMaskIntoConstraints = false
        bg.material = .popover          // translucent: light in Light mode, dark in Dark mode
        bg.blendingMode = .withinWindow
        bg.state = .active
        bg.wantsLayer = true
        bg.layer?.cornerRadius = 8
        bg.layer?.masksToBounds = true

        let stack = NSStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.orientation = .horizontal
        stack.spacing = 10
        stack.alignment = .centerY
        stack.addArrangedSubview(label)
        if let actionTitle, let action {
            bg.action = action
            let button = NSButton(title: actionTitle, target: bg, action: #selector(ToastView.runAction))
            button.bezelStyle = .rounded
            stack.addArrangedSubview(button)
        }

        bg.addSubview(stack)
        content.addSubview(bg)
        activeToast = bg

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: bg.topAnchor, constant: 8),
            stack.bottomAnchor.constraint(equalTo: bg.bottomAnchor, constant: -8),
            stack.leadingAnchor.constraint(equalTo: bg.leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: bg.trailingAnchor, constant: -14),
            bg.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            bg.centerYAnchor.constraint(equalTo: content.centerYAnchor),
            bg.widthAnchor.constraint(lessThanOrEqualTo: content.widthAnchor, multiplier: 0.85),
        ])

        // Fade in, hold ~2.4s, then auto-dismiss. A click dismisses early; the
        // ToastView guards against running its fade-out twice. Skip the fade under
        // Reduce Motion — show it outright instead of animating.
        bg.alphaValue = 0
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.18
            bg.animator().alphaValue = 1
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.4) { [weak bg] in
            bg?.dismiss()
        }

        // The toast is sighted-only otherwise — announce it to VoiceOver.
        NSAccessibility.post(element: bg, notification: .announcementRequested, userInfo: [
            .announcement: message,
            .priority: NSAccessibilityPriorityLevel.medium.rawValue,
        ])
    }

    // MARK: - Detail pane

    private func updateDetail() {
        infoGrid.update(with: selectedTorrents)
        updatePieceMap()
    }

    /// Text shown for a torrent in a given column (shared by the cell view and the
    /// auto-size routine). Progress renders as a bar, so it returns "".
    private func cellText(for column: Column, torrent t: Torrent) -> String {
        switch column {
        case .queue: return "\(t.queuePosition + 1)"
        case .name: return t.name
        case .size: return Formatters.size(t.totalSize)
        case .remaining: return Formatters.size(t.leftUntilDone)
        case .status: return t.statusDisplayName
        case .progress: return ""
        case .down: return Formatters.speed(speedHistory.rates(for: t).down)
        case .up: return Formatters.speed(speedHistory.rates(for: t).up)
        case .eta: return t.etaDisplay
        case .ratio: return Formatters.ratio(t.uploadRatio)
        case .uploaded: return Formatters.size(t.uploadedEver)
        case .ratioLimit: return t.seedRatioDisplay
        case .added: return Formatters.date(t.addedDate)
        case .addedRelative: return Formatters.relativeDate(t.addedDate)
        case .completed: return Formatters.date(t.doneDate)
        case .seedingTime: return t.secondsSeeding > 0 ? Formatters.duration(t.secondsSeeding) : "—"
        case .lastActivity: return Formatters.date(t.activityDate)
        case .tracker: return t.trackerHost ?? "—"
        case .location: return t.downloadDir
        case .error: return t.errorString.components(separatedBy: .newlines).joined(separator: " ")
        case .seeds: return Formatters.peerCount(connected: t.seedsConnected, total: t.seedsTotal)
        case .peers: return Formatters.peerCount(connected: t.peersConnectedForUpload, total: t.leechersTotal)
        case .priority: return t.bandwidthPriority.displayName
        case .labels: return t.labels.joined(separator: ", ")
        }
    }

    /// Colour the progress bar by torrent state, matching the status icon colorway.
    func progressColor(for t: Torrent) -> NSColor {
        if t.hasError { return .systemRed }
        switch t.status {
        case .downloading: return .controlAccentColor
        case .checking: return .systemOrange
        case .seeding: return .systemGreen
        case .stopped, .downloadWait, .checkWait, .seedWait: return .systemGray
        }
    }

    @objc private func didDoubleClickRow() {
        guard tableView.clickedRow >= 0,
              let t = selectionForAction().first else { return }
        // Open the item locally if a path mapping resolves it; otherwise the same
        // "Not available locally" toast the context-menu Open shows.
        revealOrOpen(remotePath: remotePath(for: t), open: true, warnIfUnmapped: true)
    }

    // MARK: - Errors

    func showError(_ error: Error, title: String = String(localized: "Operation failed")) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        alert.addButton(withTitle: String(localized: "OK"))
        if let window { alert.beginSheetModal(for: window) }
    }

    // MARK: - Detail tabs

    /// Retarget every on-demand detail tab to the current selection and tab;
    /// each fetches only what it shows. Called on polls, selection, filter and
    /// tab changes.
    func loadDetailTabsIfNeeded() {
        loadFilesIfNeeded()
        loadTrackersIfNeeded()
        loadPeersIfNeeded()
        loadPropertiesIfNeeded()
        loadPiecesIfNeeded()
    }

    /// Whether anyone can see the detail pane.
    var isDetailOnScreen: Bool {
        !NSApp.isHidden && window?.isVisible == true && window?.isMiniaturized == false
    }

    /// The client a detail tab fetches with, or nil while nobody can see it
    /// (app hidden, window closed or minimized): the tabs still retarget, and
    /// the next poll or `appUnhid` catches them up.
    var detailFetchClient: TransmissionClient? { isDetailOnScreen ? refresh.activeClient : nil }

    // MARK: - Window observation (pause when hidden)

    private func observeWindow() {
        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(windowHidden), name: NSWindow.didMiniaturizeNotification, object: window)
        nc.addObserver(self, selector: #selector(windowShown), name: NSWindow.didDeminiaturizeNotification, object: window)
        nc.addObserver(self, selector: #selector(appBecameActive), name: NSApplication.didBecomeActiveNotification, object: nil)
        nc.addObserver(self, selector: #selector(appUnhid), name: NSApplication.didUnhideNotification, object: nil)
    }

    @objc private func windowHidden() { refresh.setPaused(true) }
    /// Back from ⌘H: the tabs skipped their fetches while hidden (polling went on).
    @objc private func appUnhid() { loadDetailTabsIfNeeded() }
    @objc private func windowShown() {
        speedHistory.reset()   // no samples while minimized
        refresh.setPaused(false)
        refresh.refreshNow()
    }
    @objc private func appBecameActive() { checkClipboardForLink() }
}

/// The Name column: an optional status icon (View ▸ Show Status Icons) followed by
/// the torrent's name. No stack view: the list is long and reloads on polls.
final class TorrentNameCellView: NSTableCellView {
    static let reuseIdentifier = NSUserInterfaceItemIdentifier("TorrentNameCell")
    private static let iconSize: CGFloat = 16
    private static let iconGap: CGFloat = 5
    static let iconWidth = iconSize + iconGap

    private var statusIcon: TorrentStatusIcon?
    private var labelLeading: NSLayoutConstraint?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        identifier = Self.reuseIdentifier

        let iconView = NSImageView()
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.imageScaling = .scaleProportionallyDown
        imageView = iconView
        addSubview(iconView)

        let label = NSTextField(labelWithString: "")
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = .systemFont(ofSize: NSFont.systemFontSize)
        label.lineBreakMode = .byTruncatingTail
        textField = label
        addSubview(label)

        let leading = label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4)
        labelLeading = leading
        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            iconView.widthAnchor.constraint(equalToConstant: Self.iconSize),
            iconView.heightAnchor.constraint(equalToConstant: Self.iconSize),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            leading,
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { applyTint() }
    }

    /// A nil `icon` shows the name alone.
    func configure(name: String, icon: TorrentStatusIcon?, description: String) {
        textField?.stringValue = name
        statusIcon = icon
        imageView?.isHidden = icon == nil
        imageView?.image = icon.flatMap {
            NSImage(systemSymbolName: $0.symbolName, accessibilityDescription: description)
        }
        imageView?.toolTip = icon == nil ? nil : description
        labelLeading?.constant = icon == nil ? 4 : 2 + Self.iconWidth
        applyTint()
    }

    private func applyTint() {
        imageView?.contentTintColor = backgroundStyle == .emphasized
            ? .alternateSelectedControlTextColor : statusIcon?.color
    }
}

// MARK: - Header menu

extension MainWindowController: NSMenuDelegate {}

// MARK: - Table data source / delegate

extension MainWindowController: NSTableViewDataSource, NSTableViewDelegate {
    /// The torrent list and the Peers table both ask this — the Files tab is
    /// an NSOutlineView, served by the NSOutlineViewDataSource methods in
    /// +Files.swift.
    func numberOfRows(in tableView: NSTableView) -> Int {
        if tableView === trackersTable { return displayedTrackers.count }
        if tableView === peersTable { return displayedPeers.count }
        return displayed.count
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        tableView !== self.tableView || !showsSavedList
    }

    func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        if tableView === trackersTable {
            trackersSortDescriptorsDidChange(from: oldDescriptors)
            return
        }
        if tableView === peersTable {
            peersSortDescriptorsDidChange(from: oldDescriptors)
            return
        }
        UserDefaults.standard.set(TorrentSortState.encode(tableView.sortDescriptors), forKey: "TorrentSortOrder")
        applyFieldGroups()
        let ids = selectedTorrentIds()
        sortTorrents()
        rebuildDisplayed()
        tableView.reloadData()
        restoreSelection(ids)
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        // A Files/Peers row selection is not a torrent selection.
        guard (notification.object as AnyObject) !== filesOutline,
              (notification.object as AnyObject) !== trackersTable,
              (notification.object as AnyObject) !== peersTable else { return }
        updateDetail()
        updateFreeSpaceTarget()
        updateStatusBar(state: refresh.state)
        loadDetailTabsIfNeeded()
        window?.toolbar?.validateVisibleItems()
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        if tableView === trackersTable {
            guard displayedTrackers.indices.contains(row) else { return nil }
            return trackerCell(for: tableColumn, tracker: displayedTrackers[row])
        }
        if tableView === peersTable {
            guard displayedPeers.indices.contains(row) else { return nil }
            return peerCell(for: tableColumn, peer: displayedPeers[row])
        }
        guard let tableColumn else { return nil }
        guard let column = Column(rawValue: tableColumn.identifier.rawValue),
              displayed.indices.contains(row) else { return nil }
        let t = displayed[row]

        if column == .progress {
            let cell = (tableView.makeView(withIdentifier: ProgressCellView.reuseIdentifier, owner: self) as? ProgressCellView)
                ?? {
                    let c = ProgressCellView()
                    c.identifier = ProgressCellView.reuseIdentifier
                    return c
                }()
            cell.configure(fraction: t.displayProgress,
                           color: progressColor(for: t),
                           ratioProgress: showSeedRatioProgress
                               ? t.seedingRatioProgress(session: refresh.session) : nil)
            return cell
        }

        // Added: a self-adapting cell that re-picks compact vs full date in its own
        // `layout()` — so it flips live as the column is dragged wider/narrower.
        let epoch: Double? = switch column {
        case .added, .addedRelative: t.addedDate
        case .completed: t.doneDate
        case .lastActivity: t.activityDate
        default: nil
        }
        if let epoch {
            let cell = (tableView.makeView(withIdentifier: AddedDateCellView.reuseIdentifier, owner: self) as? AddedDateCellView)
                ?? {
                    let c = AddedDateCellView()
                    c.identifier = AddedDateCellView.reuseIdentifier
                    return c
                }()
            cell.configure(epoch: epoch, relative: column == .addedRelative,
                           midThreshold: addedWidthThresholds.mid,
                           fullThreshold: addedWidthThresholds.full)
            return cell
        }

        if column == .name {
            let cell = (tableView.makeView(withIdentifier: TorrentNameCellView.reuseIdentifier, owner: self) as? TorrentNameCellView)
                ?? TorrentNameCellView()
            cell.configure(name: t.name, icon: showStatusIcons ? t.statusIcon : nil,
                           description: t.statusIconDescription)
            return cell
        }

        let identifier = NSUserInterfaceItemIdentifier("TextCell")
        let cell = (tableView.makeView(withIdentifier: identifier, owner: self) as? NSTableCellView) ?? {
            let c = NSTableCellView()
            let tf = NSTextField(labelWithString: "")
            tf.translatesAutoresizingMaskIntoConstraints = false
            tf.lineBreakMode = .byTruncatingTail
            tf.font = .systemFont(ofSize: NSFont.systemFontSize)
            c.addSubview(tf)
            c.textField = tf
            c.identifier = identifier
            NSLayoutConstraint.activate([
                tf.leadingAnchor.constraint(equalTo: c.leadingAnchor, constant: 4),
                tf.trailingAnchor.constraint(equalTo: c.trailingAnchor, constant: -4),
                tf.centerYAnchor.constraint(equalTo: c.centerYAnchor),
            ])
            return c
        }()

        let rightAligned: Set<Column> = [.queue, .size, .remaining, .down, .up, .eta, .ratio, .uploaded, .ratioLimit, .seedingTime]
        cell.textField?.stringValue = cellText(for: column, torrent: t)
        // A path's two ends say the most; cells are shared between columns, so set it every time.
        cell.textField?.lineBreakMode = column == .location ? .byTruncatingMiddle : .byTruncatingTail
        // The Error and Location columns clip long values, so the full text (an error with its code, as the Info tab shows it) goes in the tooltip.
        cell.toolTip = switch column {
        case .error: t.errorDescription
        case .location: t.downloadDir
        default: nil
        }
        cell.textField?.alignment = rightAligned.contains(column) ? .right : .left
        return cell
    }

    // MARK: - Drag out to Finder

    /// A row drags out a real file only when its remote path resolves (via the
    /// active server's path mappings) to a local file that actually exists — the
    /// same enablement condition Reveal in Finder already checks. A row that
    /// doesn't resolve still returns a (harmless, fileless) placeholder rather
    /// than `nil`: returning `nil` for every candidate row would suppress the
    /// drag session entirely, and with it the one reliable hook
    /// (`draggingSession(_:willBeginAt:forRowIndexes:)` below) available to warn
    /// the user their drag won't produce anything — see that method's comment.
    ///
    /// A plain file `NSURL` — never a file-promise. Finder performs the copy
    /// itself against a real file URL, which is what gives the drop its native
    /// progress bar, cancel button, and "incomplete file" treatment while a large
    /// copy is still running. `NSFilePromiseProvider` looks like the fix for the
    /// permission-restricted case below, but was tried live and confirmed NOT to
    /// help: Finder's own attempt to vend *this app* a "com.apple.pastelocation"
    /// sandbox extension for the promise's destination folder fails with the
    /// exact same class of error as the plain-URL path's failure — this app has
    /// no sandbox entitlements to satisfy either direction of that hand-off, so
    /// there's no working drag technique for these files at all, and a promise
    /// would only cost the progress UI for the (large) majority of files that
    /// work fine while gaining nothing for the ones that don't.
    /// Torrent-list rows only — an item in the Files tab tree drags out via
    /// `outlineView(_:pasteboardWriterForItem:)` in +Files.swift, and a peer
    /// row has nothing local to drag at all.
    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        if tableView === peersTable || tableView === trackersTable { return nil }
        guard let torrent = torrentAt(row: row) else { return nil }
        return resolvedDragWriter(forRemotePath: remotePath(for: torrent))
    }

    /// The pasteboard writer for a row's remote path: the resolved local file's
    /// plain URL, or the unresolved placeholder when there's no local file at all
    /// or its own permissions would block the cross-process drag anyway (see
    /// `PathPermissions.blocksCrossProcessDrag` — this is a real macOS
    /// restriction, not something a different pasteboard technique gets around).
    func resolvedDragWriter(forRemotePath remotePath: String) -> NSPasteboardWriting {
        guard let local = resolvedExistingLocalURL(forRemotePath: remotePath),
              !PathPermissions.blocksCrossProcessDrag(atPath: local.path) else {
            return Self.unresolvedDragPlaceholder()
        }
        return local as NSURL
    }

    /// A pasteboard item with no file/URL representation at all, so Finder has
    /// nothing to write when the drop lands there — a row that can't resolve to a
    /// local file still needs *some* non-nil writer to keep the drag session
    /// alive (see the comment above), but must not let anything bogus land.
    private static func unresolvedDragPlaceholder() -> NSPasteboardItem {
        let item = NSPasteboardItem()
        item.setData(Data(), forType: NSPasteboard.PasteboardType("com.nickvance.transmission-remote.unresolved-drag"))
        return item
    }

    /// Whether the given torrent-list row resolves to something a Finder drag
    /// actually carries — used by `draggingSession(_:willBeginAt:forRowIndexes:)`
    /// below to decide whether to warn. The Files tab's matching item pass is in
    /// +Files.swift. A file that exists but isn't group/other-readable still
    /// fails here: see `Self.blocksCrossProcessDrag(atPath:)`.
    private func rowResolvesForDrag(_ tableView: NSTableView, row: Int) -> Bool {
        guard let url = resolvedURL(tableView, row: row) else { return false }
        return !PathPermissions.blocksCrossProcessDrag(atPath: url.path)
    }

    private func resolvedURL(_ tableView: NSTableView, row: Int) -> URL? {
        guard let torrent = torrentAt(row: row) else { return nil }
        return resolvedExistingLocalURL(forRemotePath: remotePath(for: torrent))
    }

    /// The message for whichever row didn't resolve for drag — either the same
    /// "not available locally" wording Reveal/Open/Quick Look use (no mapping, or
    /// mapped but genuinely missing), or, for a file that exists but is
    /// owner-only, a distinct explanation of why the drag itself still can't work
    /// (see `PathPermissions.blocksCrossProcessDrag`). Torrent-list rows only.
    private func unresolvedDragMessage(_ tableView: NSTableView, row: Int) -> String? {
        if let url = resolvedURL(tableView, row: row) {
            guard PathPermissions.blocksCrossProcessDrag(atPath: url.path) else { return nil }
            return String(localized: "Can't drag out — restrictive permissions on \(url.path): try Reveal in Finder instead")
        }
        guard let torrent = torrentAt(row: row) else { return nil }
        return unavailableToastMessage(forRemotePath: remotePath(for: torrent))
    }

    /// Called by AppKit right as a drag session visually begins — reliably, since
    /// `pasteboardWriterForRow` above never returns `nil` for a row that's
    /// actually being dragged, a session always starts. This is the hook that
    /// lets a drag attempt on an unresolvable row/selection warn instead of
    /// silently producing nothing when dropped: if *none* of the dragged rows
    /// resolve to a real local file, show the same toast Reveal/Open would.
    func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession,
                   willBeginAt screenPoint: NSPoint, forRowIndexes rowIndexes: IndexSet) {
        guard !rowIndexes.contains(where: { rowResolvesForDrag(tableView, row: $0) }),
              let row = rowIndexes.first, let message = unresolvedDragMessage(tableView, row: row) else { return }
        showToast(message)
    }
}

/// Cell for the Added column that adapts the date detail to the column width in
/// three steps: numeric date when narrow, numeric date+time at a middle width, and
/// the full date+time when wide. It decides in `layout()` — called on every frame
/// change, including continuously while the column is dragged — so the form flips
/// live without any resize notification. In `relative` mode (the Added (Relative)
/// column) it shows "5 minutes ago" at every width, with the exact date as the
/// tooltip and VoiceOver help.
final class AddedDateCellView: NSTableCellView {
    static let reuseIdentifier = NSUserInterfaceItemIdentifier("AddedDateCell")

    /// The three increasingly detailed date forms, in ascending width order.
    private enum Form { case date, dateTime, full }

    private let label = NSTextField(labelWithString: "")
    private var epoch: Double = 0
    private var relative = false
    private var midThreshold: CGFloat = 0
    private var fullThreshold: CGFloat = .greatestFiniteMagnitude
    /// Tracks the last form rendered so `layout()` only rewrites text on a change.
    private var currentForm: Form?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        label.translatesAutoresizingMaskIntoConstraints = false
        label.lineBreakMode = .byTruncatingTail
        label.font = .systemFont(ofSize: NSFont.systemFontSize)
        addSubview(label)
        textField = label
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(epoch: Double, relative: Bool, midThreshold: CGFloat, fullThreshold: CGFloat) {
        // The exact date only changes with the epoch, so it isn't reformatted every poll.
        if relative, epoch != self.epoch || !self.relative {
            let exact = Formatters.dateTime(epoch)
            toolTip = exact
            label.setAccessibilityHelp(exact)   // the cell view itself isn't in the AX tree
        } else if !relative, self.relative {
            toolTip = nil
            label.setAccessibilityHelp(nil)
        }
        self.relative = relative
        self.epoch = epoch
        self.midThreshold = midThreshold
        self.fullThreshold = fullThreshold
        currentForm = nil          // force a re-render for the (reused) cell
        if relative { label.stringValue = Formatters.relativeDate(epoch) }
        applyText()
    }

    override func layout() {
        super.layout()
        applyText()
    }

    private func applyText() {
        guard !relative else { return }   // set once in `configure`; width doesn't change it
        let w = bounds.width
        let form: Form = w >= fullThreshold ? .full : (w >= midThreshold ? .dateTime : .date)
        guard currentForm != form else { return }
        currentForm = form
        switch form {
        case .date: label.stringValue = Formatters.compactDate(epoch)
        case .dateTime: label.stringValue = Formatters.compactDateTime(epoch)
        case .full: label.stringValue = Formatters.date(epoch)
        }
    }
}

/// Torrent list table — intercepts Return to trigger rename on single selection,
/// Delete/Backspace to trigger Remove (matching Mail/Finder/Photos convention),
/// and Space to Quick Look the selected torrent's resolved local file, when one
/// resolves (`onSpaceKey` returns `false` otherwise, so Space falls through to the
/// default handling instead of being silently swallowed).
final class TorrentTableView: NSTableView {
    var onReturnKey: (() -> Void)?
    var onDeleteKey: (() -> Void)?
    var onSpaceKey: (() -> Bool)?
    weak var quickLookOwner: MainWindowController?

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 36: // Return
            onReturnKey?()
        case 51, 117: // Delete (Backspace), Forward Delete
            onDeleteKey?()
        case 49: // Space
            if onSpaceKey?() != true { super.keyDown(with: event) }
        default:
            super.keyDown(with: event)
        }
    }

    // This table view is already the first responder when Space is pressed, so
    // it's naturally on the responder chain QLPreviewPanel searches — no need to
    // splice anything into `window.nextResponder` (see the comment on
    // `MainWindowController.quickLookBeginControl`).
    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }

    // These override an un-isolated NSResponder category method, but AppKit only
    // ever calls them on the main thread (Quick Look UI); `assumeIsolated` bridges
    // to the main-actor-isolated owner without an async hop.
    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated { quickLookOwner?.quickLookBeginControl(panel) }
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated { quickLookOwner?.quickLookEndControl(panel) }
    }

    // `setDraggingSourceOperationMask(_:forLocal:)` alone does not reliably grant
    // an outside-app drag operation: Finder's drop still comes back rejected
    // (NSDragOperation.none) unless the NSDraggingSource delegate method itself
    // answers .copy. Confirmed live with a synthetic OS-level drag: without this
    // override, a real file never landed on the Desktop even though the drag
    // session started; with it, the drop consistently completes as a copy.
    override func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }
}

/// Toast background that dismisses itself (fade out + remove) on click or when the
/// auto-timer fires, whichever comes first. The fade-out runs at most once.
final class ToastView: NSVisualEffectView {
    private var dismissed = false
    /// The optional action wired to a button inside the toast (e.g. "Open Share").
    var action: (() -> Void)?

    override func mouseDown(with event: NSEvent) { dismiss() }

    @objc func runAction() {
        action?()
        dismiss()
    }

    func dismiss() {
        guard !dismissed, superview != nil else { return }
        dismissed = true
        let duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.35
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = duration
            self.animator().alphaValue = 0
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + duration) { [weak self] in
            self?.removeFromSuperview()
        }
    }
}

// MARK: - Quick Look

extension MainWindowController {
    /// Toggles the shared Quick Look panel. Only called when a resolvable local
    /// path already exists for the current selection (main table or Files tab) —
    /// `currentPreviewURL()` is queried lazily by the data source, driven by which
    /// table currently holds first-responder status.
    func togglePreviewPanel() {
        if QLPreviewPanel.sharedPreviewPanelExists(), QLPreviewPanel.shared().isVisible {
            QLPreviewPanel.shared().orderOut(nil)
        } else {
            QLPreviewPanel.shared().makeKeyAndOrderFront(nil)
        }
    }

    /// The local file/folder to preview for whichever view currently has focus:
    /// the Files tab's targeted node (a folder previews as a folder — Quick Look
    /// handles directories natively), else the single selected torrent's resolved
    /// remote path.
    func currentPreviewURL() -> URL? {
        if window?.firstResponder === filesOutline {
            guard let remote = targetedNodeRemotePath() else { return nil }
            return resolvedExistingLocalURL(forRemotePath: remote)
        }
        guard selectedTorrents.count == 1, let t = selectedTorrents.first else { return nil }
        return resolvedExistingLocalURL(forRemotePath: remotePath(for: t))
    }

    func resolvedExistingLocalURL(forRemotePath remotePath: String) -> URL? {
        if case .available(let local) = refresh.activeServerConfig.resolveLocalPath(forRemotePath: remotePath) {
            return URL(fileURLWithPath: local)
        }
        return nil
    }

    /// Same "not available" wording `revealOrOpen` shows for double-click, so Space
    /// (and now a failed drag-out attempt) always gives feedback on a real target
    /// instead of appearing to do nothing.
    func unavailableToastMessage(forRemotePath remotePath: String) -> String {
        switch refresh.activeServerConfig.resolveLocalPath(forRemotePath: remotePath) {
        case .available:
            return "" // callers only invoke this for a non-resolving path
        case .notFound(let local):
            return String(localized: "Not available locally: \(local)")
        case .notMounted(let shareURL):
            return String(localized: "Share not currently mounted: \(shareURL)")
        case .unmapped:
            return String(localized: "Not available locally: \(remotePath)")
        }
    }
}

extension MainWindowController: @preconcurrency QLPreviewPanelDataSource {
    /// Claims control of the shared panel on behalf of whichever table view is
    /// first responder — called from `TorrentTableView`/`FilesOutlineView`'s own
    /// `acceptsPreviewPanelControl`/`beginPreviewPanelControl`/`endPreviewPanelControl`
    /// overrides, NOT from here. Those methods must be implemented on an object
    /// that's *already* in the responder chain when Quick Look searches it (the
    /// table view itself, since it's the current first responder); splicing this
    /// window controller into `window.nextResponder` to reach them was tried
    /// first and caused AppKit's key-event routing to loop forever (a genuine
    /// hang, not a slow network mount) — see git history for the revert.
    func quickLookBeginControl(_ panel: QLPreviewPanel) {
        panel.dataSource = self
    }

    func quickLookEndControl(_ panel: QLPreviewPanel) {
        panel.dataSource = nil
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        currentPreviewURL() == nil ? 0 : 1
    }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
        currentPreviewURL() as NSURL?
    }
}

/// An `NSView` with a top-left origin, for scroll-view document views whose
/// content should hug the top rather than the bottom.
final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}
