import AppKit

/// Toolbar, context menu, and the start/stop/force-start/rename/move actions.
extension MainWindowController: NSToolbarDelegate, NSToolbarItemValidation, NSMenuItemValidation {
    func buildToolbar() {
        if !TestIsolation.isActive { ToolbarGroups.migrateConfiguration() }
        let toolbar = NSToolbar(identifier: ToolbarGroups.autosaveIdentifier)
        toolbar.delegate = self
        toolbar.allowsUserCustomization = true
        toolbar.allowsDisplayModeCustomization = true
        displayModeObservation = toolbar.observeLayoutChanges(
            current: { [weak self] in self?.toolbarLayout ?? .default },
            onChange: { [weak self] layout in
                guard let self else { return }
                self.applyToolbarLayout(layout)
                self.onToolbarLayoutChange?(layout)
            })
        // Hiding the toolbar must bring the title back (and re-hide it on show).
        toolbarVisibilityObservation = toolbar.observeVisibility { [weak self] in
            guard let self else { return }
            self.applyToolbarLayout(self.toolbarLayout)
        }
        toolbar.autosavesConfiguration = !TestIsolation.isActive
        window?.toolbar = toolbar
        if let window { displayModeMenuFilter = ToolbarDisplayModeMenuFilter(window: window) }
    }

    /// Apply the saved title and label settings after attaching the toolbar,
    /// then update the controls that depend on whether captions are visible.
    func applyToolbarLayout(_ layout: ToolbarLayout) {
        guard let window else { return }
        toolbarLayout = layout
        window.apply(toolbarLayout: layout)
        window.toolbar?.items.forEach(updateToolTip)
        updateServerPopup()
    }

    /// Hidden labels show as tooltips instead; visible labels need none.
    private func updateToolTip(_ item: NSToolbarItem) {
        if let group = item as? NativeToolbarGroup {
            group.setShowsLabels(toolbarLayout.showsLabels)
            group.subitems.forEach(updateToolTip)
            group.refreshContents()
            return
        }
        let tips = toolbarLayout.showsToolTips
        switch item.itemIdentifier {
        case ToolbarID.server:
            item.toolTip = refresh.currentServerName
        case ToolbarID.speedLimits: item.toolTip = tips ? speedSummary(refresh.session) : nil
        case ToolbarID.search: break   // its placeholder already explains it
        default: item.toolTip = tips && !item.label.isEmpty ? item.label : nil
        }
    }

    /// Items added later via Customize Toolbar pick up the current tooltips.
    func toolbarWillAddItem(_ notification: Notification) {
        guard let item = notification.userInfo?["item"] as? NSToolbarItem else { return }
        updateToolTip(item)
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        ToolbarID.defaultItems
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [ToolbarID.transferControls, ToolbarID.torrentControls, ToolbarID.serverControls,
         ToolbarID.add, ToolbarID.start, ToolbarID.stop, ToolbarID.forceStart,
         ToolbarID.rename, ToolbarID.move, ToolbarID.verify, ToolbarID.remove,
         ToolbarID.search, ToolbarID.server, ToolbarID.serverOptions, ToolbarID.speedLimits, .space, .flexibleSpace]
    }

