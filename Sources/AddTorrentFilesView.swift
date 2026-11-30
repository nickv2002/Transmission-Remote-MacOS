import AppKit

/// File selection for the Add sheet, keyed by the metainfo's RPC file indices.
@MainActor
final class AddTorrentFilesView: NSView, NSOutlineViewDataSource, NSOutlineViewDelegate {
    private static let nameColumn = NSUserInterfaceItemIdentifier("name")
    private static let sizeColumn = NSUserInterfaceItemIdentifier("size")
    private let files: [TorrentFile]
    private let totalSize: Int64
    private var nodes: [FileNode]
    private var visibleRoots: [FileNode] = []
    private var visibleChildren: [ObjectIdentifier: [FileNode]] = [:]
    private var searchTerm = ""

    private let outline = AddFilesOutlineView()
    private let scroll = NSScrollView()
    private let search = NSSearchField()
    private let empty = NSTextField(labelWithString: String(localized: "No files match your search."))
    private let summary = NSTextField(labelWithString: "")
    private lazy var selectAll = NSButton(title: String(localized: "Select All"), target: self, action: #selector(selectEveryFile))
    private lazy var deselectAll = NSButton(title: String(localized: "Deselect All"), target: self, action: #selector(deselectEveryFile))

    private(set) var selectedIndices: Set<Int>
    var onSelectionChange: ((Bool) -> Void)?

    var selectionForRPC: (wanted: [Int], unwanted: [Int])? {
        guard selectedIndices.count != files.count else { return nil }
        return (selectedIndices.sorted(), files.lazy.map(\.index).filter { !self.selectedIndices.contains($0) }.sorted())
    }

    init(files: [TorrentFile]) {
        self.files = files
        totalSize = files.reduce(0) { $0 + $1.length }
        selectedIndices = Set(files.map(\.index))
        nodes = TorrentFileTree.build(from: files, sortedBy: .name, ascending: true)
        super.init(frame: .zero)
        build()
        reloadTree()
        for node in nodes where node.isFolder { outline.expandItem(node) }
        updateSummary()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func build() {
        let title = NSTextField(labelWithString: String(localized: "Files"))
        title.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        search.placeholderString = String(localized: "Search File Names")
        search.setAccessibilityLabel(String(localized: "Search File Names"))
        search.sendsSearchStringImmediately = true
        search.target = self
        search.action = #selector(filterFiles)

        let wanted = NSTableColumn(identifier: .init("wanted"))
        wanted.title = ""
        wanted.minWidth = 30
        wanted.maxWidth = 30
        wanted.width = 30
        wanted.resizingMask = []
        let name = NSTableColumn(identifier: Self.nameColumn)
        name.title = String(localized: "Name")
        name.minWidth = 80
        name.width = 300
        name.resizingMask = []
        name.sortDescriptorPrototype = NSSortDescriptor(key: name.identifier.rawValue, ascending: true)
        let size = NSTableColumn(identifier: Self.sizeColumn)
        size.title = String(localized: "Size")
        size.minWidth = 94
        size.maxWidth = 94
        size.width = 94
        size.resizingMask = []
        size.sortDescriptorPrototype = NSSortDescriptor(key: size.identifier.rawValue, ascending: true)

        outline.addTableColumn(wanted)
        outline.addTableColumn(name)
        outline.addTableColumn(size)
        outline.outlineTableColumn = name
        outline.style = .plain
        outline.columnAutoresizingStyle = .noColumnAutoresizing
        outline.autoresizingMask = [.width]
        outline.allowsColumnReordering = false
        outline.indentationPerLevel = 14
        outline.usesAlternatingRowBackgroundColors = true
        outline.setAccessibilityLabel(String(localized: "Files to Download"))
        outline.dataSource = self
        outline.delegate = self
        outline.sortDescriptors = [NSSortDescriptor(key: name.identifier.rawValue, ascending: true)]
        outline.onToggle = { [weak self] row in
            guard let self, let node = outline.item(atRow: row) as? FileNode else { return }
            toggle(node)
        }

        scroll.documentView = outline
        scroll.borderType = .bezelBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let list = NSView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        empty.translatesAutoresizingMaskIntoConstraints = false
        empty.textColor = .secondaryLabelColor
        list.addSubview(scroll)
        list.addSubview(empty)
        NSLayoutConstraint.activate([
            list.heightAnchor.constraint(equalToConstant: 178),
            scroll.leadingAnchor.constraint(equalTo: list.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: list.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: list.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: list.bottomAnchor),
            empty.centerXAnchor.constraint(equalTo: list.centerXAnchor),
            empty.centerYAnchor.constraint(equalTo: list.centerYAnchor)
        ])

        selectAll.toolTip = String(localized: "Select all files in this torrent.")
        deselectAll.toolTip = String(localized: "Deselect all files in this torrent.")
        let buttons = NSStackView(views: [selectAll, deselectAll])
        buttons.spacing = 6
        summary.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        summary.textColor = .secondaryLabelColor
        summary.lineBreakMode = .byTruncatingTail

        let stack = NSStackView(views: [title, search, list, buttons, summary])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            search.widthAnchor.constraint(equalTo: stack.widthAnchor),
            list.widthAnchor.constraint(equalTo: stack.widthAnchor),
            summary.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
    }

    override func layout() {
        super.layout()
        let columns = outline.tableColumns
        let width = scroll.contentSize.width
        guard columns.count == 3, width > 0 else { return }
        let spacing = outline.intercellSpacing.width * CGFloat(columns.count)
        // Only Name takes the remaining space. The right-aligned size stays
        // inside the clip view even when a long name or a scroller is present.
        let nameWidth = max(columns[1].minWidth, floor(width - columns[0].width - columns[2].width - spacing - 4))
        if columns[1].width != nameWidth { columns[1].width = nameWidth }
    }

    @objc private func filterFiles() {
        searchTerm = search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        reloadTree()
    }

    private func reloadTree() {
        visibleChildren.removeAll(keepingCapacity: true)
        visibleRoots = searchTerm.isEmpty ? nodes : matching(nodes)
        outline.reloadData()
        if !searchTerm.isEmpty {
            for node in visibleRoots where node.isFolder { outline.expandItem(node, expandChildren: true) }
        }
        empty.isHidden = !visibleRoots.isEmpty
    }

    private func matching(_ nodes: [FileNode]) -> [FileNode] {
        nodes.filter { node in
            guard node.isFolder else { return node.displayName.localizedStandardContains(searchTerm) }
            let children = matching(node.children)
            visibleChildren[ObjectIdentifier(node)] = children
            return !children.isEmpty
        }
    }

    private func children(of item: Any?) -> [FileNode] {
        guard let node = item as? FileNode else { return visibleRoots }
        return searchTerm.isEmpty ? node.children : visibleChildren[ObjectIdentifier(node), default: []]
    }

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        children(of: item).count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        children(of: item)[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        (item as? FileNode)?.isFolder == true
    }

    func outlineView(_ outlineView: NSOutlineView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        guard let descriptor = outlineView.sortDescriptors.first else { return }
        let key: TorrentFileSortKey = descriptor.key == Self.sizeColumn.rawValue ? .size : .name
        nodes = TorrentFileTree.sorted(nodes, by: key, ascending: descriptor.ascending)
        reloadTree()
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? FileNode, let column = tableColumn else { return nil }
        switch column.identifier {
        case Self.nameColumn, Self.sizeColumn:
            let isSize = column.identifier == Self.sizeColumn
            let text = NSTextField(labelWithString: isSize ? Formatters.size(node.length) : node.displayName)
            text.lineBreakMode = .byTruncatingTail
            if isSize { text.alignment = .right } else { text.toolTip = node.path }
            return text
        default:
            let id = NSUserInterfaceItemIdentifier("AddFileWantedCell")
            let button = (outline.makeView(withIdentifier: id, owner: self) as? NonFocusableCheckbox) ?? {
                let button = NonFocusableCheckbox(checkboxWithTitle: "", target: self, action: #selector(toggleFile(_:)))
                button.identifier = id
                button.allowsMixedState = true
                return button
            }()
            button.fileNode = node
            button.setAccessibilityLabel(String(localized: "Download \(node.displayName)"))
            updateCheckbox(button, for: node)
            return button
        }
    }

    @objc private func toggleFile(_ sender: NonFocusableCheckbox) {
        if let node = sender.fileNode { toggle(node) }
    }

    private func toggle(_ node: FileNode) {
        let indices = node.fileIndices
        if indices.allSatisfy(selectedIndices.contains) {
            selectedIndices.subtract(indices)
        } else {
            selectedIndices.formUnion(indices)
        }
        selectionChanged()
    }

    @objc private func selectEveryFile() {
        selectedIndices = Set(files.map(\.index))
        selectionChanged()
    }

    @objc private func deselectEveryFile() {
        selectedIndices.removeAll()
        selectionChanged()
    }

    private func selectionChanged() {
        // Keep the visible checkbox views and their key-view links intact.
        let rows = outline.rows(in: outline.visibleRect)
        for row in rows.location..<NSMaxRange(rows) {
            guard let checkbox = outline.view(atColumn: 0, row: row, makeIfNecessary: false) as? NonFocusableCheckbox,
                  let node = checkbox.fileNode else { continue }
            updateCheckbox(checkbox, for: node)
        }
        updateSummary()
        onSelectionChange?(!selectedIndices.isEmpty)
    }

    private func updateCheckbox(_ checkbox: NonFocusableCheckbox, for node: FileNode) {
        let indices = node.fileIndices
        let count = indices.count(where: selectedIndices.contains)
        checkbox.state = count == indices.count ? .on : count == 0 ? .off : .mixed
    }

    private func updateSummary() {
        let selectedSize = files.reduce(Int64(0)) { sum, file in
            sum + (selectedIndices.contains(file.index) ? file.length : 0)
        }
        let selected = Formatters.size(selectedSize)
        let total = Formatters.size(totalSize)
        summary.stringValue = selectedIndices.isEmpty
            ? String(localized: "\(selected) of \(total) selected. Select at least one file to download.")
            : String(localized: "\(selected) of \(total) selected")
        selectAll.isEnabled = selectedIndices.count != files.count
        deselectAll.isEnabled = !selectedIndices.isEmpty
    }
}

@MainActor
private final class AddFilesOutlineView: NSOutlineView {
    var onToggle: ((Int) -> Void)?

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 49, selectedRow >= 0 {
            onToggle?(selectedRow)
        } else {
            super.keyDown(with: event)
        }
    }
}
