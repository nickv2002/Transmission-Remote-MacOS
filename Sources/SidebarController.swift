import AppKit

/// One of the reorderable top-level sidebar sections. The raw values are the
/// stable identifiers persisted in `UserDefaults` for the user's chosen order.
enum SidebarGroup: String, CaseIterable, Sendable {
    case status, trackers, folders
    /// Only present on a daemon that supports labels; collapsed until opened, because
    /// the poll asks for labels only while it is open.
    case labels
}

/// A source-list sidebar (`NSOutlineView`) that filters torrents by status,
/// trackers, and download folders.
///
/// Status is single-select (highlighted row), while Trackers and Folders are
/// multi-select checkbox facets — checking multiple items within a section
/// matches any of them (OR), and sections combine together (AND). Each row's
/// badge count reflects the other active facets so users can see at a glance
/// what each option matches before toggling it.
@MainActor
final class SidebarController: NSObject {
    /// Identifies a selectable or checkable filter row in the outline.
    enum Item: Equatable, Sendable {
        case status(StatusFilter)
        case tracker(String)
        case folder(String)
        case label(String)
    }

    /// A node in the outline: a non-selectable group header or a filter row.
    final class Node {
        let title: String
        let symbol: String?
        let item: Item?
        /// Set only on top-level group headers; identifies the reorderable section.
        let group: SidebarGroup?
        /// Icon tint; set only on status rows. nil rows use the neutral default.
        let tint: NSColor?
        var count: Int
        /// Checked state for multi-select tracker/folder rows.
        var isChecked: Bool
        /// True on a Trackers/Folders header while at least one child is checked.
        var hasActiveFilter: Bool
        var children: [Node]

        init(title: String, symbol: String? = nil, item: Item? = nil,
             group: SidebarGroup? = nil, tint: NSColor? = nil,
             count: Int = 0, isChecked: Bool = false, hasActiveFilter: Bool = false,
             children: [Node] = []) {
            self.title = title
            self.symbol = symbol
            self.item = item
            self.group = group
            self.tint = tint
            self.count = count
            self.isChecked = isChecked
            self.hasActiveFilter = hasActiveFilter
            self.children = children
        }

        var isGroup: Bool { item == nil }
    }

    let outlineView = NSOutlineView()
    let scrollView = NSScrollView()

    /// Reported whenever the active filter changes (status, trackers, folders,
    /// Clear, programmatic `select`, or pruning a vanished tracker/folder).
    var onFilterChange: ((SidebarFilter) -> Void)?

    private var groups: [Node] = []
    /// The active combined filter, preserved across rebuilds.
    private(set) var selectedFilter: SidebarFilter = .all

    /// The persisted top-level section order.
    private var groupOrder: [SidebarGroup]
    /// True when the connected daemon supports labels; the section exists only then.
    private(set) var showsLabels = false
    /// Sections the user has collapsed. Labels starts (and, once chosen, stays) collapsed.
    private var collapsedGroups: Set<SidebarGroup>
    private static let labelsExpandedKey = "SidebarLabelsExpanded"
    /// Fired when the Labels section is opened or closed, so the poll can start or stop asking.
    var onLabelsExpansionChange: (() -> Void)?
    /// Label data is needed: the section is open, or a label filter is active (it can't match without them).
    var needsLabels: Bool {
        showsLabels && (!collapsedGroups.contains(.labels) || !selectedFilter.labels.isEmpty)
    }
    /// The most recent torrents, retained so filter/order changes rebuild without a poll.
    private var lastTorrents: [Torrent] = []
    /// Distinct tracker hosts, normalized download dirs, and labels in `lastTorrents`.
    private var allTrackerHosts: Set<String> = []
    private var allFolderDirs: Set<String> = []
    private var allLabelNames: Set<String> = []
    /// Structural fingerprint of the last-built outline. When it's unchanged we
    /// update counts and check states in place instead of reloading (preserves scroll + expansion).
    private var currentSignature = ""
    /// True while updating outline selection programmatically, so delegate callbacks don't loop.
    private var isSynchronizingSelection = false
    /// True during structural `reloadData()`, so collapse/expand callbacks are ignored.
    private var isReloading = false

    private static let groupOrderKey = "SidebarGroupOrder"
    private static let dragType =
        NSPasteboard.PasteboardType("com.nickvance.transmission-remote-mac.sidebarGroup")

