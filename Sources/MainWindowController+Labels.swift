import AppKit

/// Add / Remove Label… for the selected torrents, on a daemon that supports labels.
/// The poll carries labels only while something on screen shows them, so editing reads
/// them fresh from the server instead of trusting the list.
extension MainWindowController {
    var labelsAvailable: Bool { refresh.session?.supportsLabels == true }

    @objc func addLabelSelected(_ sender: Any?) { editLabels(sender, removing: false) }
    @objc func removeLabelSelected(_ sender: Any?) { editLabels(sender, removing: true) }

    private func editLabels(_ sender: Any?, removing: Bool) {
        let selected = selectionForAction(sender)
        guard labelsAvailable, !selected.isEmpty, let window, window.attachedSheet == nil,
              let client = refresh.activeClient else { return }
        let hashes = selected.map(\.hashString).filter { !$0.isEmpty }
        let server = refresh.activeServerConfig
        Task { @MainActor in
            do {
                let all = try await client.fetchLabels()
                guard isStillActive(server, otherwise: String(localized: "The server changed, so no labels were changed.")),
                      window.attachedSheet == nil else { return }
                presentLabelSheet(removing: removing, hashes: hashes, all: all, server: server, on: window)
            } catch {
                showError(error)
            }
        }
    }

    private func presentLabelSheet(removing: Bool, hashes: [String], all: [String: [String]],
                                   server: ServerConfig, on window: NSWindow) {
        let count = hashes.count
        let counts = TorrentLabels.counts(in: hashes.map { all[$0] ?? [] })
        let existing = counts.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        if removing && existing.isEmpty {
            showToast(String(localized: "The selected torrents have no labels to remove."))
            return
        }

        let alert = NSAlert()
        alert.messageText = removing ? String(localized: "Remove Label") : String(localized: "Add Label")
        alert.informativeText = String(localized: "Applies to the selected torrents.")
        alert.addButton(withTitle: removing ? String(localized: "Remove") : String(localized: "Add"))
        alert.addButton(withTitle: String(localized: "Cancel"))

        let popup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 300, height: 26))
        // Suggestions are every label in use on this server, not only the selection's.
        let field = Self.makeLabelField(suggestions: TorrentLabels.counts(in: all.values).keys.sorted {
            $0.localizedStandardCompare($1) == .orderedAscending
        })
        if removing {
            // Quoted so a count never reads as part of the name; counts only matter for several torrents.
            for label in existing {
                var title = "“\(label)”"
                if count > 1 { title += "  " + String(localized: "on \(counts[label] ?? 0) of \(count) selected") }
                popup.addItem(withTitle: title)
            }
            popup.setAccessibilityLabel(String(localized: "Label to remove"))
            alert.accessoryView = popup
        } else {
            alert.accessoryView = field
            alert.window.initialFirstResponder = field
        }

        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn, let self else { return }
            let change: TorrentLabels.Change
            if removing {
                guard existing.indices.contains(popup.indexOfSelectedItem) else { return }
                change = .remove(existing[popup.indexOfSelectedItem])
            } else {
                guard let label = TorrentLabels.normalized(field.stringValue) else {
                    self.showToast(String(localized: "A label can’t be empty or contain commas."))
                    return
                }
                change = .add(label)
            }
            self.applyLabelChange(change, hashes: hashes, server: server)
        }
    }

    /// A text field that completes as you type from the labels already in use ("si" offers
    /// "SICK") and still takes any new name.
    static func makeLabelField(suggestions: [String]) -> NSComboBox {
        let field = NSComboBox(frame: NSRect(x: 0, y: 0, width: 300, height: 26))
        field.completes = true
        field.addItems(withObjectValues: suggestions)
        field.placeholderString = String(localized: "Label")
        field.setAccessibilityLabel(String(localized: "Label"))
        return field
    }

    /// Plans from the labels as they are now, since they may have changed while the sheet was
    /// open, then writes one `torrent-set` per distinct result.
    private func applyLabelChange(_ change: TorrentLabels.Change, hashes: [String], server: ServerConfig) {
        guard isStillActive(server, otherwise: String(localized: "The server changed, so no labels were changed.")),
              let client = refresh.activeClient else { return }
        Task { @MainActor in
            do {
                let current = try await client.fetchLabels(hashes: hashes)
                let writes = TorrentLabels.plan(change, for: hashes.compactMap { hash in current[hash].map { (hash, $0) } })
                guard !writes.isEmpty else {
                    if case .add = change { showToast(String(localized: "The selected torrents already have this label.")) }
                    return
                }
                for write in writes { try await client.setLabels(write.labels, hashes: write.hashes) }
            } catch {
                showError(error)
            }
            refresh.refreshNow()
        }
    }
}
