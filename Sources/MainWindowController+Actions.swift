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
        case Self.torrentPriorityMenuTitle: present = Set(selectionForAction(menu.items.first).map(\.bandwidthPriorityRaw))
        case Self.filePriorityMenuTitle: present = Set(targetedFilePriorities(menu.items.first).map(\.rawValue))
        default: return
        }
        for item in menu.items { item.state = present.contains(item.tag) ? .on : .off }
    }

    func rowContextMenu() -> NSMenu {
        let menu = NSMenu()
        menu.delegate = self   // pins the clicked rows as the menu opens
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
            let item = priorityMenu.addItem(withTitle: priority.displayName, action: #selector(setPrioritySelected(_:)), keyEquivalent: "")
            item.tag = priority.rawValue
            item.target = self
        }
        priorityItem.submenu = priorityMenu

        menu.addItem(withTitle: String(localized: "Bandwidth Group…"), action: #selector(assignBandwidthGroupSelected(_:)), keyEquivalent: "")
        menu.addItem(withTitle: String(localized: "Add Label…"), action: #selector(addLabelSelected(_:)), keyEquivalent: "")
        menu.addItem(withTitle: String(localized: "Remove Label…"), action: #selector(removeLabelSelected(_:)), keyEquivalent: "")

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

        // "Remove + Data" — confirmation by default; Option skips it.
        let removeDataItem = menu.addItem(withTitle: String(localized: "Remove Torrent + Data…"), action: #selector(removeTorrentWithDataConfirm(_:)), keyEquivalent: "")
        removeDataItem.target = self
        let removeDataAlt = menu.addItem(withTitle: String(localized: "Remove + Data Without Confirmation"), action: #selector(removeTorrentWithDataDirectly(_:)), keyEquivalent: "")
        removeDataAlt.target = self
        removeDataAlt.isAlternate = true
        removeDataAlt.keyEquivalentModifierMask = .option

        for item in menu.items where item.action != nil && item.target == nil { item.target = self }
        return menu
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
        // Reflect the active search mode as a checkmark in the search-field menu.
        if menuItem.action == #selector(searchModeChanged(_:)) {
            menuItem.state = (menuItem.tag == searchMode.rawValue) ? .on : .off
            return true
        }
        if menuItem.action == #selector(addLabelSelected(_:)) || menuItem.action == #selector(removeLabelSelected(_:)) {
            menuItem.isHidden = !labelsAvailable   // only on a daemon that has labels
        }
        return validate(action: menuItem.action, sender: menuItem)
    }

    private func validate(action: Selector?, sender: Any? = nil) -> Bool {
        if action == #selector(serverMenuChanged(_:)) { return true }
        // Always available: an offline server opens on Settings' "Can't reach" state.
        if action == #selector(openServerSettings(_:)) { return true }
        // The search field is always enabled, regardless of row selection.
        if action == #selector(searchChanged(_:)) { return true }
        // The column header menu acts on the table, not on selected torrents.
        if action == #selector(toggleColumn(_:)) || action == #selector(autoSizeColumns(_:)) { return true }
        // Adding is always available (independent of the row selection).
        if action == #selector(addFile(_:)) || action == #selector(addLink(_:)) { return true }
        // Files-tab Reveal/Open: enabled only when a mapping resolves the
        // targeted node's remote path (a folder resolves to its directory).
        if action == #selector(revealFileInFinder(_:)) || action == #selector(openFile(_:)) {
            guard let remote = targetedNodeRemotePath(sender) else { return false }
            return refresh.activeServerConfig.hasPathMapping(forRemotePath: remote)
        }
        if action == #selector(copyFilePaths(_:)) { return canCopyFilePaths(sender) }
        // Files-tab Rename: enabled only when a single node is targeted
        // (`torrent-rename-path` renames folders too).
        if action == #selector(renameFile(_:)) {
            return targetedSingleNode(sender) != nil && selectedTorrents.first?.isIdentified == true
        }
        let selection = selectionForAction(sender)
        guard !selection.isEmpty else { return false }
        let identified = selection.allSatisfy(\.isIdentified)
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
            return identified && selection.count == 1
        case #selector(moveSelected(_:)), #selector(copyMagnetLinkSelected(_:)),
             #selector(assignBandwidthGroupSelected(_:)):
            return identified
        case #selector(addLabelSelected(_:)), #selector(removeLabelSelected(_:)):
            return identified && labelsAvailable
        case #selector(verifySelected(_:)), #selector(reannounceSelected(_:)),
             #selector(queueMoveSelected(_:)), #selector(setPrioritySelected(_:)):
            return true
        case #selector(removeSelected(_:)),
             #selector(removeTorrentDirectly(_:)),
             #selector(removeTorrentWithDataConfirm(_:)),
             #selector(removeTorrentWithDataDirectly(_:)):
            return identified && window?.attachedSheet == nil
        default:
            return true
        }
    }

    /// What was targeted when the row menu opened, kept on each of its items: polls can
    /// reorder rows under an open menu, so `clickedRow` may name another torrent by then.
    private struct PinnedRows {
        let server: ServerConfig
        let hashes: Set<String>
        /// Rows whose hash wasn't in yet (see `TorrentRef`).
        let ids: Set<Int>
    }

    /// A torrent named by hash, or by id when the first list, which has no hashes,
    /// was still showing.
    struct TorrentRef {
        let id: Int
        let hash: String

        init(_ torrent: Torrent) {
            id = torrent.id
            hash = torrent.hashString
        }

        func matches(_ torrent: Torrent) -> Bool {
            hash.isEmpty ? torrent.id == id : torrent.hashString == hash
        }
    }

    func pinRows(in menu: NSMenu) {
        let rows = selectionForAction()
        pin(PinnedRows(server: refresh.activeServerConfig,
                       hashes: Set(rows.filter(\.isIdentified).map(\.hashString)),
                       ids: Set(rows.filter { !$0.isIdentified }.map(\.id))), to: menu)
    }

    /// Stamp `target` on every item, submenus included.
    func pin(_ target: Any?, to menu: NSMenu) {
        for item in menu.items {
            item.representedObject = target
            if let submenu = item.submenu { pin(target, to: submenu) }
        }
    }

    /// The torrents an action targets — the right-clicked row if it isn't part of
    /// the current selection, otherwise the full selection. A row-menu `sender` names
    /// what was targeted when its menu opened.
    func selectionForAction(_ sender: Any? = nil) -> [Torrent] {
        if let rows = (sender as? NSMenuItem)?.representedObject as? PinnedRows {
            guard !refresh.activeServerConfig.requiresReconnect(from: rows.server) else { return [] }
            return displayed.filter { rows.hashes.contains($0.hashString) || rows.ids.contains($0.id) }
        }
        let clicked = clickedTorrent()
        let selected = selectedTorrents
        if let clicked, !selected.contains(where: { $0.id == clicked.id }) {
            return [clicked]
        }
        return selected
    }

    /// `selectionForAction`, for actions that name torrents by hash: nothing until
    /// the poll right after the first list brings the hashes.
    func identifiedSelection(_ sender: Any? = nil) -> [Torrent] {
        let selection = selectionForAction(sender)
        return selection.allSatisfy(\.isIdentified) ? selection : []
    }

    // MARK: - Actions

    /// Runs a simple "batch of selected torrent ids" RPC action, skipping it
    /// entirely when there's nothing selected.
    private func performOnSelection(_ sender: Any?, _ operation: @escaping (TransmissionClient, [Int]) async throws -> Void) {
        let ids = selectionForAction(sender).map(\.id)
        guard !ids.isEmpty else { return }
        runRPC { try await operation($0, ids) }
    }

    @objc func startSelected(_ sender: Any?) {
        performOnSelection(sender) { try await $0.start(ids: $1) }
    }

    @objc func stopSelected(_ sender: Any?) {
        performOnSelection(sender) { try await $0.stop(ids: $1) }
    }

    @objc func forceStartSelected(_ sender: Any?) {
        performOnSelection(sender) { try await $0.startNow(ids: $1) }
    }

    @objc func renameSelected(_ sender: Any?) {
        guard let t = identifiedSelection(sender).first else { return }
        let server = refresh.activeServerConfig
        promptText(title: String(localized: "Rename Torrent"),
                   message: String(localized: "New name for “\(t.name)”:"),
                   defaultValue: t.name, selectNameOnly: !torrentIsFolder(t)) { [weak self] newName in
            guard let newName, newName != t.name, !newName.isEmpty else { return }
            guard let self, isStillActive(server, otherwise: renameOrMoveDropped) else { return }
            runRPC { try await $0.rename(hash: t.hashString, path: t.name, name: newName) }
        }
    }

    /// Whether this is a folder torrent, judged from the Files tab's tree when it
    /// shows this torrent. Unknown counts as not a folder: the selection then
    /// stops at the last dot, which a folder name rarely has.
    private func torrentIsFolder(_ t: Torrent) -> Bool {
        guard filesTorrentId == t.id else { return false }
        return filesTopLevel.contains { $0.isFolder && $0.displayName == t.name }
    }

    @objc func moveSelected(_ sender: Any?) {
        let targets = identifiedSelection(sender)
        guard !targets.isEmpty else { return }
        let server = refresh.activeServerConfig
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
            guard isStillActive(server, otherwise: renameOrMoveDropped) else { return }
            recordMoveDir(location)
            let hashes = targets.map(\.hashString)
            runRPC { try await $0.setLocation(hashes: hashes, location: location, move: moveData) }
        }
    }

    @objc func verifySelected(_ sender: Any?) {
        performOnSelection(sender) { try await $0.verify(ids: $1) }
    }

    @objc func reannounceSelected(_ sender: Any?) {
        performOnSelection(sender) { try await $0.reannounce(ids: $1) }
    }

    @objc func queueMoveSelected(_ sender: NSMenuItem) {
        let ids = selectionForAction(sender).map(\.id)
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
        let ids = selectionForAction(sender).map(\.id)
        guard !ids.isEmpty, let priority = BandwidthPriority(rawValue: sender.tag) else { return }
        runRPC { try await $0.setBandwidthPriority(ids: ids, priority: priority) }
    }

    /// The torrents a removal was asked for. Numeric ids belong to one daemon session, so a
    /// removal names hashes and checks the server is still the one they came from.
    struct RemovalTarget {
        let server: ServerConfig
        let hashes: [String]
        let firstName: String
    }

    private func removalTarget(from sender: Any?) -> RemovalTarget? {
        let torrents = identifiedSelection(sender)
        guard let first = torrents.first else { return nil }
        return RemovalTarget(server: refresh.activeServerConfig,
                             hashes: torrents.map(\.hashString), firstName: first.name)
    }

    private func remove(_ target: RemovalTarget, deleteLocalData: Bool) {
        guard isStillActive(target.server, otherwise: String(localized: "The server changed, so nothing was removed.")) else { return }
        runRPC { try await $0.remove(hashes: target.hashes, deleteLocalData: deleteLocalData) }
    }

    /// Delete key and toolbar: one sheet offering both kinds of removal.
    @objc func removeSelected(_ sender: Any?) {
        guard let target = removalTarget(from: sender), let window, window.attachedSheet == nil else { return }
        let count = target.hashes.count

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = count == 1
            ? String(localized: "Remove “\(target.firstName)”?")
            : String(localized: "Remove \(count) torrents?")
        alert.informativeText = String(localized: "This removes the torrent from Transmission. Choose “Remove + Data” to also delete the downloaded files from the server — this cannot be undone.")
        // Cancel is added first (rightmost, and the default/Return-key button) so a
        // stray Return on this sheet doesn't remove anything.
        alert.addButton(withTitle: String(localized: "Cancel"))
        alert.addButton(withTitle: String(localized: "Remove"))
        alert.addButton(withTitle: String(localized: "Remove + Data")).hasDestructiveAction = true

        alert.beginSheetModal(for: window) { [weak self] response in
            switch response {
            case .alertSecondButtonReturn: self?.remove(target, deleteLocalData: false)
            case .alertThirdButtonReturn: self?.remove(target, deleteLocalData: true)
            default: break   // Cancel
            }
        }
    }

    /// "Remove Torrent" — no confirmation (removing from the daemon is reversible via re-add).
    @objc func removeTorrentDirectly(_ sender: Any?) {
        guard let target = removalTarget(from: sender) else { return }
        remove(target, deleteLocalData: false)
    }

    /// "Remove Torrent + Data…" — one destructive-action confirmation, then deletes files.
    @objc func removeTorrentWithDataConfirm(_ sender: Any?) {
        guard let target = removalTarget(from: sender), let window, window.attachedSheet == nil else { return }
        let count = target.hashes.count
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = count == 1
            ? String(localized: "Delete the downloaded files too?")
            : String(localized: "Delete the downloaded files for \(count) torrents too?")
        alert.informativeText = String(localized: "The data will be permanently deleted from the server.")
        alert.addButton(withTitle: String(localized: "Cancel"))
        alert.addButton(withTitle: String(localized: "Delete Files")).hasDestructiveAction = true
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertSecondButtonReturn else { return }
            self?.remove(target, deleteLocalData: true)
        }
    }

    /// Option-held "Remove + Data Without Confirmation" — skips confirmation entirely.
    @objc func removeTorrentWithDataDirectly(_ sender: Any?) {
        guard let target = removalTarget(from: sender) else { return }
        remove(target, deleteLocalData: true)
    }

    // MARK: - Reveal / Open (remote→local path mapping)

    /// Standard ⌘C. Shares the `copy:` selector with `NSText.copy(_:)`, so when the
    /// torrent table is first responder this copies the selected names; when a text
    /// field is first responder the field's own `copy:` wins via the responder chain.
    @objc func copy(_ sender: Any?) { copySelectedNames(sender) }

    /// Labeled "Copy Name" menu item. A dedicated selector (not `copy:`) so it never
    /// duplicates the standard Copy's ⌘C and is auto-disabled in text-field contexts.
    @objc func copyNameSelected(_ sender: Any?) { copySelectedNames(sender) }

    @objc func copyRemotePathSelected(_ sender: Any?) {
        let paths = selectionForAction(sender).map { remotePath(for: $0) }
        copyLines(paths)
    }

    @objc func copyMagnetLinkSelected(_ sender: Any?) {
        let links = identifiedSelection(sender).map(\.magnetLink)
        guard !links.isEmpty else { return }
        copyLines(links)
        showToast(links.count == 1 ? String(localized: "Copied Magnet Link") : String(localized: "Copied \(links.count) Magnet Links"))
    }

    /// Copy the selected torrents' names, one per line in display order.
    private func copySelectedNames(_ sender: Any?) {
        let names = selectionForAction(sender).map(\.name)
        copyLines(names)
    }

    /// One line each; an empty list leaves the pasteboard alone.
    func copyLines(_ lines: [String], to pasteboard: NSPasteboard = .general) {
        guard !lines.isEmpty else { return }
        pasteboard.clearContents()
        pasteboard.setString(lines.joined(separator: "\n"), forType: .string)
    }

    @objc func revealInFinderSelected(_ sender: Any?) {
        guard let t = selectionForAction(sender).first else { return }
        revealOrOpen(remotePath: remotePath(for: t), open: false)
    }

    @objc func openSelected(_ sender: Any?) {
        guard let t = selectionForAction(sender).first else { return }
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
        let hashes = identifiedSelection(sender).map(\.hashString)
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

    var renameOrMoveDropped: String { String(localized: "The server changed, so nothing was renamed or moved.") }

    /// A sheet can outlive a server switch, so check before acting on what it was opened for.
    /// Compares configs, not clients: the client is also rebuilt after a failed poll.
    func isStillActive(_ server: ServerConfig, otherwise notice: String) -> Bool {
        guard refresh.activeServerConfig.requiresReconnect(from: server) else { return true }
        showToast(notice)
        return false
    }

    /// Runs an RPC call against the live client, then refreshes. Errors surface
    /// as an alert.
    func runRPC(_ body: @escaping (TransmissionClient) async throws -> Void) {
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
    /// nil if cancelled. When `selectNameOnly` is true, the field starts editing
    /// with only the name part selected (the extension is left unselected),
    /// matching Finder's rename behaviour.
    func promptText(title: String, message: String, defaultValue: String,
                    selectNameOnly: Bool = false,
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
        if selectNameOnly {
            // The field editor only exists once the sheet makes the field first
            // responder; selecting after that overrides AppKit's select-all.
            DispatchQueue.main.async {
                field.currentEditor()?.selectedRange =
                    NSRange(location: 0, length: Formatters.renameSelectionLength(defaultValue))
            }
        }

        alert.beginSheetModal(for: window) { response in
            completion(response == .alertFirstButtonReturn ? field.stringValue : nil)
        }
    }
}