    override init() {
        groupOrder = Self.loadGroupOrder()
        collapsedGroups = UserDefaults.standard.bool(forKey: Self.labelsExpandedKey) ? [] : [.labels]
        super.init()
        buildOutline()
    }

    private func buildOutline() {
        let column = NSTableColumn(identifier: .init("main"))
        column.resizingMask = .autoresizingMask
        outlineView.addTableColumn(column)
        outlineView.outlineTableColumn = column
        outlineView.headerView = nil
        outlineView.rowSizeStyle = .default
        outlineView.floatsGroupRows = false
        outlineView.indentationPerLevel = 14
        outlineView.autosaveExpandedItems = false
        outlineView.allowsEmptySelection = false
        outlineView.style = .sourceList
        outlineView.dataSource = self
        outlineView.delegate = self
        outlineView.registerForDraggedTypes([Self.dragType])
        outlineView.setDraggingSourceOperationMask(.move, forLocal: true)

        // Right-click "Move Up / Move Down" (and "Clear" when active) on group headers.
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        outlineView.menu = menu

        scrollView.documentView = outlineView
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
    }

    // MARK: - Group order persistence

    private static func loadGroupOrder() -> [SidebarGroup] {
        let fallback: [SidebarGroup] = [.status, .trackers, .folders, .labels]
        guard let raw = UserDefaults.standard.array(forKey: groupOrderKey) as? [String]
        else { return fallback }
        // Parse, dedupe, then append any missing sections so the result always
        // contains every group exactly once even if the stored value is stale.
        var seen = Set<SidebarGroup>()
        var result: [SidebarGroup] = []
        for g in raw.compactMap({ SidebarGroup(rawValue: $0) }) where !seen.contains(g) {
            seen.insert(g); result.append(g)
        }
        for g in fallback where !seen.contains(g) { result.append(g) }
        return result
    }


    /// Show or hide the Labels section as the connected daemon does or doesn't support them.
    func setShowsLabels(_ supported: Bool) {
        guard supported != showsLabels else { return }
        showsLabels = supported
        if !supported, !selectedFilter.labels.isEmpty {
            selectedFilter.labels.removeAll()
            onFilterChange?(selectedFilter)
        }
        currentSignature = ""
        rebuild()
    }

    private func saveGroupOrder() {
        UserDefaults.standard.set(groupOrder.map(\.rawValue), forKey: Self.groupOrderKey)
    }

    // MARK: - Rebuild from the torrent list

    /// Recompute group rows and faceted counts from the current torrents,
    /// preserving expansion state, the active filter, and scroll position.
    func update(with torrents: [Torrent]) {
        lastTorrents = torrents
        rebuild(pruneMissing: true)
    }