    func toolbar(_ toolbar: NSToolbar,
                 itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        if let members = ToolbarID.groups[itemIdentifier] {
            buildingToolbarGroup = true
            defer { buildingToolbarGroup = false }
            let items = members.compactMap {
                self.toolbar(toolbar, itemForItemIdentifier: $0, willBeInsertedIntoToolbar: flag)
            }
            return NativeToolbarGroup(id: itemIdentifier, items: items, palette: !flag,
                                      showsLabels: toolbarLayout.showsLabels)
        }
        if itemIdentifier == ToolbarID.server { return makeNativeServerItem() }
        if itemIdentifier == ToolbarID.speedLimits {
            let item = NSMenuToolbarItem(itemIdentifier: itemIdentifier)
            item.label = String(localized: "Speed Limits")
            item.isBordered = true
            item.autovalidates = false
            configureSpeedLimitsItem(item)
            return item
        }
        // The live-filter search box.
        if itemIdentifier == ToolbarID.search {
            let item = NSSearchToolbarItem(itemIdentifier: itemIdentifier)
            item.searchField.placeholderString = searchPlaceholder
            item.searchField.sendsWholeSearchString = false
            item.searchField.sendsSearchStringImmediately = true
            item.searchField.target = self
            item.searchField.action = #selector(searchChanged(_:))
            item.searchField.searchMenuTemplate = searchModeMenu()
            item.preferredWidthForSearchField = 220
            item.visibilityPriority = .high
            // The palette also asks for an item (flag false); only the live one is ours.
            if flag { searchField = item.searchField }
            return item
        }

        // The Add pull-down: primary click adds a file; the menu offers file/link.
        if itemIdentifier == ToolbarID.add {
            let item = NSMenuToolbarItem(itemIdentifier: itemIdentifier)
            item.label = String(localized: "Add")
            item.image = NSImage(systemSymbolName: "plus", accessibilityDescription: String(localized: "Add"))
            item.isBordered = true
            item.target = self
            item.action = #selector(addFile(_:))
            item.menu = addMenu()
            return item
        }

        let spec: (label: String, symbol: String, action: Selector)?
        switch itemIdentifier {
        case ToolbarID.serverOptions: spec = (String(localized: "Server Settings"), "slider.horizontal.3", #selector(openServerSettings(_:)))
        case ToolbarID.start: spec = (String(localized: "Start"), "play", #selector(startSelected(_:)))
        case ToolbarID.stop: spec = (String(localized: "Stop"), "stop", #selector(stopSelected(_:)))
        case ToolbarID.forceStart: spec = (String(localized: "Force Start"), "forward", #selector(forceStartSelected(_:)))
        case ToolbarID.rename: spec = (String(localized: "Rename"), "square.and.pencil", #selector(renameSelected(_:)))
        case ToolbarID.move: spec = (String(localized: "Move"), "folder", #selector(moveSelected(_:)))
        case ToolbarID.verify: spec = (String(localized: "Verify"), "checkmark.shield", #selector(verifySelected(_:)))
        case ToolbarID.remove: spec = (String(localized: "Remove…"), "trash", #selector(removeSelected(_:)))
        default: spec = nil
        }
        guard let spec else { return nil }

        let item = NSToolbarItem(itemIdentifier: itemIdentifier)
        item.label = spec.label
        item.image = NSImage(systemSymbolName: spec.symbol, accessibilityDescription: spec.label)
        item.target = self
        item.action = spec.action
        item.isBordered = true
        return item
    }

    private func makeNativeServerItem() -> NSMenuToolbarItem {
        let item = NSMenuToolbarItem(itemIdentifier: ToolbarID.server)
        item.label = String(localized: "Server")
        item.image = NSImage(systemSymbolName: "externaldrive.connected.to.line.below", accessibilityDescription: String(localized: "Server"))
        item.isBordered = true
        item.autovalidates = false
        configureServerItem(item, standalone: !buildingToolbarGroup)
        return item
    }

    private func configureServerItem(_ item: NSMenuToolbarItem, standalone: Bool) {
        if standalone {
            // AppKit outlines an item that has text; draw the name into a template image instead.
            item.title = ""
            item.image = NativeToolbarGroup.imageWithTitle(
                refresh.currentServerName,
                icon: NSImage(systemSymbolName: "externaldrive.connected.to.line.below", accessibilityDescription: String(localized: "Server")),
                scale: toolbarLayout.showsLabels ? 1 : NativeToolbarGroup.iconOnlyScale)
        } else {
            item.title = refresh.currentServerName
        }
        item.toolTip = refresh.currentServerName
        item.menu = makeServerMenu()
    }

    func updateServerPopup() {
        let items = window?.toolbar?.items ?? []
        for item in ToolbarGroups.menuItems(in: items, identifier: ToolbarID.server) {
            configureServerItem(item, standalone: items.contains { $0 === item })
        }
        refreshNativeServerControls()
    }

    func refreshNativeServerControls() {
        for case let group as NativeToolbarGroup in window?.toolbar?.items ?? []
            where group.itemIdentifier == ToolbarID.serverControls {
            group.refreshContents()
        }
    }

    private func makeServerMenu() -> NSMenu {
        let menu = NSMenu(title: String(localized: "Server"))
        for name in refresh.availableServerNames {
            let item = menu.addItem(withTitle: name, action: #selector(serverMenuChanged(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = name
            item.state = name == refresh.currentServerName ? .on : .off
        }
        return menu
    }

    @objc private func serverMenuChanged(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String else { return }
        selectServer(name)
    }

    /// Pull-down for the Add toolbar item: torrent file or magnet/URL.
    private func addMenu() -> NSMenu {
        let menu = NSMenu()
        let file = menu.addItem(withTitle: String(localized: "Add Torrent File…"), action: #selector(addFile(_:)), keyEquivalent: "")
        file.target = self
        let link = menu.addItem(withTitle: String(localized: "Add Magnet or URL…"), action: #selector(addLink(_:)), keyEquivalent: "")
        link.target = self
        return menu
    }

    /// The magnifying-glass dropdown menu inside the search field: pick the match
    /// mode (Fuzzy vs Exact). Checkmarks are kept current in `validateMenuItem`.
    private func searchModeMenu() -> NSMenu {
        let menu = NSMenu()
        let fuzzy = menu.addItem(withTitle: String(localized: "Fuzzy Match"),
                                 action: #selector(searchModeChanged(_:)), keyEquivalent: "")
        fuzzy.tag = SearchMode.fuzzy.rawValue
        fuzzy.target = self
        let exact = menu.addItem(withTitle: String(localized: "Exact Match"),
                                 action: #selector(searchModeChanged(_:)), keyEquivalent: "")
        exact.tag = SearchMode.exact.rawValue
        exact.target = self
        return menu
    }

    @objc func searchModeChanged(_ sender: NSMenuItem) {
        guard let mode = SearchMode(rawValue: sender.tag) else { return }
        setSearchMode(mode)
    }

    static let torrentPriorityMenuTitle = "TorrentPriority"
    static let filePriorityMenuTitle = "FilePriority"

    /// Put a checkmark beside every priority the targeted torrents / files have
    /// (several when the selection is mixed). Called as a priority submenu opens.
    func updatePriorityMarks(in menu: NSMenu) {
        let present: Set<Int>
        switch menu.title {
        case Self.torrentPriorityMenuTitle: present = Set(selectionForAction().map(\.bandwidthPriorityRaw))
        case Self.filePriorityMenuTitle: present = Set(targetedFilePriorities().map(\.rawValue))
        default: return
        }
        for item in menu.items { item.state = present.contains(item.tag) ? .on : .off }
    }

    func rowContextMenu() -> NSMenu {
        let menu = NSMenu()
        menu.delegate = self
        menu.addItem(withTitle: String(localized: "Start"), action: #selector(startSelected(_:)), keyEquivalent: "s")
            .keyEquivalentModifierMask = [.command]
        menu.addItem(withTitle: String(localized: "Stop"), action: #selector(stopSelected(_:)), keyEquivalent: ".")
            .keyEquivalentModifierMask = [.command]
        menu.addItem(withTitle: String(localized: "Force Start"), action: #selector(forceStartSelected(_:)), keyEquivalent: "s")
            .keyEquivalentModifierMask = [.command, .option]
        menu.addItem(.separator())
        menu.addItem(withTitle: String(localized: "Verify"), action: #selector(verifySelected(_:)), keyEquivalent: "")
        menu.addItem(withTitle: String(localized: "Reannounce"), action: #selector(reannounceSelected(_:)), keyEquivalent: "")

        // Queue submenu.
        let queueItem = menu.addItem(withTitle: String(localized: "Queue"), action: nil, keyEquivalent: "")
        let queueMenu = NSMenu()
        let queueSpecs: [(String, Int)] = [
            (String(localized: "Move to Top"), QueueMoveTag.top), (String(localized: "Move Up"), QueueMoveTag.up),
            (String(localized: "Move Down"), QueueMoveTag.down), (String(localized: "Move to Bottom"), QueueMoveTag.bottom),
        ]
        for (title, tag) in queueSpecs {
            let item = queueMenu.addItem(withTitle: title, action: #selector(queueMoveSelected(_:)), keyEquivalent: "")
            item.tag = tag
            item.target = self
        }
        queueItem.submenu = queueMenu

        // Priority submenu.
        let priorityItem = menu.addItem(withTitle: String(localized: "Priority"), action: nil, keyEquivalent: "")
        let priorityMenu = NSMenu(title: Self.torrentPriorityMenuTitle)
        priorityMenu.delegate = self
        for priority in [BandwidthPriority.high, .normal, .low] {
            let item = priorityMenu.addItem(withTitle: priority.localizedName, action: #selector(setPrioritySelected(_:)), keyEquivalent: "")
            item.tag = priority.rawValue
            item.target = self
        }
        priorityItem.submenu = priorityMenu

        menu.addItem(withTitle: String(localized: "Bandwidth Group…"), action: #selector(assignBandwidthGroupSelected(_:)), keyEquivalent: "")
        Self.addLabelMenuItems(to: menu)

        menu.addItem(.separator())
        menu.addItem(withTitle: String(localized: "Reveal in Finder"), action: #selector(revealInFinderSelected(_:)), keyEquivalent: "r")
            .keyEquivalentModifierMask = [.command, .shift]
        menu.addItem(withTitle: String(localized: "Open"), action: #selector(openSelected(_:)), keyEquivalent: "\r")
            .keyEquivalentModifierMask = [.command]
        menu.addItem(.separator())
        menu.addItem(withTitle: String(localized: "Copy Name"), action: #selector(copyNameSelected(_:)), keyEquivalent: "c")
            .keyEquivalentModifierMask = [.command]
        menu.addItem(withTitle: String(localized: "Copy Remote Path"), action: #selector(copyRemotePathSelected(_:)), keyEquivalent: "c")
            .keyEquivalentModifierMask = [.command, .shift]
        menu.addItem(withTitle: String(localized: "Copy Magnet Link"), action: #selector(copyMagnetLinkSelected(_:)), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: String(localized: "Rename…"), action: #selector(renameSelected(_:)), keyEquivalent: "\r")
            .keyEquivalentModifierMask = []
        menu.addItem(withTitle: String(localized: "Move…"), action: #selector(moveSelected(_:)), keyEquivalent: "m")
            .keyEquivalentModifierMask = [.command, .shift]
        menu.addItem(.separator())
        // "Remove Torrent" — no confirmation needed (reversible: just removes from daemon).
        let removeItem = menu.addItem(withTitle: String(localized: "Remove Torrent"), action: #selector(removeTorrentDirectly(_:)), keyEquivalent: "")
        removeItem.target = self

        // Deleting data always requires confirmation.
        let removeDataItem = menu.addItem(withTitle: String(localized: "Remove Torrent + Data…"), action: #selector(removeTorrentWithDataConfirm(_:)), keyEquivalent: "")
        removeDataItem.target = self

        for item in menu.items where item.action != nil && item.target == nil { item.target = self }
        return menu
    }

    func menuWillOpen(_ menu: NSMenu) {
        guard menu === tableView.menu,
              let removeData = menu.items.first(where: { $0.action == #selector(removeTorrentWithDataConfirm(_:)) }) else { return }
        // Polls can reorder rows while the menu is up.
        removeData.representedObject = try? captureTorrentRemoval(selectionForAction())
    }

    /// Tags used to carry the queue direction through a single menu selector.
    private enum QueueMoveTag {
        static let top = 0, up = 1, down = 2, bottom = 3
    }

    @objc private func openServerSettings(_ sender: Any?) {
        onServerSettings?()
    }

    // MARK: - Enablement

    func validateToolbarItem(_ item: NSToolbarItem) -> Bool {
        validate(action: item.action)
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(addLabelSelected(_:)) || menuItem.action == #selector(removeLabelSelected(_:)) {
            return canEditLabels(from: menuItem)
        }
        if menuItem.action == #selector(copyFilePaths(_:)) {
            let count = targetedFilePaths().count
            menuItem.title = count > 1 ? String(localized: "Copy File Paths") : String(localized: "Copy File Path")
            return count > 0
        }
        // Reflect the active search mode as a checkmark in the search-field menu.
        if menuItem.action == #selector(searchModeChanged(_:)) {
            menuItem.state = (menuItem.tag == searchMode.rawValue) ? .on : .off
            return true
        }
        return validate(action: menuItem.action)
    }

    private func validate(action: Selector?) -> Bool {
        if action == #selector(serverMenuChanged(_:)) { return true }
        // Always available: an offline server opens on Settings' "Can't reach" state.
        if action == #selector(openServerSettings(_:)) { return true }
        // The search field is always enabled, regardless of row selection.
        if action == #selector(searchChanged(_:)) { return true }
        // Adding is always available (independent of the row selection).
        if action == #selector(addFile(_:)) || action == #selector(addLink(_:)) { return true }
        // Files-tab Reveal/Open: enabled only when a mapping resolves the
        // targeted node's remote path (a folder resolves to its directory).
        if action == #selector(revealFileInFinder(_:)) || action == #selector(openFile(_:)) {
            guard let remote = targetedNodeRemotePath() else { return false }
            return refresh.activeServerConfig.hasPathMapping(forRemotePath: remote)
        }
        // Files-tab Rename: enabled only when a single node is targeted
        // (`torrent-rename-path` renames folders too).
        if action == #selector(renameFile(_:)) {
            return targetedSingleNode() != nil
        }
        let selection = selectionForAction()
        guard !selection.isEmpty else { return false }
        switch action {
        case #selector(revealInFinderSelected(_:)), #selector(openSelected(_:)):
            // Enabled only when a mapping resolves the torrent's remote path.
            guard let t = selection.first else { return false }
            return refresh.activeServerConfig.hasPathMapping(forRemotePath: remotePath(for: t))
        case #selector(startSelected(_:)):
            return selection.contains { !$0.status.isActive }
        case #selector(stopSelected(_:)):
            return selection.contains { $0.status.isActive }
        case #selector(forceStartSelected(_:)):
            return true
        case #selector(renameSelected(_:)):
            return selection.count == 1
        case #selector(removeSelected(_:)), #selector(removeTorrentWithDataConfirm(_:)):
            return activeTorrentListClient != nil && removalHost != nil && window?.attachedSheet == nil
        case #selector(verifySelected(_:)), #selector(reannounceSelected(_:)), #selector(removeTorrentDirectly(_:)),
             #selector(queueMoveSelected(_:)), #selector(setPrioritySelected(_:)):
            return true
        default:
            return true
        }
    }

    /// The torrents an action targets — the right-clicked row if it isn't part of
    /// the current selection, otherwise the full selection.
    func selectionForAction() -> [Torrent] {
        let clicked = clickedTorrent()
        let selected = selectedTorrents
        if let clicked, !selected.contains(where: { $0.id == clicked.id }) {
            return [clicked]
        }
        return selected
    }

    // MARK: - Actions

    /// Runs a simple "batch of selected torrent ids" RPC action, skipping it
    /// entirely when there's nothing selected.
    private func performOnSelection(_ operation: @escaping (TransmissionClient, [Int]) async throws -> Void) {
        let ids = selectionForAction().map(\.id)
        guard !ids.isEmpty else { return }
        runRPC { try await operation($0, ids) }
    }

    @objc func startSelected(_ sender: Any?) {
        performOnSelection { try await $0.start(ids: $1) }
    }

    @objc func stopSelected(_ sender: Any?) {
        performOnSelection { try await $0.stop(ids: $1) }
    }

    var canChangeAllTorrents: Bool {
        !isChangingAllTorrents && !isEditingLabels && activeTorrentListClient != nil
            && window?.isVisible == true && window?.isMiniaturized == false && window?.attachedSheet == nil
            && allTorrentHashes != nil
    }

    /// The confirmed scope uses the unfiltered list and stable daemon hashes.
    private var allTorrentHashes: [String]? {
        let hashes = torrents.map(\.hashString)
        guard !hashes.isEmpty, hashes.allSatisfy({ !$0.isEmpty }), Set(hashes).count == hashes.count else { return nil }
        return hashes
    }

    func confirmChangingAllTorrents(_ command: TransmissionClient.TorrentRunCommand) {
        guard canChangeAllTorrents, let client = activeTorrentListClient,
              let window, let hashes = allTorrentHashes else { return }
        let profileID = refresh.activeServerConfig.id
        let serverName = refresh.currentServerName
        let windowRevision = mainWindowRevision
        let starting = command == .start
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = starting ? String(localized: "Start all torrents?") : String(localized: "Stop all torrents?")
        alert.informativeText = hashes.count == 1
            ? String(localized: "This applies to the only torrent on “\(serverName)”, even if a filter hides it.")
            : String(localized: "This applies to all \(hashes.count) torrents on “\(serverName)”, including any hidden by filters.")
        let confirm = alert.addButton(withTitle: starting ? String(localized: "Start All") : String(localized: "Stop All"))
        confirm.setAccessibilityIdentifier("server-bulk-confirm")
        confirm.keyEquivalent = ""
        let cancel = alert.addButton(withTitle: String(localized: "Cancel"))
        cancel.setAccessibilityIdentifier("server-bulk-cancel")
        cancel.keyEquivalent = "\u{1b}"
        alert.window.defaultButtonCell = nil
        alert.window.initialFirstResponder = cancel

        isChangingAllTorrents = true
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self else { return }
            guard response == .alertFirstButtonReturn else {
                isChangingAllTorrents = false
                return
            }
            Task { @MainActor in
                defer { self.isChangingAllTorrents = false }
                guard self.mainWindowRevision == windowRevision else { return }
                guard self.activeTorrentListClient === client, self.refresh.activeServerConfig.id == profileID else {
                    self.showToast(String(localized: "The active server changed. Choose the intended server and try again."))
                    return
                }
                do {
                    try await client.changeTorrentRunState(command, hashes: hashes)
                    if self.activeTorrentListClient === client { self.refresh.refreshNow() }
                } catch {
                    if self.activeTorrentListClient === client, self.mainWindowRevision == windowRevision {
                        self.showError(error)
                    }
                }
            }
        }
    }

    @objc func forceStartSelected(_ sender: Any?) {
        performOnSelection { try await $0.startNow(ids: $1) }
    }

    @objc func renameSelected(_ sender: Any?) {
        guard let t = selectionForAction().first else { return }
        promptText(title: String(localized: "Rename Torrent"),
                   message: String(localized: "New name for “\(t.name)”:"),
                   defaultValue: t.name) { [weak self] newName in
            guard let newName, newName != t.name, !newName.isEmpty else { return }
            self?.runRPC { try await $0.rename(id: t.id, path: t.name, name: newName) }
        }
    }

    @objc func moveSelected(_ sender: Any?) {
        let targets = selectionForAction()
        guard !targets.isEmpty else { return }
        let message = targets.count == 1
            ? String(localized: "New location on the server for “\(targets[0].name)”:")
            : String(localized: "New location on the server for \(targets.count) torrents:")
        promptLocation(
            title: String(localized: "Set Torrent Location"),
            message: message,
            defaultValue: targets[0].downloadDir
        ) { [weak self] location, moveData in
            guard let self else { return }
            guard let location, !location.isEmpty else { return }
            recordMoveDir(location)
            let ids = targets.map(\.id)
            runRPC { try await $0.setLocation(ids: ids, location: location, move: moveData) }
        }
    }

    @objc func verifySelected(_ sender: Any?) {
        performOnSelection { try await $0.verify(ids: $1) }
    }

    @objc func reannounceSelected(_ sender: Any?) {
        performOnSelection { try await $0.reannounce(ids: $1) }
    }

    @objc func queueMoveSelected(_ sender: NSMenuItem) {
        let ids = selectionForAction().map(\.id)
        guard !ids.isEmpty else { return }
        let move: TransmissionClient.QueueMove
        switch sender.tag {
        case QueueMoveTag.top: move = .top
        case QueueMoveTag.up: move = .up
        case QueueMoveTag.down: move = .down
        default: move = .bottom
        }
        runRPC { try await $0.queueMove(ids: ids, to: move) }
    }

    @objc func setPrioritySelected(_ sender: NSMenuItem) {
        let ids = selectionForAction().map(\.id)
        guard !ids.isEmpty, let priority = BandwidthPriority(rawValue: sender.tag) else { return }
        runRPC { try await $0.setBandwidthPriority(ids: ids, priority: priority) }
    }

    @objc func removeSelected(_ sender: Any?) {
        runConfirmedRemoval(allowKeepingFiles: true)
    }

    /// Context-menu "Remove Torrent" — no confirmation (removing from the daemon is reversible via re-add).
    @objc func removeTorrentDirectly(_ sender: Any?) {
        let ids = selectionForAction().map(\.id)
        guard !ids.isEmpty else { return }
        runRPC { try await $0.remove(ids: ids, deleteLocalData: false) }
    }

    /// Context-menu "Remove Torrent + Data…" — one destructive-action confirmation, then deletes files.
    @objc func removeTorrentWithDataConfirm(_ sender: Any?) {
        if let item = sender as? NSMenuItem, let menu = item.menu, menu === tableView.menu {
            guard let target = item.representedObject as? TorrentRemovalTarget else { return }
            runConfirmedRemoval(allowKeepingFiles: false, target: target)
        } else {
            runConfirmedRemoval(allowKeepingFiles: false)
        }
    }

    struct TorrentRemovalTarget: Sendable {
        fileprivate struct Identity: Hashable, Sendable {
            let id: Int
            let hash: String

            init(_ torrent: Torrent) {
                id = torrent.id
                hash = torrent.hashString
            }
        }

        fileprivate let client: TransmissionClient
        fileprivate let profileID: UUID
        fileprivate let windowRevision: UUID
        fileprivate let torrents: [Identity]
        fileprivate let firstName: String
    }

    private enum TorrentRemovalError: LocalizedError {
        case confirmationUnavailable, serverUnavailable, serverChanged, torrentsChanged

        var errorDescription: String? {
            switch self {
            case .confirmationUnavailable: String(localized: "Open the main window and close any sheet before removing torrent files.")
            case .serverUnavailable: String(localized: "Not connected to a Transmission server.")
            case .serverChanged: String(localized: "The active server changed. Choose the intended server and try again.")
            case .torrentsChanged: String(localized: "The torrents to remove changed. Select the torrents and try again.")
            }
        }
    }

    private var removalHost: NSWindow? {
        guard let window, window.isVisible, !window.isMiniaturized, !NSApp.isHidden, NSApp.modalWindow == nil else { return nil }
        return window
    }

    func captureTorrentRemoval(_ selection: [Torrent]) throws -> TorrentRemovalTarget {
        guard let window = removalHost, window.attachedSheet == nil else { throw TorrentRemovalError.confirmationUnavailable }
        guard let client = activeTorrentListClient else { throw TorrentRemovalError.serverUnavailable }
        let hashes = selection.map(\.hashString)
        guard let first = selection.first, hashes.allSatisfy(TransmissionClient.isValidRemovalHash),
              Set(hashes).count == hashes.count else {
            throw TorrentRemovalError.torrentsChanged
        }
        return .init(client: client, profileID: refresh.activeServerConfig.id, windowRevision: mainWindowRevision,
                     torrents: selection.map(TorrentRemovalTarget.Identity.init), firstName: first.name)
    }

    private func checkRemovalTarget(_ target: TorrentRemovalTarget) throws {
        guard removalHost != nil, mainWindowRevision == target.windowRevision else {
            throw TorrentRemovalError.confirmationUnavailable
        }
        guard activeTorrentListClient === target.client, refresh.activeServerConfig.id == target.profileID else {
            throw TorrentRemovalError.serverChanged
        }
        guard Set(target.torrents).isSubset(of: Set(torrents.map(TorrentRemovalTarget.Identity.init))) else {
            throw TorrentRemovalError.torrentsChanged
        }
    }

    private func runConfirmedRemoval(allowKeepingFiles: Bool, target: TorrentRemovalTarget? = nil) {
        guard target != nil || !selectedTorrents.isEmpty else { return }
        let captured: TorrentRemovalTarget
        do {
            captured = try target ?? captureTorrentRemoval(selectedTorrents)
        } catch {
            showToast(error.localizedDescription)
            return
        }
        Task { [weak self] in
            guard let self else { return }
            do {
                try await confirmRemovingTorrents(captured, allowKeepingFiles: allowKeepingFiles)
            } catch is CancellationError {
                return
            } catch let error as TorrentRemovalError {
                showToast(error.localizedDescription)
            } catch {
                if activeTorrentListClient === captured.client, mainWindowRevision == captured.windowRevision {
                    showError(error)
                }
            }
        }
    }

    func confirmRemovingTorrents(_ target: TorrentRemovalTarget, allowKeepingFiles: Bool = false) async throws {
        try checkRemovalTarget(target)
        guard let window = removalHost, window.attachedSheet == nil else { throw TorrentRemovalError.confirmationUnavailable }
        let alert = NSAlert()
        alert.alertStyle = .warning
        let name = target.firstName
        let count = target.torrents.count
        if allowKeepingFiles {
            alert.messageText = count == 1 ? String(localized: "Remove “\(name)”?") : String(localized: "Remove \(count) torrents?")
            alert.informativeText = String(localized: "This removes the torrent from Transmission. Choose “Remove + Data” to also delete the downloaded files from the server — this cannot be undone.")
            let keep = alert.addButton(withTitle: String(localized: "Remove"))
            keep.keyEquivalent = ""
            keep.setAccessibilityIdentifier("torrent-remove-keep-data")
        } else {
            alert.messageText = count == 1
                ? String(localized: "Remove “\(name)” and delete its files?")
                : String(localized: "Remove \(count) torrents and delete their files?")
            alert.informativeText = String(localized: "Downloaded files will be permanently deleted from the server.")
        }
        let delete = alert.addButton(withTitle: allowKeepingFiles ? String(localized: "Remove + Data") : String(localized: "Delete Files"))
        delete.hasDestructiveAction = true
        delete.keyEquivalent = ""
        delete.setAccessibilityIdentifier("torrent-remove-delete-files")
        let cancel = alert.addButton(withTitle: String(localized: "Cancel"))
        cancel.keyEquivalent = "\u{1b}"
        cancel.setAccessibilityIdentifier("torrent-remove-cancel")
        alert.window.defaultButtonCell = nil
        alert.window.initialFirstResponder = cancel
        if !TestIsolation.isActive, !window.isKeyWindow {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate()
        }
        let response = await withCheckedContinuation { continuation in
            alert.beginSheetModal(for: window) { continuation.resume(returning: $0) }
        }
        let deleteData = response == (allowKeepingFiles ? .alertSecondButtonReturn : .alertFirstButtonReturn)
        guard deleteData || (allowKeepingFiles && response == .alertFirstButtonReturn) else { throw CancellationError() }
        try Task.checkCancellation()
        try await target.client.remove(hashes: target.torrents.map(\.hash), deleteLocalData: deleteData) { [weak self] in
            guard let self else { throw TorrentRemovalError.confirmationUnavailable }
            try checkRemovalTarget(target)
        }
        if activeTorrentListClient === target.client { refresh.refreshNow() }
    }

    // MARK: - Reveal / Open (remote→local path mapping)

    /// Standard ⌘C. Shares the `copy:` selector with `NSText.copy(_:)`, so when the
    /// torrent table is first responder this copies the selected names; when a text
    /// field is first responder the field's own `copy:` wins via the responder chain.
    @objc func copy(_ sender: Any?) { copySelectedNames() }

    /// Labeled "Copy Name" menu item. A dedicated selector (not `copy:`) so it never
    /// duplicates the standard Copy's ⌘C and is auto-disabled in text-field contexts.
    @objc func copyNameSelected(_ sender: Any?) { copySelectedNames() }

    @objc func copyRemotePathSelected(_ sender: Any?) {
        let paths = selectionForAction().map { remotePath(for: $0) }
        guard !paths.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(paths.joined(separator: "\n"), forType: .string)
    }

    @objc func copyMagnetLinkSelected(_ sender: Any?) {
        let links = selectionForAction().map(\.magnetLink)
        guard !links.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(links.joined(separator: "\n"), forType: .string)
        showToast(links.count == 1 ? String(localized: "Copied Magnet Link") : String(localized: "Copied \(links.count) Magnet Links"))
    }

    /// Copy the selected torrents' names, one per line in display order.
    private func copySelectedNames() {
        let names = selectionForAction().map(\.name)
        guard !names.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(names.joined(separator: "\n"), forType: .string)
    }

    @objc func revealInFinderSelected(_ sender: Any?) {
        guard let t = selectionForAction().first else { return }
        revealOrOpen(remotePath: remotePath(for: t), open: false)
    }

    @objc func openSelected(_ sender: Any?) {
        guard let t = selectionForAction().first else { return }
        revealOrOpen(remotePath: remotePath(for: t), open: true)
    }

    /// A torrent's remote path: its (normalized) download dir plus the top-level
    /// file/folder name the daemon reports.
    func remotePath(for t: Torrent) -> String {
        t.remotePath()
    }

    /// Translate `remotePath` to a local one via the active server's mappings, then
    /// reveal it in Finder or open it. If a mapping applies but the file isn't
    /// present locally (not mounted/synced), show a non-modal toast instead.
    /// Callers should only invoke this when a mapping exists (the menu items are
    /// disabled otherwise).
    func revealOrOpen(remotePath: String, open: Bool, warnIfUnmapped: Bool = false) {
        switch refresh.activeServerConfig.resolveLocalPath(forRemotePath: remotePath) {
        case .unmapped:
            // Double-click (warnIfUnmapped) gets the same "not available" toast the
            // context-menu Open shows; the menu items themselves stay disabled when
            // unmapped, so they pass warnIfUnmapped = false and just no-op.
            if warnIfUnmapped { showToast(String(localized: "Not available locally: \(remotePath)")) }
        case .notFound(let local):
            showToast(String(localized: "Not available locally: \(local)"))
        case .notMounted(let shareURL):
            showToast(String(localized: "Share not currently mounted: \(shareURL)"), actionTitle: String(localized: "Open Share")) {
                if let url = URL(string: shareURL) {
                    NSWorkspace.shared.open(url)
                }
            }
        case .available(let local):
            let url = URL(fileURLWithPath: local)
            if open {
                NSWorkspace.shared.open(url)
            } else {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
        }
    }

    // MARK: - Helpers

    func clickedTorrent() -> Torrent? {
        torrentAt(row: tableView.clickedRow)
    }

    @objc func assignBandwidthGroupSelected(_ sender: Any?) {
        let hashes = selectionForAction().map(\.hashString)
        guard !hashes.isEmpty, let client = refresh.activeClient, let window, window.attachedSheet == nil else { return }
        let serverName = refresh.activeServerConfig.name
        Task { @MainActor [self] in
            do {
                guard try await client.fetchServerOptions().supportsGroups else {
                    throw ServerOptionsError(message: String(localized: "Bandwidth groups require Transmission 4.0 or later."))
                }
                let groups = try await client.fetchBandwidthGroups().sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
                let baseline = try await client.fetchTorrentGroups(hashes: hashes)
                guard Set(baseline.map(\.hashString)) == Set(hashes) else {
                    throw ServerOptionsError(message: String(localized: "Some selected torrents are no longer available."))
                }
                guard window.attachedSheet == nil else { return }
                let alert = NSAlert()
                alert.messageText = String(localized: "Assign Bandwidth Group")
                alert.informativeText = String(localized: "Apply to \(hashes.count) selected torrent(s) on \(serverName). Manage group limits in Server Settings → Speed.")
                alert.addButton(withTitle: String(localized: "Apply"))
                alert.addButton(withTitle: String(localized: "Cancel"))
                let popup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 350, height: 28))
                popup.addItem(withTitle: String(localized: "None (session limits only)"))
                popup.addItems(withTitles: groups.map(\.name))
                let current = Set(baseline.map(\.group))
                var names = [""] + groups.map(\.name)
                if current.count == 1, let name = current.first, let index = names.firstIndex(of: name) { popup.selectItem(at: index) }
                else {
                    popup.addItem(withTitle: String(localized: "Mixed or unavailable — choose a group"))
                    names.append("__unchanged__")
                    popup.selectItem(at: names.count - 1)
                }
                popup.setAccessibilityLabel(String(localized: "Bandwidth group for selected torrents"))
                alert.accessoryView = popup
                let choices = names
                alert.beginSheetModal(for: window) { [weak self] response in
                    guard response == .alertFirstButtonReturn, choices.indices.contains(popup.indexOfSelectedItem),
                          popup.indexOfSelectedItem < groups.count + 1 else { return }
                    let chosen = choices[popup.indexOfSelectedItem]
                    Task { @MainActor in
                        do {
                            try await client.assignBandwidthGroup(chosen, baseline: baseline)
                            if self?.refresh.activeClient === client { self?.refresh.refreshNow() }
                        } catch { self?.showError(error) }
                    }
                }
            } catch { showError(error) }
        }
    }

    /// Runs an RPC call against the live client, then refreshes. Errors surface
    /// as an alert.
    private func runRPC(_ body: @escaping (TransmissionClient) async throws -> Void) {
        guard let client = refresh.activeClient else { return }
        Task { @MainActor in
            do {
                try await body(client)
                refresh.refreshNow()
            } catch {
                showError(error)
            }
        }
    }

    private func recordMoveDir(_ dir: String) {
        RecentFolders.record(dir)
    }

    private func promptLocation(title: String, message: String, defaultValue: String,
                                completion: @escaping (String?, Bool) -> Void) {
        guard let window else { return }

        // Same shared history the Add-torrent sheet reads/writes.
        let allDirs = RecentFolders.candidates(extra: torrents.map(\.normalizedDownloadDir))

        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: String(localized: "OK"))
        alert.addButton(withTitle: String(localized: "Cancel"))

        let combo = NSComboBox()
        combo.stringValue = defaultValue
        combo.lineBreakMode = .byTruncatingHead
        combo.addItems(withObjectValues: allDirs)
        combo.completes = true
        combo.numberOfVisibleItems = 10
        combo.translatesAutoresizingMaskIntoConstraints = false

        let width: CGFloat = 350

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false

        let hasPathMappings = !refresh.activeServerConfig.pathMappings.isEmpty
        if hasPathMappings {
            let browse = NSButton(title: String(localized: "Browse…"), target: self, action: #selector(browseForRemoteLocation(_:)))
            browse.bezelStyle = .rounded
            pendingMoveCombo = combo

            let row = NSStackView(views: [combo, browse])
            row.orientation = .horizontal
            row.spacing = 10
            combo.widthAnchor.constraint(equalToConstant: 250).isActive = true
            stack.addArrangedSubview(row)
        } else {
            combo.widthAnchor.constraint(equalToConstant: width).isActive = true
            stack.addArrangedSubview(combo)
        }

        let moveCheck = NSButton(checkboxWithTitle: String(localized: "Move data to new location"), target: nil, action: nil)
        moveCheck.state = .on
        stack.addArrangedSubview(moveCheck)

        let explanation = NSTextField(wrappingLabelWithString:
            String(localized: "Unchecking only updates Transmission’s records — the data must already exist at the new path."))
        explanation.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        explanation.textColor = .secondaryLabelColor
        explanation.isSelectable = false
        explanation.widthAnchor.constraint(equalToConstant: width).isActive = true
        stack.addArrangedSubview(explanation)

        let container = NSView()
        container.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            stack.topAnchor.constraint(equalTo: container.topAnchor),
            stack.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        container.translatesAutoresizingMaskIntoConstraints = false
        container.widthAnchor.constraint(equalToConstant: width).isActive = true
        container.layoutSubtreeIfNeeded()
        container.frame = NSRect(x: 0, y: 0, width: width, height: stack.fittingSize.height)

        alert.accessoryView = container
        alert.window.initialFirstResponder = combo

        alert.beginSheetModal(for: window) { [weak self] response in
            combo.validateEditing()
            self?.pendingMoveCombo = nil
            let moveData = moveCheck.state == .on
            completion(response == .alertFirstButtonReturn ? combo.stringValue : nil, moveData)
        }
    }

    /// Move dialog's "Browse…" button: pick a local folder and reverse-map it
    /// to a remote path via the active server's path mappings, filling the
    /// combo box the same way typing would.
    @objc private func browseForRemoteLocation(_ sender: NSButton) {
        guard let combo = pendingMoveCombo, let sheetWindow = sender.window else { return }

        let config = refresh.activeServerConfig
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = String(localized: "Choose")
        panel.message = String(localized: "Choose the local folder that maps to the torrent's remote location.")

        if let mappedLocal = config.mapRemoteToLocal(combo.stringValue),
           FileManager.default.fileExists(atPath: mappedLocal) {
            panel.directoryURL = URL(fileURLWithPath: mappedLocal)
        } else if let firstLocal = config.pathMappings.first?.local,
                  FileManager.default.fileExists(atPath: firstLocal) {
            panel.directoryURL = URL(fileURLWithPath: firstLocal)
        }

        panel.beginSheetModal(for: sheetWindow) { response in
            guard response == .OK, let url = panel.url else { return }
            if let remote = config.mapLocalToRemote(url.path) {
                combo.stringValue = remote
            } else {
                let error = NSAlert()
                error.messageText = String(localized: "Unable to Map Folder")
                error.informativeText = String(localized: "Unable to map this folder to a remote path. Check Path Mappings for this server in Settings.")
                error.addButton(withTitle: String(localized: "OK"))
                error.beginSheetModal(for: sheetWindow) { _ in
                    sheetWindow.makeFirstResponder(combo)
                }
            }
        }
    }

    /// A modal text-entry sheet. Calls `completion` with the entered string, or
    /// nil if cancelled.
    func promptText(title: String, message: String, defaultValue: String,
                            completion: @escaping (String?) -> Void) {
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: String(localized: "OK"))
        alert.addButton(withTitle: String(localized: "Cancel"))

        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        field.stringValue = defaultValue
        field.lineBreakMode = .byTruncatingHead
        alert.accessoryView = field
        alert.window.initialFirstResponder = field

        alert.beginSheetModal(for: window) { response in
            completion(response == .alertFirstButtonReturn ? field.stringValue : nil)
        }
    }
}
