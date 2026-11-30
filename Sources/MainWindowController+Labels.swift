import AppKit

extension MainWindowController {
    private struct LabelTarget: Sendable {
        let client: TransmissionClient
        let profileID: UUID
        let serverName: String
        let windowID: ObjectIdentifier
        let windowRevision: UUID
        let selectionRevision: UUID
        let hashes: [String]
    }

    static func addLabelMenuItems(to menu: NSMenu) {
        menu.addItem(withTitle: String(localized: "Add Label…"), action: #selector(addLabelSelected(_:)), keyEquivalent: "")
        menu.addItem(withTitle: String(localized: "Remove Label…"), action: #selector(removeLabelSelected(_:)), keyEquivalent: "")
    }

    func canEditLabels(from item: NSMenuItem) -> Bool {
        guard !isEditingLabels, labelClient != nil, window?.attachedSheet == nil else { return false }
        let selection = labelActionSelection(from: item)
        return !selection.isEmpty && selection.allSatisfy { !$0.hashString.isEmpty }
    }

    @objc func addLabelSelected(_ sender: NSMenuItem) { beginLabelEdit(from: sender, removing: false) }

    @objc func removeLabelSelected(_ sender: NSMenuItem) { beginLabelEdit(from: sender, removing: true) }

    private var labelClient: TransmissionClient? {
        refresh.session?.supportsLabels == true ? activeTorrentListClient : nil
    }

    private func labelActionSelection(from item: NSMenuItem) -> [Torrent] {
        item.menu === tableView.menu ? selectionForAction() : selectedTorrents
    }

    private func beginLabelEdit(from item: NSMenuItem, removing: Bool) {
        guard canEditLabels(from: item), let client = labelClient, let window else { return }
        let selection = labelActionSelection(from: item)
        let hashes = Set(selection.map(\.hashString))
        // A row context menu can act on a row outside the table selection.
        if hashes != Set(selectedTorrents.map(\.hashString)) { selectTorrents(withIds: Set(selection.map(\.id))) }
        let target = LabelTarget(client: client, profileID: refresh.activeServerConfig.id, serverName: refresh.currentServerName,
                                 windowID: ObjectIdentifier(window), windowRevision: mainWindowRevision,
                                 selectionRevision: labelSelectionRevision, hashes: hashes.sorted())
        isEditingLabels = true
        Task { [weak self] in
            guard let self else { return }
            defer {
                isEditingLabels = false
                setLabelOperationStatus(nil)
            }
            do {
                let counts: [TorrentLabel: Int]
                if removing {
                    setLabelOperationStatus(String(localized: "Checking labels…"))
                    let entries = try await client.fetchTorrentLabels(hashes: target.hashes)
                    guard checkLabelSelection(target) else { return }
                    counts = try Self.labelCounts(in: entries, hashes: hashes)
                    setLabelOperationStatus(nil)
                    guard !counts.isEmpty else {
                        showToast(String(localized: "The selected torrents have no labels to remove."))
                        return
                    }
                } else {
                    counts = [:]
                }
                guard window.attachedSheet == nil, checkLabelSelection(target) else { return }
                let sheet = TorrentLabelSheet(count: target.hashes.count, removalCounts: removing ? counts : nil)
                guard let action = await sheet.present(on: window), checkLabelSelection(target) else { return }
                setLabelOperationStatus(String(localized: "Updating labels…"))
                // Once confirmed, continue on the captured hashes even if a label
                // filter removes those rows from the current selection.
                let changed = try await TorrentLabelEditor.apply(action, service: client, hashes: target.hashes) { [weak self] in
                    self?.isLabelConnectionCurrent(target) == true
                }
                guard isLabelConnectionCurrent(target) else { return }
                refresh.refreshNow()
                if changed == 0, case .add = action { showToast(String(localized: "The selected torrents already have this label.")) }
            } catch let error as TorrentLabelEditError {
                showLabelEditError(error, for: target)
            } catch {
                guard isLabelConnectionCurrent(target) else { return }
                showLabelMessage(String(localized: "Couldn’t update labels"))
            }
        }
    }

    private static func labelCounts(in entries: [TorrentLabelEntry], hashes: Set<String>) throws -> [TorrentLabel: Int] {
        guard entries.count == hashes.count, Set(entries.map(\.hashString)) == hashes else {
            throw TorrentLabelEditError.selectionChanged
        }
        var counts: [TorrentLabel: Int] = [:]
        for entry in entries {
            guard let labels = entry.labels else { throw TorrentLabelEditError.unsupported }
            for label in Set(labels) { counts[label, default: 0] += 1 }
        }
        return counts
    }

    private func isLabelWindowCurrent(_ target: LabelTarget) -> Bool {
        window.map(ObjectIdentifier.init) == target.windowID && mainWindowRevision == target.windowRevision
    }

    private func isLabelConnectionCurrent(_ target: LabelTarget) -> Bool {
        isLabelWindowCurrent(target) && refresh.activeServerConfig.id == target.profileID
            && refresh.resolvedServer?.id == target.profileID && refresh.activeClient === target.client
    }

    private func checkLabelSelection(_ target: LabelTarget) -> Bool {
        guard isLabelConnectionCurrent(target) else { return false }
        guard labelSelectionRevision == target.selectionRevision,
              Set(selectedTorrents.map(\.hashString)) == Set(target.hashes) else {
            showToast(String(localized: "The selection changed. Open the label action again."))
            return false
        }
        return true
    }

    private func showLabelEditError(_ error: TorrentLabelEditError, for target: LabelTarget) {
        let sameConnection = isLabelConnectionCurrent(target)
        switch error {
        case .incomplete(let verified, let requested):
            guard isLabelWindowCurrent(target) else { return }
            if sameConnection { refresh.refreshNow() }
            if verified > 0 {
                let message = sameConnection
                    ? String(localized: "Verified the requested label state on \(verified) of \(requested) torrents.")
                    : String(localized: "Verified the requested label state on \(verified) of \(requested) torrents on \(target.serverName).")
                showLabelMessage(message, detail: String(localized: "Check the selection and try again."))
            } else {
                let message = sameConnection
                    ? String(localized: "Couldn’t verify label changes")
                    : String(localized: "Couldn’t verify label changes on \(target.serverName)")
                showLabelMessage(message, detail: String(localized: "Check the selected torrents before trying again."))
            }
        case .invalidLabel:
            if sameConnection { showLabelMessage(String(localized: "Couldn’t update labels"), detail: String(localized: "Enter a label.")) }
        case .unsupported:
            if sameConnection { showLabelMessage(String(localized: "Couldn’t update labels"), detail: String(localized: "The server didn’t return labels for the selected torrents.")) }
        case .selectionChanged:
            if sameConnection { showToast(String(localized: "The selection changed. Open the label action again.")) }
        }
    }

    private func showLabelMessage(_ title: String, detail: String = "") {
        guard let window else { return }
        guard window.attachedSheet == nil else {
            showToast(detail.isEmpty ? title : "\(title)\n\(detail)")
            return
        }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: String(localized: "OK"))
        alert.beginSheetModal(for: window)
    }
}

@MainActor
private final class TorrentLabelSheet: NSObject, NSTextFieldDelegate {
    private let alert = NSAlert()
    private let field = NSTextField()
    private let picker = NSPopUpButton()
    private let scope = NSTextField(wrappingLabelWithString: "")
    private let validation = NSTextField(labelWithString: "")
    private let selectedCount: Int
    private let choices: [(label: TorrentLabel, count: Int)]
    private let confirm: NSButton