    /// Build the section nodes from `lastTorrents` in the persisted order and apply
    /// them to the outline with the least-disruptive update available.
    private func rebuild(pruneMissing: Bool = false) {
        let torrents = lastTorrents

        // Discover every distinct tracker, normalized folder, and label present on the server
        // so rows stay visible even when another active facet drops their count to 0.
        var allTrackers = Set<String>()
        var allFolders = Set<String>()
        for t in torrents {
            if let host = t.trackerHost { allTrackers.insert(host) }
            allFolders.insert(t.normalizedDownloadDir)
        }
        let allLabels = showsLabels ? Set(TorrentLabels.counts(in: torrents).keys) : Set<String>()
        allTrackerHosts = allTrackers
        allFolderDirs = allFolders
        allLabelNames = allLabels

        // Drop any checked trackers/folders/labels that vanished from the server.
        var pruned = false
        if pruneMissing {
            let previous = selectedFilter
            selectedFilter.prune(
                validTrackers: allTrackers,
                validFolders: allFolders,
                validLabels: showsLabels && needsLabels ? allLabels : nil
            )
            pruned = selectedFilter != previous
        }

        // Faceted counts: each section counts torrents matching the *other* active
        // sections so checking one item still shows what adding a second would add.
        let statusPool = torrents.filter {
            selectedFilter.matchesTrackers($0) && selectedFilter.matchesFolders($0) && selectedFilter.matchesLabels($0)
        }
        let statusNode = Node(title: String(localized: "Status"), group: .status)
        statusNode.children = StatusFilter.allCases.map { sf in
            Node(title: sf.displayName, symbol: sf.symbol, item: .status(sf),
                 tint: sf.color, count: statusPool.lazy.filter(sf.matches).count)
        }

        var trackerCounts: [String: Int] = Dictionary(uniqueKeysWithValues: allTrackers.map { ($0, 0) })
        for t in torrents where selectedFilter.matchesStatus(t) && selectedFilter.matchesFolders(t) && selectedFilter.matchesLabels(t) {
            if let host = t.trackerHost { trackerCounts[host, default: 0] += 1 }
        }
        let trackerNode = Node(
            title: String(localized: "Trackers"),
            group: .trackers,
            hasActiveFilter: !selectedFilter.trackers.isEmpty
        )
        trackerNode.children = allTrackers.sorted().map { host in
            Node(title: host, item: .tracker(host),
                 count: trackerCounts[host] ?? 0,
                 isChecked: selectedFilter.containsTracker(host))
        }

        var folderCounts: [String: Int] = Dictionary(uniqueKeysWithValues: allFolders.map { ($0, 0) })
        for t in torrents where selectedFilter.matchesStatus(t) && selectedFilter.matchesTrackers(t) && selectedFilter.matchesLabels(t) {
            folderCounts[t.normalizedDownloadDir, default: 0] += 1
        }
        let folderNode = Node(
            title: String(localized: "Folders"),
            group: .folders,
            hasActiveFilter: !selectedFilter.folders.isEmpty
        )
        let folderLabels = disambiguatedFolderLabels(Array(allFolders))
        // Sort by the *displayed* label (the disambiguating suffix), not the full
        // path, using a natural/localized order so "2024/9" precedes "2024/10".
        folderNode.children = allFolders
            .sorted { (folderLabels[$0] ?? $0).localizedStandardCompare(folderLabels[$1] ?? $1) == .orderedAscending }
            .map { dir in
                Node(title: folderLabels[dir] ?? dir, item: .folder(dir),
                     count: folderCounts[dir] ?? 0,
                     isChecked: selectedFilter.containsFolder(dir))
            }

        var byGroup: [SidebarGroup: Node] = [
            .status: statusNode, .trackers: trackerNode, .folders: folderNode,
        ]
        if showsLabels {
            let labelPool = torrents.filter {
                selectedFilter.matchesStatus($0) && selectedFilter.matchesTrackers($0) && selectedFilter.matchesFolders($0)
            }
            let labelCounts = TorrentLabels.counts(in: labelPool)
            let labelNode = Node(
                title: String(localized: "Labels"),
                group: .labels,
                hasActiveFilter: !selectedFilter.labels.isEmpty
            )
            labelNode.children = allLabels
                .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
                .map { label in
                    Node(title: label, item: .label(label),
                         count: labelCounts[label] ?? 0,
                         isChecked: selectedFilter.containsLabel(label))
                }
            byGroup[.labels] = labelNode
        }
        let newGroups = groupOrder.compactMap { byGroup[$0] }

        let signature = Self.signature(of: newGroups)
        if signature == currentSignature && !groups.isEmpty {
            // Structure is identical — only counts, checkmarks, or header Clear
            // visibility may differ. Update in place so scroll and expansion hold.
            for (gi, group) in groups.enumerated() where gi < newGroups.count {
                let freshGroup = newGroups[gi]
                if group.hasActiveFilter != freshGroup.hasActiveFilter {
                    group.hasActiveFilter = freshGroup.hasActiveFilter
                    outlineView.reloadItem(group)
                }
                let fresh = freshGroup.children
                for (ci, child) in group.children.enumerated()
                where ci < fresh.count && (child.count != fresh[ci].count || child.isChecked != fresh[ci].isChecked) {
                    child.count = fresh[ci].count
                    child.isChecked = fresh[ci].isChecked
                    outlineView.reloadItem(child)
                }
            }
        } else {
            // Structure changed (folders/trackers/labels added/removed, or reordered): full
            // reload, capturing and restoring the scroll offset around it.
            let savedOrigin = scrollView.contentView.bounds.origin
            groups = newGroups
            currentSignature = signature
            isReloading = true
            outlineView.reloadData()
            for group in groups {
                if let kind = group.group, collapsedGroups.contains(kind) { continue }
                outlineView.expandItem(group)
            }
            isReloading = false
            reselectActiveStatus()
            scrollView.contentView.scroll(to: savedOrigin)
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }

        if pruned {
            onFilterChange?(selectedFilter)
        }
    }

