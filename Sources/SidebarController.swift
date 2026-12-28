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
/// Rows multi-select like any list (⌘-click toggles, ⇧-click takes a range).
/// Rows within a section match any of them (OR) and sections combine (AND).
/// Each row's badge count reflects the other sections' selection. The Status
/// "All" row is exclusive: picking it clears everything.
@MainActor
final class SidebarController: NSObject {
    /// Identifies a filter row in the outline.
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
        var children: [Node]

        init(title: String, symbol: String? = nil, item: Item? = nil,
             group: SidebarGroup? = nil, tint: NSColor? = nil,
             count: Int = 0, children: [Node] = []) {
            self.title = title
            self.symbol = symbol
            self.item = item
            self.group = group
            self.tint = tint
            self.count = count
            self.children = children
        }

        var isGroup: Bool { item == nil }
    }

    let outlineView = NSOutlineView()
    let scrollView = NSScrollView()

    /// Reported whenever the active filter changes (sidebar selection,
    /// programmatic `select`, or pruning a vanished tracker/folder).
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
    /// Tracker host and normalized folder per torrent in `lastTorrents`, derived once per poll.
    private var facets: [(host: String?, dir: String)] = []
    /// Every row each section can show, in display order.
    private var trackerHosts: [String] = []
    private var folderRows: [(dir: String, title: String)] = []
    private var labelNames: [String] = []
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
        outlineView.allowsMultipleSelection = true
        outlineView.style = .sourceList
        outlineView.dataSource = self
        outlineView.delegate = self
        outlineView.registerForDraggedTypes([Self.dragType])
        outlineView.setDraggingSourceOperationMask(.move, forLocal: true)

        // Right-click "Move Up / Move Down" on group headers, "Invert Selection" on rows.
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
    /// Like `update(with:)`, changes the filter without reporting it.
    func setShowsLabels(_ supported: Bool) {
        guard supported != showsLabels else { return }
        showsLabels = supported
        if !supported { selectedFilter.labels.removeAll() }
        indexLabels()
        rebuild()
    }

    private func saveGroupOrder() {
        UserDefaults.standard.set(groupOrder.map(\.rawValue), forKey: Self.groupOrderKey)
    }

    // MARK: - Rebuild from the torrent list

    /// Recompute group rows and faceted counts from the current torrents,
    /// preserving expansion state, the active filter, and scroll position.
    /// Selections that vanished from the server are dropped without reporting
    /// it: the caller re-reads `selectedFilter`.
    func update(with torrents: [Torrent]) {
        lastTorrents = torrents
        facets = torrents.map { ($0.trackerHost, $0.normalizedDownloadDir) }
        trackerHosts = Set(facets.compactMap(\.host)).sorted()
        let dirs = Set(facets.map(\.dir))
        // Sort by the *displayed* label (the disambiguating suffix), not the full
        // path, using a natural/localized order so "2024/9" precedes "2024/10".
        let titles = disambiguatedFolderLabels(Array(dirs))
        folderRows = dirs.map { (dir: $0, title: titles[$0] ?? $0) }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        indexLabels()
        selectedFilter.prune(
            validTrackers: Set(trackerHosts),
            validFolders: dirs,
            validLabels: needsLabels ? Set(labelNames) : nil
        )
        rebuild()
    }

    private func indexLabels() {
        labelNames = showsLabels
            ? lastTorrents.reduce(into: Set<String>()) { $0.formUnion($1.labels) }
                .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            : []
    }

    /// Build the section nodes from `lastTorrents` in the persisted order and apply
    /// them to the outline with the least-disruptive update available.
    private func rebuild() {
        // Faceted counts: each section counts torrents matching the *other* active
        // sections so selecting one item still shows what adding a second would add.
        var statusCounts: [StatusFilter: Int] = [:]
        var trackerCounts: [String: Int] = [:]
        var folderCounts: [String: Int] = [:]
        var labelCounts: [String: Int] = [:]
        for (t, facet) in zip(lastTorrents, facets) {
            let status = selectedFilter.matchesStatus(t)
            let tracker = selectedFilter.matchesTracker(host: facet.host)
            let folder = selectedFilter.matchesFolder(facet.dir)
            let label = selectedFilter.matchesLabels(t)
            if tracker && folder && label {
                for sf in StatusFilter.allCases where sf.matches(t) { statusCounts[sf, default: 0] += 1 }
            }
            if status && folder && label, let host = facet.host { trackerCounts[host, default: 0] += 1 }
            if status && tracker && label { folderCounts[facet.dir, default: 0] += 1 }
            if showsLabels && status && tracker && folder {
                for name in Set(t.labels) { labelCounts[name, default: 0] += 1 }
            }
        }

        let statusNode = Node(title: String(localized: "Status"), group: .status)
        statusNode.children = StatusFilter.allCases.map { sf in
            Node(title: sf.displayName, symbol: sf.symbol, item: .status(sf),
                 tint: sf.color, count: statusCounts[sf] ?? 0)
        }

        let trackerNode = Node(title: String(localized: "Trackers"), group: .trackers)
        trackerNode.children = trackerHosts.map { host in
            Node(title: host, symbol: "antenna.radiowaves.left.and.right",
                 item: .tracker(host), count: trackerCounts[host] ?? 0)
        }

        let folderNode = Node(title: String(localized: "Folders"), group: .folders)
        folderNode.children = folderRows.map { row in
            Node(title: row.title, symbol: "folder", item: .folder(row.dir), count: folderCounts[row.dir] ?? 0)
        }

        var byGroup: [SidebarGroup: Node] = [
            .status: statusNode, .trackers: trackerNode, .folders: folderNode,
        ]
        if showsLabels {
            let labelNode = Node(title: String(localized: "Labels"), group: .labels)
            labelNode.children = labelNames.map { label in
                Node(title: label, symbol: "tag", item: .label(label), count: labelCounts[label] ?? 0)
            }
            byGroup[.labels] = labelNode
        }
        let newGroups = groupOrder.compactMap { byGroup[$0] }

        let sameStructure = groups.elementsEqual(newGroups) {
            $0.group == $1.group && $0.children.map(\.item) == $1.children.map(\.item)
        }
        if sameStructure && !groups.isEmpty {
            // Structure is identical — only counts may differ. Update in place
            // so scroll, expansion and selection hold.
            for (gi, group) in groups.enumerated() where gi < newGroups.count {
                let fresh = newGroups[gi].children
                for (ci, child) in group.children.enumerated()
                where ci < fresh.count && child.count != fresh[ci].count {
                    child.count = fresh[ci].count
                    outlineView.reloadItem(child)
                }
            }
        } else {
            // Structure changed (folders/trackers/labels added/removed, or reordered): full
            // reload, capturing and restoring the scroll offset around it.
            let savedOrigin = scrollView.contentView.bounds.origin
            groups = newGroups
            isReloading = true
            outlineView.reloadData()
            for group in groups {
                if let kind = group.group, collapsedGroups.contains(kind) { continue }
                outlineView.expandItem(group)
            }
            isReloading = false
            reselectFilterRows()
            scrollView.contentView.scroll(to: savedOrigin)
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }

    }

    // MARK: - Filter mutations

    /// Applies the change, brings counts and highlighted rows in line, then reports it.
    private func updateFilter(_ mutate: (inout SidebarFilter) -> Void) {
        var next = selectedFilter
        mutate(&next)
        let changed = next != selectedFilter
        selectedFilter = next
        if changed && !groups.isEmpty { rebuild() }
        reselectFilterRows()
        if changed { onFilterChange?(selectedFilter) }
    }

    /// Applies `filter` programmatically.
    func select(_ filter: SidebarFilter) {
        updateFilter { $0 = filter }
    }

    /// Selects the rest of `item`'s section: the opposite of its selected rows,
    /// or, for an unselected row, everything except that row.
    func invertSelection(clicked item: Item) {
        switch item {
        case .status: return
        case .tracker(let host): invert(\.trackers, clicked: host, among: Set(trackerHosts))
        case .folder(let dir): invert(\.folders, clicked: dir, among: Set(folderRows.map(\.dir)))
        case .label(let label): invert(\.labels, clicked: label, among: Set(labelNames))
        }
    }

    private func invert(_ section: WritableKeyPath<SidebarFilter, Set<String>>,
                        clicked: String, among all: Set<String>) {
        updateFilter { filter in
            let selected = filter[keyPath: section]
            filter[keyPath: section] = all.subtracting(selected.contains(clicked) ? selected : [clicked])
        }
    }

    @objc private func invertFromMenu(_ sender: NSMenuItem) {
        guard let item = sender.representedObject as? Item else { return }
        invertSelection(clicked: item)
    }

    private func isInFilter(_ item: Item?) -> Bool {
        switch item {
        case .status(.all): selectedFilter == .all
        case .status(let status): selectedFilter.statuses.contains(status)
        case .tracker(let host): selectedFilter.trackers.contains(host)
        case .folder(let dir): selectedFilter.folders.contains(dir)
        case .label(let label): selectedFilter.labels.contains(label)
        case .none: false
        }
    }

    private func rowsMatchingFilter() -> IndexSet {
        IndexSet((0..<outlineView.numberOfRows).filter {
            isInFilter((outlineView.item(atRow: $0) as? Node)?.item)
        })
    }

    /// Highlight the rows matching `selectedFilter` without reporting it back.
    private func reselectFilterRows() {
        let rows = rowsMatchingFilter()
        guard rows != outlineView.selectedRowIndexes else { return }
        isSynchronizingSelection = true
        defer { isSynchronizingSelection = false }
        outlineView.selectRowIndexes(rows, byExtendingSelection: false)
    }

    func selectedItems() -> [Item] {
        outlineView.selectedRowIndexes.compactMap { (outlineView.item(atRow: $0) as? Node)?.item }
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

// MARK: - Context menu (Move Up / Move Down, Invert Selection)

extension SidebarController: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let row = outlineView.clickedRow
        guard row >= 0, let node = outlineView.item(atRow: row) as? Node else { return }
        populateContextMenu(menu, for: node)
    }

    /// Build the right-click menu for either a section header or a filter row.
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
            return
        }

        let sectionSize: Int
        switch node.item {
        case .tracker: sectionSize = trackerHosts.count
        case .folder: sectionSize = folderRows.count
        case .label: sectionSize = labelNames.count
        case .status, .none: return
        }
        let invert = NSMenuItem(
            title: String(localized: "Invert Selection",
                          comment: "Context menu item on a sidebar row to select the rest of its section instead"),
            action: #selector(invertFromMenu(_:)),
            keyEquivalent: ""
        )
        invert.target = self
        invert.representedObject = node.item
        invert.isEnabled = sectionSize > 1
        menu.addItem(invert)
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
        guard !isReloading else { return }
        if expanded { reselectFilterRows() }
        guard let group = (notification.userInfo?["NSObject"] as? Node)?.group else { return }
        let wasCollapsed = collapsedGroups.contains(group)
        if expanded { collapsedGroups.remove(group) } else { collapsedGroups.insert(group) }
        guard group == .labels, wasCollapsed == expanded else { return }
        UserDefaults.standard.set(expanded, forKey: Self.labelsExpandedKey)
        onLabelsExpansionChange?()
    }

    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
        !((item as? Node)?.isGroup ?? true)
    }

    /// Drops headers from a ⇧-click range, and keeps "All" from being selected
    /// alongside anything else.
    func outlineView(_ outlineView: NSOutlineView,
                     selectionIndexesForProposedSelection proposed: IndexSet) -> IndexSet {
        var rows = IndexSet()
        var allRow: Int?
        for row in proposed {
            guard let node = outlineView.item(atRow: row) as? Node, !node.isGroup else { continue }
            rows.insert(row)
            if node.item == .status(.all) { allRow = row }
        }
        guard let allRow, rows.count > 1 else { return rows }
        if outlineView.isRowSelected(allRow) {
            rows.remove(allRow)
            return rows
        }
        return IndexSet(integer: allRow)
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? Node else { return nil }

        if node.isGroup {
            let id = NSUserInterfaceItemIdentifier("HeaderCell")
            let cell = (outlineView.makeView(withIdentifier: id, owner: self) as? NSTableCellView) ?? {
                let c = NSTableCellView()
                let tf = NSTextField(labelWithString: "")
                tf.translatesAutoresizingMaskIntoConstraints = false
                c.addSubview(tf); c.textField = tf
                c.identifier = id
                NSLayoutConstraint.activate([
                    tf.leadingAnchor.constraint(equalTo: c.leadingAnchor),
                    tf.centerYAnchor.constraint(equalTo: c.centerYAnchor),
                ])
                return c
            }()
            cell.textField?.stringValue = node.title.uppercased()
            return cell
        }

        let id = NSUserInterfaceItemIdentifier("FilterCell")
        let cell = (outlineView.makeView(withIdentifier: id, owner: self) as? FilterCellView)
            ?? FilterCellView(identifier: id)
        cell.configure(symbol: node.symbol, title: node.title, count: node.count, tint: node.tint)
        // For folders show the full path on hover; the visible label is only the
        // minimal disambiguating suffix.
        if case .folder(let dir) = node.item {
            cell.toolTip = dir
        } else {
            cell.toolTip = node.title
        }
        return cell
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        // AppKit also reports a change after a collapse hides rows: what's left still
        // matches the filter, so the hidden rows' filters stay.
        guard !isSynchronizingSelection, !isReloading,
              outlineView.selectedRowIndexes != rowsMatchingFilter() else { return }
        var items = selectedItems()
        // ⌘/⇧-click only adds to or trims what's visible: keep what a collapsed section holds.
        let modifiers = NSApp?.currentEvent?.modifierFlags ?? []
        if !modifiers.isDisjoint(with: [.command, .shift]), items != [.status(.all)] {
            for group in groups where !outlineView.isItemExpanded(group) {
                items += group.children.compactMap { isInFilter($0.item) ? $0.item : nil }
            }
        }
        updateFilter { $0 = SidebarFilter(items: items) }
    }
}

extension SidebarFilter {
    /// The filter a set of selected sidebar rows stands for.
    init(items: [SidebarController.Item]) {
        var statuses: Set<StatusFilter> = []
        var trackers: Set<String> = [], folders: Set<String> = [], labels: Set<String> = []
        for item in items {
            switch item {
            case .status(let status): statuses.insert(status)
            case .tracker(let host): trackers.insert(host)
            case .folder(let dir): folders.insert(dir)
            case .label(let label): labels.insert(label)
            }
        }
        self.init(statuses: statuses, trackers: trackers, folders: folders, labels: labels)
    }
}

/// A sidebar row: icon + title on the left, a count badge on the right.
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
