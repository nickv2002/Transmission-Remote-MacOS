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
    private let statusLabel = NSTextField(labelWithString: "")
    /// Whole-server speed sparkline at the status bar's right edge.
    private let rateSparkline = RateSparklineView()

    /// Bottom-left fetch indicator: an animated spinner while a poll is in flight,
    /// a static dot (tinted by connection state) when idle.
    private let fetchSpinner = NSProgressIndicator()
    private let idleDot = NSImageView()

    /// The toast currently on screen, if any, so a new toast can replace it at once.
    private weak var activeToast: ToastView?

    /// Detail-pane tabs (Info / Files / Trackers / Peers / Properties), the per-file tree
    /// (NSOutlineView), and the trackers and peers tables (NSTableView).
    let detailTabView = NSTabView()
    private let detailTabPicker = NSSegmentedControl()
    private let detailSplit = NSSplitView()
    private let detailPane = NSBox()
    private static let minimumDetailHeight: CGFloat = 96
    private static let minimumTorrentListHeight: CGFloat = 64
    var isDetailPaneVisible: Bool {
        !detailTabView.isHiddenOrHasHiddenAncestor && !detailSplit.isSubviewCollapsed(detailPane)
    }
    let filesOutline = FilesOutlineView()
    let trackersTable = NSTableView()
    let addTrackerButton = NSButton()
    let editTrackerButton = NSButton()
    let removeTrackerButton = NSButton()
    let trackerActionStatus = NSTextField(labelWithString: "")
    let peersTable = NSTableView()

    /// Source-list sidebar of status / tracker / folder filter groups.
    let sidebar = SidebarController()
    /// The active sidebar filter applied before the search filter.
    private var activeFilter: SidebarFilter = .all
    private let searchEmptyState = NSStackView()
    private var labelSelectionHashes: Set<String> = []
    private(set) var labelSelectionRevision = UUID()
    private(set) var mainWindowRevision = UUID()
    var isEditingLabels = false
    var isChangingAllTorrents = false
    private var labelOperationStatus: String?

    /// Files currently shown in the Files tab, and which torrent they belong to.
    var files: [TorrentFile] = []
    var filesTorrentId: Int?
    var filesTorrentHash: String?
    weak var filesSourceClient: TransmissionClient?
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
    let peerHostnameResolver: PeerHostnameResolver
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
    var trackersSourceClient: TransmissionClient?
    /// The client that supplied the current unfiltered torrent list.
    var activeTorrentListClient: TransmissionClient? {
        guard let client = refresh.activeClient, trackersSourceClient === client,
              refresh.resolvedServer?.id == refresh.activeServerConfig.id else { return nil }
        return client
    }
    var trackerTarget: TrackerTarget?
    var trackerListURLs: Set<String>?
    var trackerListWasRead = false
    var trackerMutationTarget: TrackerTarget?
    var trackerActionMessage: String?
    private var restoringTorrentRows = false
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
    var onConnectionStateChanged: (() -> Void)?

    /// Full sorted model — every torrent from the server.
    var torrents: [Torrent] = []
    private var smoothTorrentSpeeds = false
    private var isTorrentListVisible = false
    private var torrentSpeedHistory = TorrentSpeedHistory()
    private var showRelativeTorrentDates = false
    private lazy var relativeTorrentDateFormatter = Formatters.relativeDateFormatter()

    /// Default disposition of a `.torrent` file after the daemon accepts it
    /// (from Settings); the Add dialog seeds its per-add dropdown from this.
    var removeTorrentFileMethod: TorrentFileRemoval = .none
    /// Settings: show the Add options sheet, or add straight away (see `AppConfig`).
    var showAddOptions = true
    var addDestinationPreferences = AddDestinationPreferences(defaults: TestIsolation.isActive ? nil : .standard)
    /// Files tab: folders above files while a column sort is active.
    var filesFoldersFirst = true
    /// Settings → General: show the Info tab's piece-map row (`+Pieces.swift`).
    var showPieceMap = true
    var showPeerCountry = false
    var showPeerHostnames = false
    /// Settings: pick up a torrent link copied to the clipboard on activation.
    var addLinksFromClipboard = false

    /// Adds waiting to be shown or performed for their original server.
    var pendingAdds: [(request: AddRequest, target: ServerConfig)] = []
    /// The Properties tab of the detail pane; follows the table selection.
    let propertiesPane = TorrentPropertiesPane()
    /// True while an add flow owns the file panel, options, RPC, or result sheet.
    var isPresentingQueuedAdd = false
    /// Duplicate link arrivals for the same server only open one sheet.
    var recentAddLinks: [(link: String, serverID: UUID, at: Date)] = []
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

    /// What the table actually renders: `torrents` after applying `filterText`.
    /// Keeping this derived list lets the search filter the view without touching
    /// the model, the refresh loop, or the sort.
    private var displayed: [Torrent] = []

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
        reloadTorrentRows(restoring: ids)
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
        reloadTorrentRows(restoring: selectedIds)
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
        case added, completed, seedingTime, lastActivity, tracker, error, seeds, peers, priority

        var title: String {
            switch self {
            case .queue: return "#"
            case .name: return String(localized: "Name")
            case .size: return String(localized: "Size")
            case .remaining: return String(localized: "Remaining")
            case .status: return String(localized: "Status")
            case .progress: return String(localized: "Progress")
            case .down: return String(localized: "↓ Speed")
            case .up: return String(localized: "↑ Speed")
            case .eta: return String(localized: "ETA")
            case .ratio: return String(localized: "Ratio")
            case .uploaded: return String(localized: "Uploaded")
            case .ratioLimit: return String(localized: "Ratio Limit")
            case .added: return String(localized: "Added")
            case .completed: return String(localized: "Completed")
            case .seedingTime: return String(localized: "Seeding Time")
            case .lastActivity: return String(localized: "Last Activity")
            case .tracker: return String(localized: "Tracker")
            case .error: return String(localized: "Error")
            case .seeds: return String(localized: "Seeds")
            case .peers: return String(localized: "Peers")
            case .priority: return String(localized: "Priority")
            }
        }

        var width: CGFloat {
            switch self {
            case .queue: return 40
            case .name: return 260
            case .size: return 80
            case .remaining: return 96
            case .status: return 110
            case .progress: return 90
            case .down, .up: return 80
            case .eta: return 70
            case .ratio: return 60
            case .uploaded: return 80
            case .ratioLimit: return 80
            case .added, .completed: return 130
            case .seedingTime: return 110
            case .lastActivity: return 160
            case .tracker: return 150
            case .error: return 200
            case .seeds, .peers: return 70
            case .priority: return 70
            }
        }

        /// Columns hidden by default (still toggleable from the header menu).
        var hiddenByDefault: Bool {
            switch self {
            case .size, .remaining, .uploaded, .ratioLimit, .added, .completed, .seedingTime, .lastActivity,
                 .tracker, .error, .seeds, .peers, .priority: return true
            default: return false
            }
        }

        var identifier: NSUserInterfaceItemIdentifier { .init(rawValue) }
    }

    // MARK: - Init

    init(config: AppConfig, peerHostnameResolver: PeerHostnameResolver = PeerHostnameResolver()) {
        self.refresh = RefreshController(config: config)
        self.peerHostnameResolver = peerHostnameResolver
        self.removeTorrentFileMethod = config.removeTorrentFileMethod
        self.showAddOptions = config.showAddOptions
        self.filesFoldersFirst = config.filesFoldersFirst
        self.showPieceMap = config.showPieceMap
        self.showPeerCountry = config.showPeerCountry
        self.showPeerHostnames = config.showPeerHostnames
        self.smoothTorrentSpeeds = config.smoothTorrentSpeeds
        self.showRelativeTorrentDates = config.showRelativeTorrentDates
        self.addLinksFromClipboard = config.addLinksFromClipboard

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 980, height: 620),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Transmission Remote"
        window.isReleasedWhenClosed = false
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

        buildToolbar()
        applyToolbarLayout(config.toolbarLayout)
        buildLayout()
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
        updatePollingVisibility()
        if refresh.state == .idle { refresh.start() }
    }

    /// Apply a freshly reloaded config without rebuilding the window.
    func applyConfig(_ config: AppConfig) {
        let previousServer = refresh.activeServerConfig.id
        refresh.updateConfig(config)
        if previousServer != refresh.activeServerConfig.id { clearTorrentListForServerChange() }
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
        if showPeerCountry != config.showPeerCountry {
            showPeerCountry = config.showPeerCountry
            applyPeerCountrySetting()
        }
        if showPeerHostnames != config.showPeerHostnames {
            showPeerHostnames = config.showPeerHostnames
            applyPeerHostnameSetting()
        }
        if smoothTorrentSpeeds != config.smoothTorrentSpeeds {
            smoothTorrentSpeeds = config.smoothTorrentSpeeds
            resetTorrentSpeedHistory()
        }
        if showRelativeTorrentDates != config.showRelativeTorrentDates {
            showRelativeTorrentDates = config.showRelativeTorrentDates
            reloadTorrentDateColumns()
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
        let previousServer = refresh.activeServerConfig.id
        refresh.selectServer(named: name)
        guard refresh.activeServerConfig.id != previousServer else { return }
        clearTorrentListForServerChange()
        updateServerPopup()
        updateSpeedLimitsItem()
    }

    private func clearTorrentListForServerChange() {
        labelOperationStatus = nil
        torrentSpeedHistory = TorrentSpeedHistory()
        torrents = []
        sidebar.update(with: torrents)   // drop the old server's counts too
        rebuildDisplayed()
        reloadTorrentRows(restoring: [])
        updateDetail()
        updateStatusBar(state: refresh.state)
    }

    func toggleSidebarLabels() {
        sidebar.setShowsLabels(!sidebar.showsLabels)
        applyFieldGroups()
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
        let listPane = NSView()
        listPane.clipsToBounds = true
        let emptyTitle = NSTextField(wrappingLabelWithString: String(localized: "No matching torrents"))
        emptyTitle.alignment = .center
        emptyTitle.textColor = .secondaryLabelColor
        let clearSearch = NSButton(title: String(localized: "Clear Search"), target: self, action: #selector(clearSearchFromList(_:)))
        clearSearch.bezelStyle = .rounded
        searchEmptyState.orientation = .vertical
        searchEmptyState.alignment = .centerX
        searchEmptyState.spacing = 8
        searchEmptyState.addArrangedSubview(emptyTitle)
        searchEmptyState.addArrangedSubview(clearSearch)
        searchEmptyState.isHidden = true
        for view in [scroll, searchEmptyState] {
            view.translatesAutoresizingMaskIntoConstraints = false
            listPane.addSubview(view)
        }
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: listPane.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: listPane.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: listPane.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: listPane.bottomAnchor),
            searchEmptyState.centerXAnchor.constraint(equalTo: scroll.contentView.centerXAnchor),
            searchEmptyState.centerYAnchor.constraint(equalTo: scroll.contentView.centerYAnchor),
            searchEmptyState.widthAnchor.constraint(lessThanOrEqualTo: scroll.contentView.widthAnchor, constant: -16),
        ])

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
        detailScroll.drawsBackground = false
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
        detailTabView.tabViewType = .noTabsNoBorder
        detailTabView.drawsBackground = false
        let filesScroll = buildFilesOutline()
        let trackersView = buildTrackersTab()
        let peersScroll = buildPeersTable()
        let infoTab = NSTabViewItem(identifier: "info")
        infoTab.label = String(localized: "Info")
        infoTab.view = detailScroll
        let filesTab = NSTabViewItem(identifier: "files")
        filesTab.label = String(localized: "Files")
        filesTab.view = filesScroll
        let trackersTab = NSTabViewItem(identifier: "trackers")
        trackersTab.label = String(localized: "Trackers")
        trackersTab.view = trackersView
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
        buildDetailPane()

        // One horizontal divider between the table and the detail pane.
        detailSplit.isVertical = false
        detailSplit.dividerStyle = .thin
        detailSplit.delegate = self
        detailSplit.addArrangedSubview(listPane)
        detailSplit.addArrangedSubview(detailPane)
        detailSplit.translatesAutoresizingMaskIntoConstraints = false
        detailSplit.autosaveName = "DetailSplit"

        // Sidebar filter groups, then the table/detail split, side by side.
        sidebar.onFilterChange = { [weak self] filter in self?.applyFilter(filter) }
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
        mainSplit.addArrangedSubview(detailSplit)
        mainSplit.setHoldingPriority(.defaultLow, forSubviewAt: 0)
        mainSplit.translatesAutoresizingMaskIntoConstraints = false
        mainSplit.autosaveName = "MainSplit"
        sidebar.scrollView.widthAnchor.constraint(greaterThanOrEqualToConstant: 150).isActive = true

        // Status bar.
        statusLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.stringValue = String(localized: "Connecting…")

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
        statusBar.addSubview(statusLabel)
        statusBar.addSubview(rateSparkline)
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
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
            statusLabel.leadingAnchor.constraint(equalTo: fetchSpinner.trailingAnchor, constant: 8),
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
        NSLayoutConstraint.activate([
            mainSplit.topAnchor.constraint(equalTo: content.topAnchor),
            mainSplit.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            mainSplit.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            mainSplit.bottomAnchor.constraint(equalTo: statusBar.topAnchor),

            statusBar.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            statusBar.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            statusBar.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])
        window.contentView = content

        // Give the detail pane and sidebar sensible starting sizes once laid out —
        // but only when there's no autosaved divider position to restore.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let defaults = UserDefaults.standard
            let height = detailSplit.bounds.height
            if height > 200 {
                if defaults.object(forKey: "NSSplitView Subview Frames DetailSplit") == nil {
                    detailSplit.setPosition(height - 170, ofDividerAt: 0)
                } else if detailPane.frame.height < Self.minimumDetailHeight {
                    detailSplit.setPosition(height - Self.minimumDetailHeight - detailSplit.dividerThickness,
                                            ofDividerAt: 0)
                }
            }
            if defaults.object(forKey: "NSSplitView Subview Frames MainSplit") == nil {
                mainSplit.setPosition(190, ofDividerAt: 0)
            }
        }
        applyFieldGroups()
    }

    private func buildDetailPane() {
        detailTabPicker.segmentCount = detailTabView.numberOfTabViewItems
        detailTabPicker.trackingMode = .selectOne
        detailTabPicker.segmentDistribution = .fillProportionally
        detailTabPicker.target = self
        detailTabPicker.action = #selector(pickDetailTab(_:))
        detailTabPicker.cell?.setAccessibilityLabel(String(localized: "Torrent details"))
        detailTabPicker.setAccessibilityIdentifier("torrent-detail-picker")
        for (index, tab) in detailTabView.tabViewItems.enumerated() {
            detailTabPicker.setLabel(tab.label, forSegment: index)
        }
        synchronizeDetailTabPicker()

        detailPane.boxType = .custom
        detailPane.borderWidth = 0
        detailPane.titlePosition = .noTitle
        detailPane.contentViewMargins = .zero
        detailPane.fillColor = .controlBackgroundColor
        let body = NSView()
        detailPane.contentView = body
        for view in [detailTabPicker, detailTabView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            body.addSubview(view)
        }
        NSLayoutConstraint.activate([
            detailTabPicker.topAnchor.constraint(equalTo: body.topAnchor, constant: 11),
            detailTabPicker.centerXAnchor.constraint(equalTo: body.centerXAnchor),
            detailTabPicker.leadingAnchor.constraint(greaterThanOrEqualTo: body.leadingAnchor, constant: 8),
            detailTabPicker.trailingAnchor.constraint(lessThanOrEqualTo: body.trailingAnchor, constant: -8),
            detailTabView.topAnchor.constraint(equalTo: detailTabPicker.bottomAnchor, constant: 8),
            detailTabView.leadingAnchor.constraint(equalTo: body.leadingAnchor),
            detailTabView.trailingAnchor.constraint(equalTo: body.trailingAnchor),
            detailTabView.bottomAnchor.constraint(equalTo: body.bottomAnchor),
        ])
    }

    @objc private func pickDetailTab(_ picker: NSSegmentedControl) {
        let index = picker.selectedSegment
        guard detailTabView.tabViewItems.indices.contains(index) else { return }
        detailTabView.selectTabViewItem(at: index)
    }

    func synchronizeDetailTabPicker() {
        detailTabPicker.selectedSegment = detailTabView.selectedTabViewItem.map(detailTabView.indexOfTabViewItem) ?? -1
    }

    func setDetailTabLabel(_ label: String, identifier: String) {
        guard let index = detailTabView.tabViewItems.firstIndex(where: { ($0.identifier as? String) == identifier })
        else { return }
        let item = detailTabView.tabViewItem(at: index)
        guard item.label != label else { return }
        item.label = label
        detailTabPicker.setLabel(label, forSegment: index)
        detailTabPicker.invalidateIntrinsicContentSize()
    }

    private func configureColumns() {
        for column in Column.allCases {
            let col = NSTableColumn(identifier: column.identifier)
            col.title = column.title
            col.width = max(column.width, col.headerCell.cellSize.width + 12)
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
        for column in Column.allCases where column != .name {
            let item = menu.addItem(withTitle: column.title.isEmpty ? column.rawValue : column.title,
                                    action: #selector(toggleColumn(_:)), keyEquivalent: "")
            item.representedObject = column.rawValue
            item.target = self
        }
        menu.addItem(.separator())
        let fit = menu.addItem(withTitle: String(localized: "Auto-Size Columns"), action: #selector(autoSizeColumns(_:)), keyEquivalent: "")
        fit.target = self
        return menu
    }

    @objc private func toggleColumn(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String,
              let col = tableView.tableColumns.first(where: { $0.identifier.rawValue == key }) else { return }
        col.isHidden.toggle()
        if key == Column.status.rawValue,
           let nameIndex = tableView.tableColumns.firstIndex(where: { $0.identifier == Column.name.identifier }),
           !displayed.isEmpty {
            tableView.reloadData(forRowIndexes: IndexSet(0..<displayed.count), columnIndexes: IndexSet(integer: nameIndex))
        }
        applyFieldGroups()
    }

    /// Refresh the header menu checkmarks to reflect current column visibility.
    func menuNeedsUpdate(_ menu: NSMenu) {
        updatePriorityMarks(in: menu)
        for item in menu.items {
            guard let key = item.representedObject as? String,
                  let col = tableView.tableColumns.first(where: { $0.identifier.rawValue == key }) else { continue }
            item.state = col.isHidden ? .off : .on
        }
    }

    /// Size each visible column to fit its header and the widest displayed value.
    @objc private func autoSizeColumns(_ sender: Any?) {
        let font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
        let attrs: [NSAttributedString.Key: Any] = [.font: font]
        let reference = Date.now
        for col in tableView.tableColumns where !col.isHidden {
            guard let column = Column(rawValue: col.identifier.rawValue) else { continue }
            if column == .progress { continue }   // fixed-style bar cell
            var maxWidth = (col.title as NSString).size(withAttributes: attrs).width + 16
            for t in displayed {
                let text = cellText(for: column, torrent: t, dateReference: reference)
                let decoration = column == .name && t.hasError ? TorrentNameCellView.warningWidth : 0
                let w = (text as NSString).size(withAttributes: attrs).width + 16 + decoration
                if w > maxWidth { maxWidth = w }
            }
            col.width = min(max(maxWidth, col.minWidth), 600)
        }
    }

    // MARK: - Refresh wiring

    private func wireRefresh() {
        refresh.onTorrents = { [weak self] torrents in
            self?.applyTorrents(torrents)
        }
        refresh.onState = { [weak self] state in
            switch state {
            case .idle, .connecting, .failed: self?.resetTorrentSpeedHistory()
            case .connected: break
            }
            self?.resetPropertiesForInactiveServer()
            self?.invalidateTrackerSelectionIfNeeded()
            self?.invalidatePeerSelectionIfNeeded()
            self?.updateSearchEmptyState()
            self?.updateStatusBar(state: state)
            self?.drainPendingAdds()
            self?.onConnectionStateChanged?()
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
                if self.isTorrentListVisible, self.showRelativeTorrentDates, case .failed = self.refresh.state {
                    self.reloadTorrentDateColumns()
                }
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
        if smoothTorrentSpeeds, isTorrentListVisible, let client = refresh.activeClient,
           refresh.resolvedServer?.id == refresh.activeServerConfig.id {
            if trackersSourceClient !== client { torrentSpeedHistory = TorrentSpeedHistory() }
            torrentSpeedHistory.observe(incoming)
        } else {
            torrentSpeedHistory = TorrentSpeedHistory()
        }
        trackersSourceClient = refresh.activeClient
        torrents = incoming
        sortTorrents()
        sidebar.update(with: torrents)
        rebuildDisplayed()
        refreshTorrentRows(previousIds: previousIds, restoring: selectedIds)
        updateLabelSelectionRevision()
        updateDetail()
        loadFilesIfNeeded()
        loadTrackersIfNeeded()
        loadPeersIfNeeded()
        loadPropertiesIfNeeded()
        loadPiecesIfNeeded()
        updateStatusBar(state: refresh.state)
        window?.toolbar?.validateVisibleItems()
        if detailResponder === filesOutline || detailResponder === trackersTable || detailResponder === peersTable {
            window?.makeFirstResponder(detailResponder)
        }
    }

    private func refreshTorrentRows(previousIds: [Int], restoring selectedIds: Set<Int>) {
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
            reloadTorrentRows(restoring: selectedIds)
        }
    }

    private func resetTorrentSpeedHistory() {
        guard !torrentSpeedHistory.isEmpty else { return }
        let selectedIds = selectedTorrentIds()
        let previousIds = displayed.map(\.id)
        let responder = window?.firstResponder
        torrentSpeedHistory = TorrentSpeedHistory()
        sortTorrents()
        rebuildDisplayed()
        refreshTorrentRows(previousIds: previousIds, restoring: selectedIds)
        if let responder, window?.firstResponder !== responder {
            window?.makeFirstResponder(responder)
        }
    }

    /// Recompute the rendered list from `torrents` + `filterText` + `searchMode`.
    ///
    /// Empty filter: show everything in the current column-sort order. `.exact`:
    /// case-insensitive substring filter, keeping the column-sort order. `.fuzzy`:
    /// subsequence matching (see `FuzzyMatch`), ranked by match quality so the
    /// closest matches float to the top (e.g. `ppgrl` finds "papergirls").
    private func rebuildDisplayed() {
        defer { updateSearchEmptyState() }
        // Sidebar filter first, then the search box.
        let base = activeFilter == .all ? torrents : torrents.filter { activeFilter.matches($0) }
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

    private func updateSearchEmptyState() {
        searchEmptyState.isHidden = filterText.isEmpty || !displayed.isEmpty || activeTorrentListClient == nil
    }

    @objc private func clearSearchFromList(_ sender: NSButton) {
        setSearchText("")
        guard let window else { return }
        if let searchField, searchField.window === window, !searchField.isHiddenOrHasHiddenAncestor,
           window.makeFirstResponder(searchField) {
            return
        }
        window.makeFirstResponder(tableView)
    }

    private func restoreSelection(_ ids: Set<Int>) {
        guard !ids.isEmpty else { return }
        let rows = IndexSet(displayed.enumerated()
            .filter { ids.contains($0.element.id) }
            .map { $0.offset })
        tableView.selectRowIndexes(rows, byExtendingSelection: false)
    }

    private func reloadTorrentRows(restoring ids: Set<Int>) {
        restoringTorrentRows = true
        tableView.reloadData()
        restoreSelection(ids)
        restoringTorrentRows = false
        updateLabelSelectionRevision()
        loadTrackersIfNeeded()
        loadPeersIfNeeded()
    }

    private func updateLabelSelectionRevision() {
        let hashes = Set(selectedTorrents.map(\.hashString))
        guard hashes != labelSelectionHashes else { return }
        labelSelectionHashes = hashes
        labelSelectionRevision = UUID()
    }

    /// Apply a sidebar filter selection and re-render the list.
    private func applyFilter(_ filter: SidebarFilter) {
        guard filter != activeFilter else { return }
        activeFilter = filter
        let ids = selectedTorrentIds()
        rebuildDisplayed()
        reloadTorrentRows(restoring: ids)
        updateDetail()
        loadFilesIfNeeded()
        loadTrackersIfNeeded()
        loadPeersIfNeeded()
        loadPropertiesIfNeeded()
        loadPiecesIfNeeded()
        updateFreeSpaceTarget()
        updateStatusBar(state: refresh.state)
    }

    /// Point the free-space figure at the folder in view (issue #20).
    private func updateFreeSpaceTarget() {
        var sidebarFolder: String?
        if case .folder(let dir) = activeFilter { sidebarFolder = dir }
        let selection = selectedTorrentIds().compactMap { id in torrents.first { $0.id == id } }
        let path = FreeSpaceTarget.path(selection: selection, sidebarFolder: sidebarFolder, defaultDir: nil)
        refresh.freeSpacePath = path
    }

    /// Live filtering as the user types in the toolbar search field.
    @objc func searchChanged(_ sender: NSSearchField) {
        let selectedIds = selectedTorrentIds()
        filterText = sender.stringValue
        rebuildDisplayed()
        reloadTorrentRows(restoring: selectedIds)
        updateDetail()
        updateStatusBar(state: refresh.state)
        window?.toolbar?.validateVisibleItems()
    }

    func setLabelOperationStatus(_ status: String?) {
        labelOperationStatus = status
        updateStatusBar(state: refresh.state)
    }

    private func updateStatusBar(state: RefreshController.State) {
        idleDot.contentTintColor = connectionDotColor(for: state)
        let connection: String
        switch state {
        case .idle: connection = String(localized: "Connecting…")
        case .connecting: connection = String(localized: "Connecting…")
        case .connected(let version): connection = String(localized: "Connected — Transmission \(version)")
        case .failed(let message): connection = "⚠︎ \(message)"
        }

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

        var parts = [labelOperationStatus, count].compactMap { $0 }
        if !breakdown.isEmpty { parts.append(breakdown) }
        if !rates.isEmpty { parts.append(rates) }
        if let free = refresh.freeSpace, free >= 0 {
            var text = String(localized: "Free: \(Formatters.size(free))")
            if let dir = refresh.freeSpacePath, dir != refresh.defaultDownloadDir {
                text += " (\((dir as NSString).lastPathComponent))"
            }
            parts.append(text)
        }
        parts.append(connection)
        statusLabel.stringValue = parts.joined(separator: "      ")
    }

    // MARK: - Sorting

    private func sortTorrents() {
        // Mac table semantics: `sortDescriptors` is primary-first (the last-clicked
        // header leads, earlier clicks follow as tie-breakers). Unknown keys are skipped.
        let levels: [(ascending: Bool, before: (Torrent, Torrent) -> Bool)] =
            tableView.sortDescriptors.compactMap { descriptor in
                guard let key = descriptor.key, let column = Column(rawValue: key) else { return nil }
                return (descriptor.ascending, comparator(for: column))
            }
        guard !levels.isEmpty else {
            torrents.sort { $0.addedDate < $1.addedDate }
            return
        }
        torrents = Torrent.ordered(torrents, levels: levels)
    }

    private func comparator(for column: Column) -> (Torrent, Torrent) -> Bool {
        switch column {
        case .queue: return { $0.queuePosition < $1.queuePosition }
        case .name: return { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        case .size: return { $0.totalSize < $1.totalSize }
        case .remaining: return { $0.leftUntilDone < $1.leftUntilDone }
        case .status:
            return {
                if $0.hasError != $1.hasError { return !$0.hasError }
                return !$0.hasError && $0.statusSortRank < $1.statusSortRank
            }
        case .progress: return { $0.displayProgress < $1.displayProgress }
        case .down: return { [torrentSpeedHistory] in torrentSpeedHistory.rates(for: $0).down < torrentSpeedHistory.rates(for: $1).down }
        case .up: return { [torrentSpeedHistory] in torrentSpeedHistory.rates(for: $0).up < torrentSpeedHistory.rates(for: $1).up }
        case .eta: return { $0.eta < $1.eta }
        case .ratio: return { $0.uploadRatio < $1.uploadRatio }
        case .uploaded: return { $0.uploadedEver < $1.uploadedEver }
        case .ratioLimit: return { $0.effectiveRatioLimit < $1.effectiveRatioLimit }
        case .added: return { $0.addedDate < $1.addedDate }
        case .completed: return { $0.doneDate < $1.doneDate }
        case .seedingTime: return { ($0.secondsSeeding ?? -1) < ($1.secondsSeeding ?? -1) }
        case .lastActivity: return { $0.activityDate < $1.activityDate }
        case .tracker: return { ($0.trackerHost ?? "").localizedCaseInsensitiveCompare($1.trackerHost ?? "") == .orderedAscending }
        case .error: return { $0.sortsBeforeByError($1) }
        case .seeds: return { $0.seedsConnected < $1.seedsConnected }
        case .peers: return { $0.peersConnectedForUpload < $1.peersConnectedForUpload }
        case .priority: return { $0.bandwidthPriorityRaw < $1.bandwidthPriorityRaw }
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
            case .added: groups.insert(.added)
            case .completed: groups.insert(.completed)
            case .seedingTime: groups.insert(.seedingTime)
            case .lastActivity: groups.insert(.lastActivity)
            default: break
            }
        }
        if detailTabView.selectedTabViewItem?.identifier as? String == "info" { groups.insert(.info) }
        if sidebar.showsLabels { groups.insert(.labels) }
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
        Set(tableView.selectedRowIndexes.compactMap { row in
            displayed.indices.contains(row) ? displayed[row].id : nil
        })
    }

    var selectedTorrents: [Torrent] {
        tableView.selectedRowIndexes.compactMap { row in
            displayed.indices.contains(row) ? displayed[row] : nil
        }
    }

    func torrentAt(row: Int) -> Torrent? {
        displayed.indices.contains(row) ? displayed[row] : nil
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

    private func reloadTorrentDateColumns() {
        guard !displayed.isEmpty else { return }
        let dateIDs = [Column.added.identifier, Column.completed.identifier, Column.lastActivity.identifier]
        let columns = IndexSet(tableView.tableColumns.enumerated().compactMap { index, column in
            !column.isHidden && dateIDs.contains(column.identifier) ? index : nil
        })
        guard !columns.isEmpty else { return }
        tableView.reloadData(forRowIndexes: IndexSet(0..<displayed.count), columnIndexes: columns)
    }

    private func torrentDateText(_ epoch: Double, relativeTo reference: Date?) -> String {
        guard showRelativeTorrentDates else { return Formatters.date(epoch) }
        return Formatters.relativeDate(epoch, relativeTo: reference ?? .now, formatter: relativeTorrentDateFormatter)
    }

    private var isStatusColumnHidden: Bool {
        tableView.tableColumn(withIdentifier: Column.status.identifier)?.isHidden != false
    }

    /// Text shown for a torrent in a given column (shared by the cell view and the
    /// auto-size routine). Progress renders as a bar, so it returns "".
    private func cellText(for column: Column, torrent t: Torrent, dateReference: Date? = nil) -> String {
        switch column {
        case .queue: return "\(t.queuePosition + 1)"
        case .name: return TorrentNameCellView.displayName(t.name, showError: t.hasError && isStatusColumnHidden)
        case .size: return Formatters.size(t.totalSize)
        case .remaining: return Formatters.size(t.leftUntilDone)
        case .status: return t.hasError ? String(localized: "Error") : t.localizedStatusName
        case .progress: return ""
        case .down: return Formatters.speed(torrentSpeedHistory.rates(for: t).down)
        case .up: return Formatters.speed(torrentSpeedHistory.rates(for: t).up)
        case .eta: return t.etaDisplay
        case .ratio: return Formatters.ratio(t.uploadRatio)
        case .uploaded: return Formatters.size(t.uploadedEver)
        case .ratioLimit: return t.seedRatioDisplay
        case .added: return torrentDateText(t.addedDate, relativeTo: dateReference)
        case .completed: return torrentDateText(t.doneDate, relativeTo: dateReference)
        case .seedingTime: return t.secondsSeeding.map(Formatters.duration) ?? "—"
        case .lastActivity: return torrentDateText(t.activityDate, relativeTo: dateReference)
        case .tracker: return t.trackerHost ?? "—"
        case .error: return t.errorString.components(separatedBy: .newlines).joined(separator: " ")
        case .seeds: return Formatters.peerCount(connected: t.seedsConnected, total: t.seedsTotal)
        case .peers: return Formatters.peerCount(connected: t.peersConnectedForUpload, total: t.leechersTotal)
        case .priority: return t.bandwidthPriority.localizedName
        }
    }

    /// Colour the progress bar by torrent state (native polish).
    func progressColor(for t: Torrent) -> NSColor {
        if t.hasError { return .systemRed }
        switch t.status {
        case .stopped: return .systemGray
        case .checking, .checkWait: return .systemOrange
        case .seeding: return .systemGreen
        default:
            return t.percentDone >= 1 ? .systemGreen : .controlAccentColor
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

    // MARK: - Window observation (pause when hidden)

    private func observeWindow() {
        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(windowHidden), name: NSWindow.didMiniaturizeNotification, object: window)
        nc.addObserver(self, selector: #selector(mainWindowClosing), name: NSWindow.willCloseNotification, object: window)
        nc.addObserver(self, selector: #selector(updatePollingVisibility), name: NSWindow.didDeminiaturizeNotification, object: window)
        nc.addObserver(self, selector: #selector(updatePollingVisibility), name: NSWindow.didBecomeKeyNotification, object: window)
        nc.addObserver(self, selector: #selector(appBecameActive), name: NSApplication.didBecomeActiveNotification, object: nil)
        nc.addObserver(self, selector: #selector(synchronizePeerVisibility),
                       name: NSSplitView.didResizeSubviewsNotification, object: detailSplit)
    }

    @objc private func windowHidden() {
        isTorrentListVisible = false
        refresh.setPaused(true)
        resetTorrentSpeedHistory()
        clearPeers()
    }

    @objc private func mainWindowClosing() {
        mainWindowRevision = UUID()
        windowHidden()
    }

    @objc func updatePollingVisibility() {
        let paused = NSApp.isHidden || window?.isVisible != true || window?.isMiniaturized == true
        isTorrentListVisible = !paused
        refresh.setPaused(paused)
        if paused { resetTorrentSpeedHistory() }
        if !paused, showRelativeTorrentDates { reloadTorrentDateColumns() }
        synchronizePeerVisibility()
    }

    @objc private func appBecameActive() { checkClipboardForLink() }
}

extension MainWindowController: NSSplitViewDelegate {
    func splitView(_ splitView: NSSplitView, resizeSubviewsWithOldSize oldSize: NSSize) {
        splitView.adjustSubviews()
        guard splitView.arrangedSubviews.count == 2, let listPane = splitView.arrangedSubviews.first else { return }
        let availableHeight = splitView.bounds.height - splitView.dividerThickness
        guard availableHeight >= Self.minimumTorrentListHeight + Self.minimumDetailHeight else { return }
        if listPane.frame.height < Self.minimumTorrentListHeight {
            splitView.setPosition(Self.minimumTorrentListHeight, ofDividerAt: 0)
        } else if detailPane.frame.height < Self.minimumDetailHeight {
            splitView.setPosition(availableHeight - Self.minimumDetailHeight, ofDividerAt: 0)
        }
    }

    func splitView(_ splitView: NSSplitView, shouldAdjustSizeOfSubview subview: NSView) -> Bool {
        subview !== detailPane
    }

    func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposedMaximumPosition: CGFloat,
                   ofSubviewAt dividerIndex: Int) -> CGFloat {
        max(0, proposedMaximumPosition - Self.minimumDetailHeight)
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
        reloadTorrentRows(restoring: ids)
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        if (notification.object as AnyObject) === trackersTable {
            updateTrackerActions()
            return
        }
        // A Files/Peers row selection is not a torrent selection.
        guard (notification.object as AnyObject) !== filesOutline,
              (notification.object as AnyObject) !== peersTable else { return }
        updateDetail()
        updateFreeSpaceTarget()
        updateStatusBar(state: refresh.state)
        loadFilesIfNeeded()
        if !restoringTorrentRows {
            updateLabelSelectionRevision()
            loadTrackersIfNeeded()
            loadPeersIfNeeded()
        }
        loadPropertiesIfNeeded()
        loadPiecesIfNeeded()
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

        if column == .name {
            let cell = (tableView.makeView(withIdentifier: TorrentNameCellView.reuseIdentifier, owner: self) as? TorrentNameCellView)
                ?? TorrentNameCellView()
            cell.configure(name: t.name, hasError: t.hasError, showErrorText: isStatusColumnHidden)
            return cell
        }

        if column == .progress {
            let cell = (tableView.makeView(withIdentifier: ProgressCellView.reuseIdentifier, owner: self) as? ProgressCellView)
                ?? {
                    let c = ProgressCellView()
                    c.identifier = ProgressCellView.reuseIdentifier
                    return c
                }()
            cell.configure(fraction: t.displayProgress, color: progressColor(for: t))
            return cell
        }

        // Dates use a self-adapting cell that re-picks compact vs full date in its own
        // `layout()` — so it flips live as the column is dragged wider/narrower.
        let epoch: Double?
        switch column {
        case .added: epoch = t.addedDate
        case .completed: epoch = t.doneDate
        case .lastActivity: epoch = t.activityDate
        default: epoch = nil
        }
        if let epoch {
            let cell = (tableView.makeView(withIdentifier: AddedDateCellView.reuseIdentifier, owner: self) as? AddedDateCellView)
                ?? {
                    let c = AddedDateCellView()
                    c.identifier = AddedDateCellView.reuseIdentifier
                    return c
                }()
            cell.configure(epoch: epoch, midThreshold: addedWidthThresholds.mid,
                           fullThreshold: addedWidthThresholds.full,
                           relativeText: showRelativeTorrentDates ? torrentDateText(epoch, relativeTo: nil) : nil)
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
        // The Error column clips long messages, so the full text (with the code, as the Info tab shows it) goes in the tooltip.
        cell.toolTip = column == .error && t.hasError ? "[\(t.errorCode)] \(t.errorString)" : nil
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
        guard displayed.indices.contains(row) else { return nil }
        return resolvedDragWriter(forRemotePath: remotePath(for: displayed[row]))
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
        guard displayed.indices.contains(row) else { return nil }
        return resolvedExistingLocalURL(forRemotePath: remotePath(for: displayed[row]))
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
        guard displayed.indices.contains(row) else { return nil }
        return unavailableToastMessage(forRemotePath: remotePath(for: displayed[row]))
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

/// The Name column always gives errored torrents a warning shape. If the Status
/// column is hidden, it also shows and announces the error status beside the name.
final class TorrentNameCellView: NSTableCellView {
    static let reuseIdentifier = NSUserInterfaceItemIdentifier("TorrentNameCell")
    private static let warningSize: CGFloat = 13
    private static let spacing: CGFloat = 5
    static let warningWidth = warningSize + spacing
    private let warning = NSImageView()
    private let label = NSTextField(labelWithString: "")

    static func displayName(_ name: String, showError: Bool) -> String {
        guard showError else { return name }
        let status = String(localized: "Error")
        return String(localized: "\(status): \(name)")
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        identifier = Self.reuseIdentifier
        warning.image = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: nil)
        warning.contentTintColor = .systemOrange
        warning.imageScaling = .scaleProportionallyDown
        warning.setAccessibilityElement(false)
        imageView = warning
        label.font = .systemFont(ofSize: NSFont.systemFontSize)
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        textField = label

        let contents = NSStackView(views: [warning, label])
        contents.orientation = .horizontal
        contents.alignment = .centerY
        contents.spacing = Self.spacing
        contents.detachesHiddenViews = true
        contents.translatesAutoresizingMaskIntoConstraints = false
        addSubview(contents)
        NSLayoutConstraint.activate([
            warning.widthAnchor.constraint(equalToConstant: Self.warningSize),
            warning.heightAnchor.constraint(equalToConstant: Self.warningSize),
            contents.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            contents.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            contents.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(name: String, hasError: Bool, showErrorText: Bool) {
        warning.isHidden = !hasError
        label.stringValue = Self.displayName(name, showError: hasError && showErrorText)
    }
}

/// Date cell that adapts absolute dates to the column width in
/// three steps: numeric date when narrow, numeric date+time at a middle width, and
/// the full date+time when wide. It decides in `layout()` — called on every frame
/// change, including continuously while the column is dragged — so the form flips
/// live without any resize notification.
final class AddedDateCellView: NSTableCellView {
    static let reuseIdentifier = NSUserInterfaceItemIdentifier("AddedDateCell")

    /// The three increasingly detailed date forms, in ascending width order.
    private enum Form { case date, dateTime, full }

    private let label = NSTextField(labelWithString: "")
    private var epoch: Double = 0
    private var midThreshold: CGFloat = 0
    private var fullThreshold: CGFloat = .greatestFiniteMagnitude
    private var showsRelativeDate = false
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

    func configure(epoch: Double, midThreshold: CGFloat, fullThreshold: CGFloat, relativeText: String? = nil) {
        self.epoch = epoch
        self.midThreshold = midThreshold
        self.fullThreshold = fullThreshold
        showsRelativeDate = relativeText != nil
        let exactDate = showsRelativeDate && epoch > 0 && epoch.isFinite ? Formatters.dateTime(epoch) : nil
        toolTip = exactDate
        label.setAccessibilityHelp(exactDate)
        currentForm = nil          // force a re-render for the (reused) cell
        if let relativeText {
            label.stringValue = relativeText
        } else {
            applyText()
        }
    }

    override func layout() {
        super.layout()
        if !showsRelativeDate { applyText() }
    }

    private func applyText() {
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