    /// A stable fingerprint of the outline's structure (group order + each group's
    /// child items), ignoring counts and checkmarks. Two builds with the same
    /// signature differ only in their badge counts or checked states.
    private static func signature(of groups: [Node]) -> String {
        groups.map { g in
            (g.group?.rawValue ?? g.title) + ":"
                + g.children.map { itemKey($0.item) }.joined(separator: ",")
        }.joined(separator: "|")
    }

    private static func itemKey(_ item: Item?) -> String {
        switch item {
        case .none: return "-"
        case .status(let s): return "s:\(s.rawValue)"
        case .tracker(let h): return "t:\(h)"
        case .folder(let d): return "f:\(d)"
        case .label(let l): return "l:\(l)"
        }
    }

    // MARK: - Filter mutations

    private func updateFilter(_ mutate: (inout SidebarFilter) -> Void) {
        var next = selectedFilter
        mutate(&next)
        guard next != selectedFilter else { return }
        selectedFilter = next
        if !groups.isEmpty { rebuild() }
        onFilterChange?(selectedFilter)
    }

    /// Applies `filter` programmatically, updating the highlighted status row,
    /// tracker/folder checkboxes, section Clear buttons, and faceted counts.
    func select(_ filter: SidebarFilter) {
        guard filter != selectedFilter else { return }
        updateFilter { $0 = filter }
        reselectActiveStatus()
    }

    func toggleTracker(_ host: String)  { updateFilter { $0.toggleTracker(host) } }
    func toggleFolder(_ dir: String)    { updateFilter { $0.toggleFolder(dir) } }
    func toggleLabel(_ label: String)   { updateFilter { $0.toggleLabel(label) } }
    func clearTrackers()                { updateFilter { $0.trackers.removeAll() } }
    func clearFolders()                 { updateFilter { $0.folders.removeAll() } }
    func clearLabels()                  { updateFilter { $0.labels.removeAll() } }
    func excludeTracker(_ host: String) { updateFilter { $0.excludeTracker(host, among: allTrackerHosts) } }
    func excludeFolder(_ dir: String)   { updateFilter { $0.excludeFolder(dir, among: allFolderDirs) } }
    func selectOtherLabels(except label: String) {
        updateFilter { $0.selectOtherLabels(except: label, among: allLabelNames) }
    }
    func invertTrackers()               { updateFilter { $0.invertTrackers(among: allTrackerHosts) } }
    func invertFolders()                { updateFilter { $0.invertFolders(among: allFolderDirs) } }
    func invertLabels()                 { updateFilter { $0.invertLabels(among: allLabelNames) } }

    private func clearGroup(_ group: SidebarGroup) {
        switch group {
        case .status: break
        case .trackers: clearTrackers()
        case .folders: clearFolders()
        case .labels: clearLabels()
        }
    }

    private func invertGroup(_ group: SidebarGroup) {
        switch group {
        case .status: break
        case .trackers: invertTrackers()
        case .folders: invertFolders()
        case .labels: invertLabels()
        }
    }

    @objc private func clearGroupFromMenu(_ sender: NSMenuItem) {
        guard let group = sender.representedObject as? SidebarGroup else { return }
        clearGroup(group)
    }

    @objc private func invertGroupFromMenu(_ sender: NSMenuItem) {
        guard let group = sender.representedObject as? SidebarGroup else { return }
        invertGroup(group)
    }

    @objc private func excludeItemFromMenu(_ sender: NSMenuItem) {
        guard let item = sender.representedObject as? Item else { return }
        switch item {
        case .status: break
        case .tracker(let host): excludeTracker(host)
        case .folder(let dir): excludeFolder(dir)
        case .label(let label): selectOtherLabels(except: label)
        }
    }

    /// Reselect the Status row matching `selectedFilter.status` without firing
    /// `outlineViewSelectionDidChange` back into `onFilterChange`.
    private func reselectActiveStatus() {
        isSynchronizingSelection = true
        defer { isSynchronizingSelection = false }
        let target: Item = .status(selectedFilter.status)
        for group in groups {
            for child in group.children where child.item == target {
                let row = outlineView.row(forItem: child)
                if row >= 0 {
                    outlineView.selectRowIndexes([row], byExtendingSelection: false)
                    return
                }
            }
        }
    }

    /// The node currently highlighted in the outline, if any.
    private func selectedNode() -> Node? {
        let row = outlineView.selectedRow
        return row >= 0 ? outlineView.item(atRow: row) as? Node : nil
    }

    // MARK: - Reordering sections