    init(count: Int, removalCounts: [TorrentLabel: Int]?) {
        selectedCount = count
        choices = (removalCounts ?? [:]).map { ($0.key, $0.value) }.sorted { first, second in
            TorrentLabel.displayPrecedes(first.0, second.0)
        }
        let removing = removalCounts != nil
        alert.messageText = removing ? String(localized: "Remove Label") : String(localized: "Add Label")
        confirm = alert.addButton(withTitle: removing ? String(localized: "Remove") : String(localized: "Add"))
        super.init()

        confirm.setAccessibilityIdentifier("torrent-label-confirm")
        let cancel = alert.addButton(withTitle: String(localized: "Cancel"))
        cancel.setAccessibilityIdentifier("torrent-label-cancel")
        cancel.keyEquivalent = "\u{1b}"

        let width: CGFloat = 360
        let form = NSView(frame: NSRect(x: 0, y: 0, width: width, height: removing ? 88 : 101))
        let label = NSTextField(labelWithString: String(localized: "Label"))
        label.frame = NSRect(x: 0, y: removing ? 38 : 51, width: width, height: 18)
        scope.frame = NSRect(x: 0, y: removing ? 56 : 69, width: width, height: 32)
        scope.setAccessibilityIdentifier("torrent-label-scope")
        form.addSubview(scope)
        form.addSubview(label)

        let input: NSControl
        if removing {
            let titles = TorrentLabel.disambiguatedTitles(for: choices.map(\.label))
            for choice in choices {
                let title = titles[choice.label] ?? choice.label.name
                let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
                item.toolTip = title
                picker.menu?.addItem(item)
            }
            picker.selectItem(at: 0)
            picker.target = self
            picker.action = #selector(removalChoiceChanged)
            picker.setAccessibilityIdentifier("torrent-label-picker")
            input = picker
            removalChoiceChanged()
        } else {
            scope.stringValue = count == 1 ? String(localized: "Add this label to the selected torrent.")
                : String(localized: "Add this label to \(count) selected torrents.")
            field.delegate = self
            field.cell?.usesSingleLineMode = true
            field.setAccessibilityIdentifier("torrent-label-name")
            validation.frame = NSRect(x: 0, y: 3, width: width, height: 16)
            validation.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            validation.textColor = .secondaryLabelColor
            validation.setAccessibilityIdentifier("torrent-label-validation")
            form.addSubview(validation)
            input = field
            validateName()
        }
        input.frame = NSRect(x: 0, y: removing ? 9 : 24, width: width, height: 26)
        input.setAccessibilityLabel(String(localized: "Label"))
        input.setAccessibilityTitleUIElement(label)
        form.addSubview(input)
        alert.accessoryView = form
        alert.window.initialFirstResponder = input
    }

