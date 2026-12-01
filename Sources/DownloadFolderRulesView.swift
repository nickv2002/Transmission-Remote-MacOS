import AppKit

/// Ordered, per-profile working copy. Settings Apply/Revert owns persistence.
@MainActor
final class DownloadFolderRulesView: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    let view = NSStackView()
    private let table = NSTableView()
    private let add = NSButton()
    private let edit = NSButton()
    private let remove = NSButton()
    private let up = NSButton()
    private let down = NSButton()
    private var enabled = false
    private var revision = UUID()
    private(set) var rules: [DownloadFolderRule] = []
    var onChange: (() -> Void)?

    override init() {
        super.init()
        for (key, title, width) in [("match", String(localized: "Match"), 105.0), ("pattern", String(localized: "Pattern"), 72.0), ("folder", String(localized: "Server Folder"), 115.0)] {
            let column = NSTableColumn(identifier: .init(key))
            column.title = title
            column.width = width
            table.addTableColumn(column)
        }
        table.usesAlternatingRowBackgroundColors = true
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(editRule)
        table.setAccessibilityIdentifier("server-download-folder-rules")
        table.setAccessibilityLabel(String(localized: "Download Folder Rules"))

        let scroll = NSScrollView()
        scroll.borderType = .bezelBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = table
        scroll.widthAnchor.constraint(equalToConstant: 300).isActive = true
        scroll.heightAnchor.constraint(equalToConstant: 96).isActive = true

        let actions: [(NSButton, String, String, String, Selector)] = [
            (add, String(localized: "Add Rule…"), "add", "plus", #selector(addRule)),
            (edit, String(localized: "Edit Rule…"), "edit", "pencil", #selector(editRule)),
            (remove, String(localized: "Remove Rule"), "remove", "minus", #selector(removeRule)),
            (up, String(localized: "Move Up"), "up", "arrow.up", #selector(moveUp)),
            (down, String(localized: "Move Down"), "down", "arrow.down", #selector(moveDown)),
        ]
        for (button, title, id, symbol, action) in actions {
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            button.imagePosition = .imageOnly
            button.bezelStyle = .push
            button.target = self
            button.action = action
            button.toolTip = title
            button.setAccessibilityLabel(title)
            button.setAccessibilityIdentifier("server-download-rule-\(id)")
        }
        let buttons = NSStackView(views: actions.map { $0.0 })
        buttons.spacing = 4
        view.orientation = .vertical
        view.alignment = .leading
        view.spacing = 5
        view.addArrangedSubview(scroll)
        view.addArrangedSubview(buttons)
        updateButtons()
    }

    func load(_ rules: [DownloadFolderRule], enabled: Bool) {
        self.rules = rules
        self.enabled = enabled
        revision = UUID()
        table.deselectAll(nil)
        table.reloadData()
        updateButtons()
    }

    private var selectedIndex: Int? {
        rules.indices.contains(table.selectedRow) ? table.selectedRow : nil
    }

    private func updateButtons() {
        let index = selectedIndex
        add.isEnabled = enabled
        edit.isEnabled = enabled && index != nil
        remove.isEnabled = edit.isEnabled
        up.isEnabled = enabled && (index ?? 0) > 0
        down.isEnabled = enabled && index.map { $0 + 1 < rules.count } == true
    }

    private func changed(selecting index: Int) {
        revision = UUID()
        table.reloadData()
        if rules.indices.contains(index) {
            table.selectRowIndexes([index], byExtendingSelection: false)
            table.scrollRowToVisible(index)
        } else {
            table.deselectAll(nil)
        }
        updateButtons()
        onChange?()
    }

    @objc private func addRule() { showEditor(at: nil) }

    @objc private func editRule() {
        guard let index = selectedIndex else { return }
        showEditor(at: index)
    }

    @objc private func removeRule() {
        guard enabled, let index = selectedIndex else { return }
        rules.remove(at: index)
        changed(selecting: min(index, rules.count - 1))
    }

    @objc private func moveUp() { moveRule(by: -1) }
    @objc private func moveDown() { moveRule(by: 1) }

    private func moveRule(by offset: Int) {
        guard enabled, let index = selectedIndex, rules.indices.contains(index + offset) else { return }
        rules.swapAt(index, index + offset)
        changed(selecting: index + offset)
    }

    private func showEditor(at index: Int?) {
        guard enabled, let window = view.window, window.attachedSheet == nil else { return }
        let version = revision
        let editor = DownloadFolderRuleSheet(rule: index.map { rules[$0] })
        editor.present(on: window) { [weak self] rule in
            guard let self, revision == version else { return }
            if let index {
                rules[index] = rule
                changed(selecting: index)
            } else {
                rules.append(rule)
                changed(selecting: rules.count - 1)
            }
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rules.count }

    func tableViewSelectionDidChange(_ notification: Notification) { updateButtons() }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard rules.indices.contains(row), let key = tableColumn?.identifier.rawValue else { return nil }
        let rule = rules[row]
        let value: String
        switch key {
        case "match": value = rule.kind == .filename ? String(localized: "File Name Pattern") : String(localized: "File Extension")
        case "pattern": value = rule.pattern
        default: value = rule.folder
        }
        let cell = NSTextField(labelWithString: value)
        cell.lineBreakMode = .byTruncatingTail
        cell.toolTip = value
        return cell
    }
}

@MainActor
private final class DownloadFolderRuleSheet: NSObject, NSTextFieldDelegate {
    private let alert = NSAlert()
    private let kind = NSPopUpButton()
    private let pattern = NSTextField()
    private let folder = NSTextField()
    private let patternLabel = NSTextField(labelWithString: String(localized: "Pattern"))
    private let help = NSTextField(wrappingLabelWithString: "")
    private let validation = NSTextField(wrappingLabelWithString: "")
    private let confirm: NSButton

    init(rule: DownloadFolderRule?) {
        alert.messageText = rule == nil ? String(localized: "Add Folder Rule") : String(localized: "Edit Folder Rule")
        confirm = alert.addButton(withTitle: rule == nil ? String(localized: "Add") : String(localized: "Save"))
        super.init()

        confirm.setAccessibilityIdentifier("server-download-rule-confirm")
        let cancel = alert.addButton(withTitle: String(localized: "Cancel"))
        cancel.setAccessibilityIdentifier("server-download-rule-cancel")
        cancel.keyEquivalent = "\u{1b}"

        kind.addItems(withTitles: [String(localized: "File Name Pattern"), String(localized: "File Extension")])
        kind.selectItem(at: rule?.kind == .fileExtension ? 1 : 0)
        kind.target = self
        kind.action = #selector(kindChanged)
        kind.setAccessibilityIdentifier("server-download-rule-match")
        pattern.stringValue = rule?.pattern ?? ""
        folder.stringValue = rule?.folder ?? ""
        pattern.setAccessibilityIdentifier("server-download-rule-pattern")
        folder.setAccessibilityIdentifier("server-download-rule-folder")
        validation.setAccessibilityIdentifier("server-download-rule-validation")
        for field in [pattern, folder] {
            field.delegate = self
            field.cell?.usesSingleLineMode = true
        }
        help.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        help.textColor = .secondaryLabelColor
        validation.font = help.font
        validation.textColor = .secondaryLabelColor

        let matchLabel = NSTextField(labelWithString: String(localized: "Match"))
        let folderLabel = NSTextField(labelWithString: String(localized: "Server Folder"))
        for (input, label) in [(kind as NSControl, matchLabel), (pattern as NSControl, patternLabel), (folder as NSControl, folderLabel)] {
            input.setAccessibilityLabel(label.stringValue)
            input.setAccessibilityTitleUIElement(label)
        }
        let form = NSStackView(views: [matchLabel, kind, patternLabel, pattern, help, folderLabel, folder, validation])
        form.orientation = .vertical
        form.alignment = .leading
        form.spacing = 5
        let width: CGFloat = 350
        for control in [kind as NSView, pattern, help, folder, validation] {
            control.widthAnchor.constraint(equalToConstant: width).isActive = true
        }
        for caption in [help, validation] {
            caption.preferredMaxLayoutWidth = width
            caption.heightAnchor.constraint(equalToConstant: 33).isActive = true
        }
        kindChanged()
        form.frame = NSRect(origin: .zero, size: NSSize(width: width, height: form.fittingSize.height))
        alert.accessoryView = form
        alert.window.initialFirstResponder = pattern
    }

    private var rule: DownloadFolderRule {
        DownloadFolderRule(kind: kind.indexOfSelectedItem == 1 ? .fileExtension : .filename,
                           pattern: pattern.stringValue, folder: folder.stringValue)
    }

    func present(on window: NSWindow, completion: @escaping (DownloadFolderRule) -> Void) {
        alert.beginSheetModal(for: window) { [self] response in
            let candidate = rule
            if response == .alertFirstButtonReturn, candidate.isValid { completion(candidate) }
        }
    }

    @objc private func kindChanged() {
        let isExtension = rule.kind == .fileExtension
        patternLabel.stringValue = isExtension ? String(localized: "Extension") : String(localized: "Pattern")
        pattern.setAccessibilityLabel(patternLabel.stringValue)
        help.stringValue = isExtension ? String(localized: "Enter one extension, such as mkv.")
            : String(localized: "Use * for any text and ? for one character. The pattern matches the file name only.")
        validate()
    }

    private func validate() {
        let candidate = rule
        let issue = candidate.validationIssue
        confirm.isEnabled = issue == nil
        switch issue {
        case nil:
            validation.stringValue = ""
        case .folder:
            validation.stringValue = String(localized: "Enter an absolute folder path on the server.")
        case .pattern:
            validation.stringValue = candidate.kind == .fileExtension
                ? String(localized: "Enter a single file extension without wildcards.") : String(localized: "Enter a file name pattern without path separators.")
        }
    }

    func controlTextDidChange(_ obj: Notification) { validate() }
}