    /// Move `group` to sit at root index `target` (the index of the row it should
    /// land above), persist, and rebuild.
    private func moveGroup(_ group: SidebarGroup, toIndex target: Int) {
        guard let from = groupOrder.firstIndex(of: group) else { return }
        var order = groupOrder
        order.remove(at: from)
        var insertAt = target
        if from < target { insertAt -= 1 }
        insertAt = max(0, min(insertAt, order.count))
        order.insert(group, at: insertAt)
        guard order != groupOrder else { return }
        groupOrder = order
        saveGroupOrder()
        currentSignature = ""  // force a structural rebuild
        rebuild()
    }

    @objc private func moveGroupUp(_ sender: NSMenuItem) {
        guard let group = sender.representedObject as? SidebarGroup,
              let idx = groupOrder.firstIndex(of: group), idx > 0 else { return }
        moveGroup(group, toIndex: idx - 1)
    }

    @objc private func moveGroupDown(_ sender: NSMenuItem) {
        guard let group = sender.representedObject as? SidebarGroup,
              let idx = groupOrder.firstIndex(of: group), idx < groupOrder.count - 1 else { return }
        // +2: index of the row two below, so removing self lands us one slot down.
        moveGroup(group, toIndex: idx + 2)
    }

    /// Compute the shortest trailing-path suffix for each folder that makes it
    /// distinguishable from every other folder. Folders with a unique leaf keep
    /// just the leaf (e.g. "movies"); those that collide grow toward the root one
    /// component at a time until unique (e.g. "2024/11" vs "2025/11"). A folder
    /// that can't be extended further falls back to its full path.
    private func disambiguatedFolderLabels(_ dirs: [String]) -> [String: String] {
        // Split each distinct dir into its non-empty path components.
        let components: [String: [String]] = Dictionary(uniqueKeysWithValues: Set(dirs).map { dir in
            (dir, (dir as NSString).pathComponents.filter { $0 != "/" && !$0.isEmpty })
        })

        // Current suffix depth per dir (number of trailing components used).
        var depth: [String: Int] = components.mapValues { min(1, $0.count) }

        func label(for dir: String) -> String {
            let parts = components[dir] ?? []
            let d = max(depth[dir] ?? 1, 1)
            let suffix = parts.suffix(d)
            return suffix.isEmpty ? dir : suffix.joined(separator: "/")
        }

        // Repeatedly grow the depth of any label shared by more than one dir,
        // but only for dirs that still have a deeper parent to include.
        while true {
            var labelToDirs: [String: [String]] = [:]
            for dir in components.keys { labelToDirs[label(for: dir), default: []].append(dir) }
            var grew = false
            for (_, group) in labelToDirs where group.count > 1 {
                for dir in group {
                    let parts = components[dir] ?? []
                    if (depth[dir] ?? 1) < parts.count {
                        depth[dir, default: 1] += 1
                        grew = true
                    }
                }
            }
            if !grew { break }
        }

        return Dictionary(uniqueKeysWithValues: components.keys.map { ($0, label(for: $0)) })
    }
}

// MARK: - Data source

extension SidebarController: NSOutlineViewDataSource {
    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        guard let item else { return groups.count }
        return (item as? Node)?.children.count ?? 0
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        guard let item else { return groups[index] }
        return (item as! Node).children[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        guard let node = item as? Node else { return false }
        // Labels are fetched only while the section is open, so a collapsed one has no
        // children yet; it must still be openable or it could never load them.
        return node.group == .labels || !node.children.isEmpty
    }

    // MARK: Drag-to-reorder top-level sections

    func outlineView(_ outlineView: NSOutlineView,
                     pasteboardWriterForItem item: Any) -> NSPasteboardWriting? {
        // Only the top-level group headers are draggable; filters stay put.
        guard let node = item as? Node, let group = node.group else { return nil }
        let pbItem = NSPasteboardItem()
        pbItem.setString(group.rawValue, forType: Self.dragType)
        return pbItem
    }

    func outlineView(_ outlineView: NSOutlineView, validateDrop info: NSDraggingInfo,
                     proposedItem item: Any?, proposedChildIndex index: Int) -> NSDragOperation {
        // Accept only a group dropped between other groups at the root.
        guard item == nil, index >= 0,
              info.draggingPasteboard.canReadItem(withDataConformingToTypes: [Self.dragType.rawValue])
        else { return [] }
        return .move
    }