    func present(on window: NSWindow) async -> TorrentLabelAction? {
        await withCheckedContinuation { continuation in
            alert.beginSheetModal(for: window) { [self] response in
                continuation.resume(returning: response == .alertFirstButtonReturn ? action : nil)
            }
        }
    }

    private var action: TorrentLabelAction? {
        if !choices.isEmpty {
            let index = picker.indexOfSelectedItem
            return choices.indices.contains(index) ? .remove(choices[index].label) : nil
        }
        return TorrentLabelEditor.newLabel(from: field.stringValue).map { .add($0.name) }
    }

    private func validateName() {
        confirm.isEnabled = TorrentLabelEditor.newLabel(from: field.stringValue) != nil
        validation.stringValue = confirm.isEnabled ? "" : field.stringValue.utf8.contains(44)
            ? String(localized: "Remove commas from the label.") : String(localized: "Enter a label.")
    }

    @objc private func removalChoiceChanged() {
        let index = picker.indexOfSelectedItem
        confirm.isEnabled = choices.indices.contains(index)
        guard confirm.isEnabled else { return }
        picker.toolTip = picker.selectedItem?.title
        picker.setAccessibilityValue(picker.selectedItem?.title)
        let affected = choices[index].count
        scope.stringValue = selectedCount == 1 ? String(localized: "Remove this label from the selected torrent.")
            : String(localized: "Remove this label from \(affected) of \(selectedCount) selected torrents.")
    }

    func controlTextDidChange(_ obj: Notification) { validateName() }
}