    func outlineView(_ outlineView: NSOutlineView, acceptDrop info: NSDraggingInfo,
                     item: Any?, childIndex index: Int) -> Bool {
        guard item == nil, index >= 0,
              let raw = info.draggingPasteboard.string(forType: Self.dragType),
              let dragged = SidebarGroup(rawValue: raw)
        else { return false }
        moveGroup(dragged, toIndex: index)
        return true
    }
}

// MARK: - Context menu (Move Up / Move Down, Exclude, Invert Selection, Clear)

extension SidebarController: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let row = outlineView.clickedRow
        guard row >= 0, let node = outlineView.item(atRow: row) as? Node else { return }
        populateContextMenu(menu, for: node)
    }

    /// Build the right-click menu for either a section header or a tracker/folder row.
    func populateContextMenu(_ menu: NSMenu, for node: Node) {
        if let group = node.group, let idx = groupOrder.firstIndex(of: group) {
            let up = NSMenuItem(title: String(localized: "Move Up"), action: #selector(moveGroupUp(_:)), keyEquivalent: "")
            up.target = self
            up.representedObject = group
            up.isEnabled = idx > 0

            let down = NSMenuItem(title: String(localized: "Move Down"), action: #selector(moveGroupDown(_:)), keyEquivalent: "")
            down.target = self
            down.representedObject = group
            down.isEnabled = idx < groupOrder.count - 1

            menu.addItem(up)
            menu.addItem(down)

            if node.hasActiveFilter {
                menu.addItem(.separator())
                addFacetSelectionItems(to: menu, group: group, hasSelection: true)
            }
            return
        }

        let group: SidebarGroup
        let canSelectOthers: Bool
        let hasSelection: Bool
        let primaryTitle: String
        switch node.item {
        case .tracker:
            group = .trackers
            canSelectOthers = allTrackerHosts.count > 1
            hasSelection = !selectedFilter.trackers.isEmpty
            primaryTitle = String(
                localized: "Exclude “\(node.title)”",
                comment: "Context menu item to select every other tracker or folder except this one"
            )
        case .folder:
            group = .folders
            canSelectOthers = allFolderDirs.count > 1
            hasSelection = !selectedFilter.folders.isEmpty
            primaryTitle = String(
                localized: "Exclude “\(node.title)”",
                comment: "Context menu item to select every other tracker or folder except this one"
            )
        case .label:
            group = .labels
            canSelectOthers = allLabelNames.count > 1
            hasSelection = !selectedFilter.labels.isEmpty
            // A torrent can carry several labels (or none), so checking other
            // labels is not strict exclusion — name the action honestly.
            primaryTitle = String(
                localized: "Select Other Labels",
                comment: "Context menu item on a label row to check all other labels in the sidebar"
            )
        case .status, .none:
            return
        }

        let primary = NSMenuItem(
            title: primaryTitle,
            action: #selector(excludeItemFromMenu(_:)),
            keyEquivalent: ""
        )
        primary.target = self
        primary.representedObject = node.item
        primary.isEnabled = canSelectOthers
        menu.addItem(primary)
        addFacetSelectionItems(to: menu, group: group, hasSelection: hasSelection)
    }

    private func addFacetSelectionItems(to menu: NSMenu, group: SidebarGroup, hasSelection: Bool) {
        let invert = NSMenuItem(
            title: String(localized: "Invert Selection",
                          comment: "Context menu item to reverse checked trackers or folders in this section"),
            action: #selector(invertGroupFromMenu(_:)),
            keyEquivalent: ""
        )
        invert.target = self
        invert.representedObject = group
        invert.isEnabled = hasSelection
        menu.addItem(invert)

        if hasSelection {
            menu.addItem(.separator())
            let clear = NSMenuItem(
                title: String(localized: "Clear",
                              comment: "Button in a sidebar filter section header to clear checked items"),
                action: #selector(clearGroupFromMenu(_:)),
                keyEquivalent: ""
            )
            clear.target = self
            clear.representedObject = group
            menu.addItem(clear)
        }
    }
}

// MARK: - Delegate

extension SidebarController: NSOutlineViewDelegate {
    func outlineView(_ outlineView: NSOutlineView, isGroupItem item: Any) -> Bool {
        (item as? Node)?.isGroup ?? false
    }

    func outlineViewItemDidExpand(_ notification: Notification) { sectionToggled(notification, expanded: true) }
    func outlineViewItemDidCollapse(_ notification: Notification) { sectionToggled(notification, expanded: false) }

    private func sectionToggled(_ notification: Notification, expanded: Bool) {
        guard !isReloading,
              let group = (notification.userInfo?["NSObject"] as? Node)?.group else { return }
        let wasCollapsed = collapsedGroups.contains(group)
        if expanded { collapsedGroups.remove(group) } else { collapsedGroups.insert(group) }
        guard group == .labels, wasCollapsed == expanded else { return }
        UserDefaults.standard.set(expanded, forKey: Self.labelsExpandedKey)
        onLabelsExpansionChange?()
    }

    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
        // Only Status rows take the source-list highlight; Trackers, Folders, and Labels
        // toggle independently via their checkboxes so the active Status stays visible.
        guard let node = item as? Node, case .status = node.item else { return false }
        return true
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? Node else { return nil }

        if node.isGroup {
            let id = NSUserInterfaceItemIdentifier("HeaderCell")
            let cell = (outlineView.makeView(withIdentifier: id, owner: self) as? SidebarHeaderCellView)
                ?? SidebarHeaderCellView(identifier: id)
            let group = node.group
            cell.configure(
                title: node.title.uppercased(),
                group: group,
                showsClear: node.hasActiveFilter,
                onClear: { [weak self] in
                    guard let self, let group else { return }
                    self.clearGroup(group)
                }
            )
            return cell
        }

        switch node.item {
        case .status:
            let id = NSUserInterfaceItemIdentifier("FilterCell")
            let cell = (outlineView.makeView(withIdentifier: id, owner: self) as? FilterCellView)
                ?? FilterCellView(identifier: id)
            cell.configure(symbol: node.symbol, title: node.title, count: node.count, tint: node.tint)
            cell.toolTip = node.title
            return cell

        case .tracker(let host):
            return makeCheckCell(node: node, toolTip: host) { [weak self] in self?.toggleTracker(host) }

        case .folder(let dir):
            // Show the full path on hover; the visible label is the minimal disambiguating suffix.
            return makeCheckCell(node: node, toolTip: dir) { [weak self] in self?.toggleFolder(dir) }

        case .label(let label):
            return makeCheckCell(node: node, toolTip: label) { [weak self] in self?.toggleLabel(label) }

        case .none:
            return nil
        }
    }

    private func makeCheckCell(node: Node, toolTip: String, onToggle: @escaping () -> Void) -> CheckFilterCellView {
        let id = NSUserInterfaceItemIdentifier("CheckFilterCell")
        let cell = (outlineView.makeView(withIdentifier: id, owner: self) as? CheckFilterCellView)
            ?? CheckFilterCellView(identifier: id)
        cell.configure(title: node.title, count: node.count, checked: node.isChecked,
                       toolTip: toolTip, onToggle: onToggle)
        return cell
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        guard !isSynchronizingSelection,
              case .status(let status) = selectedNode()?.item else { return }
        updateFilter { $0.status = status }
    }
}

/// Group header row (`STATUS`, `TRACKERS`, `FOLDERS`) with an inline Clear button
/// shown whenever the section has checked filters.
final class SidebarHeaderCellView: NSTableCellView {
    private let titleLabel = NSTextField(labelWithString: "")
    let clearButton = NSButton()
    private var onClear: (() -> Void)?

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.lineBreakMode = .byTruncatingTail

        clearButton.translatesAutoresizingMaskIntoConstraints = false
        clearButton.isBordered = false
        clearButton.bezelStyle = .inline
        clearButton.target = self
        clearButton.action = #selector(clearClicked)
        clearButton.setContentHuggingPriority(.required, for: .horizontal)
        clearButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        let clearTitle = String(
            localized: "Clear",
            comment: "Button in a sidebar filter section header to clear checked items"
        )
        clearButton.attributedTitle = NSAttributedString(
            string: clearTitle,
            attributes: [
                .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
                .foregroundColor: NSColor.controlAccentColor,
            ]
        )

        addSubview(titleLabel)
        addSubview(clearButton)
        self.textField = titleLabel

        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            clearButton.leadingAnchor.constraint(greaterThanOrEqualTo: titleLabel.trailingAnchor, constant: 6),
            // Leave room on the right for AppKit's `.sourceList` group disclosure
            // button (`NSOutlineViewShowHideButtonKey`), which sits in the trailing ~23pt.
            clearButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -28),
            clearButton.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(title: String, group: SidebarGroup?, showsClear: Bool, onClear: @escaping () -> Void) {
        titleLabel.stringValue = title
        clearButton.isHidden = !showsClear
        clearButton.identifier = group.map { NSUserInterfaceItemIdentifier("sidebar-clear-\($0.rawValue)") }
        self.onClear = onClear
    }

    @objc private func clearClicked() {
        onClear?()
    }
}

/// A sidebar Status row: icon + title on the left, a count badge on the right.
private final class FilterCellView: NSTableCellView {
    private let icon = NSImageView()
    private let title = NSTextField(labelWithString: "")
    private let badge = NSTextField(labelWithString: "")

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.contentTintColor = .secondaryLabelColor
        title.translatesAutoresizingMaskIntoConstraints = false
        title.lineBreakMode = .byTruncatingTail
        title.font = .systemFont(ofSize: NSFont.systemFontSize)
        badge.translatesAutoresizingMaskIntoConstraints = false
        badge.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        badge.textColor = .secondaryLabelColor
        badge.alignment = .right
        badge.setContentHuggingPriority(.required, for: .horizontal)
        badge.setContentCompressionResistancePriority(.required, for: .horizontal)

        addSubview(icon); addSubview(title); addSubview(badge)
        self.textField = title
        self.imageView = icon
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 16),
            title.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6),
            title.centerYAnchor.constraint(equalTo: centerYAnchor),
            badge.leadingAnchor.constraint(greaterThanOrEqualTo: title.trailingAnchor, constant: 6),
            badge.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            badge.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(symbol: String?, title titleText: String, count: Int, tint: NSColor? = nil) {
        if let symbol { icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
        icon.contentTintColor = tint ?? .secondaryLabelColor
        title.stringValue = titleText
        badge.stringValue = count > 0 ? "\(count)" : ""
    }
}

/// A multi-select sidebar row (Trackers / Folders / Labels): checkbox + title + count badge.
/// Clicking anywhere on the row toggles its checkbox; standard `NSButton` focus handling
/// preserves Tab/Space keyboard navigation when macOS Keyboard Navigation is enabled.
final class CheckFilterCellView: NSTableCellView {
    let checkbox: NSButton
    private let title = NSTextField(labelWithString: "")
    private let badge = NSTextField(labelWithString: "")
    private var onToggle: (() -> Void)?

    init(identifier: NSUserInterfaceItemIdentifier) {
        checkbox = NSButton(checkboxWithTitle: "", target: nil, action: nil)
        super.init(frame: .zero)
        self.identifier = identifier

        checkbox.target = self
        checkbox.action = #selector(checkboxClicked)
        checkbox.controlSize = .small
        checkbox.translatesAutoresizingMaskIntoConstraints = false

        title.translatesAutoresizingMaskIntoConstraints = false
        title.lineBreakMode = .byTruncatingTail
        title.font = .systemFont(ofSize: NSFont.systemFontSize)

        badge.translatesAutoresizingMaskIntoConstraints = false
        badge.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        badge.textColor = .secondaryLabelColor
        badge.alignment = .right
        badge.setContentHuggingPriority(.required, for: .horizontal)
        badge.setContentCompressionResistancePriority(.required, for: .horizontal)

        addSubview(checkbox); addSubview(title); addSubview(badge)
        self.textField = title

        NSLayoutConstraint.activate([
            checkbox.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            checkbox.centerYAnchor.constraint(equalTo: centerYAnchor),
            checkbox.widthAnchor.constraint(equalToConstant: 16),
            title.leadingAnchor.constraint(equalTo: checkbox.trailingAnchor, constant: 6),
            title.centerYAnchor.constraint(equalTo: centerYAnchor),
            badge.leadingAnchor.constraint(greaterThanOrEqualTo: title.trailingAnchor, constant: 6),
            badge.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            badge.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(title titleText: String, count: Int, checked: Bool,
                   toolTip: String, onToggle: @escaping () -> Void) {
        self.onToggle = onToggle
        checkbox.state = checked ? .on : .off
        checkbox.setAccessibilityLabel(titleText)
        checkbox.toolTip = toolTip
        title.stringValue = titleText
        title.textColor = (count > 0 || checked) ? .labelColor : .secondaryLabelColor
        badge.stringValue = count > 0 ? "\(count)" : ""
        self.toolTip = toolTip
    }

    override func mouseDown(with event: NSEvent) {
        guard !event.modifierFlags.contains(.control) else {
            super.mouseDown(with: event)
            return
        }
        checkbox.performClick(nil)
    }

    @objc private func checkboxClicked() {
        onToggle?()
    }
}
