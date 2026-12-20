import AppKit

/// Add / Remove Label… for the selected torrents. Only reachable while labels are on
/// (`showLabels`) and the daemon supports them.
extension MainWindowController {
    var labelsAvailable: Bool { showLabels && refresh.session?.supportsLabels == true }

    @objc func addLabelSelected(_ sender: Any?) { editLabels(sender, removing: false) }
    @objc func removeLabelSelected(_ sender: Any?) { editLabels(sender, removing: true) }

    private func editLabels(_ sender: Any?, removing: Bool) {
        let selected = selectionForAction(sender)
        guard labelsAvailable, !selected.isEmpty, let window, window.attachedSheet == nil else { return }
        let hashes = Set(selected.map(\.hashString))
        let server = refresh.activeServerConfig

        let alert = NSAlert()
        alert.messageText = removing ? String(localized: "Remove Label") : String(localized: "Add Label")
        alert.informativeText = String(localized: "Applies to the selected torrents.")
        alert.addButton(withTitle: removing ? String(localized: "Remove") : String(localized: "Add"))
        alert.addButton(withTitle: String(localized: "Cancel"))

        let field = Self.makeLabelField(suggestions: TorrentLabels.counts(in: torrents).keys.sorted {
            $0.localizedStandardCompare($1) == .orderedAscending
        })
        let popup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 300, height: 26))
        let counts = TorrentLabels.counts(in: selected)
        let count = selected.count
        let existing = counts.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        if removing {
            guard !existing.isEmpty else { showToast(String(localized: "The selected torrents have no labels to remove.")); return }
            // Quoted so a count never reads as part of the name; counts only matter for several torrents.
            for label in existing {
                var title = "“\(label)”"
                if count > 1 { title += "  " + String(localized: "on \(counts[label] ?? 0) of \(count) selected") }
                popup.addItem(withTitle: title)
            }
            popup.setAccessibilityLabel(String(localized: "Label to remove"))
            alert.accessoryView = popup
        } else {
            // Suggest every label in use on this server, not only the selection's.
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

    /// Plans from the torrents' labels as they are now, since a poll may have changed them
    /// while the sheet was open, then writes one `torrent-set` per distinct result.
    private func applyLabelChange(_ change: TorrentLabels.Change, hashes: Set<String>, server: ServerConfig) {
        guard isStillActive(server, otherwise: String(localized: "The server changed, so no labels were changed.")),
              let client = refresh.activeClient else { return }
        let writes = TorrentLabels.plan(change, for: torrents.filter { hashes.contains($0.hashString) })
        guard !writes.isEmpty else {
            if case .add = change { showToast(String(localized: "The selected torrents already have this label.")) }
            return
        }
        Task { @MainActor in
            do {
                for write in writes { try await client.setLabels(write.labels, hashes: write.hashes) }
                refresh.refreshNow()
            } catch {
                showError(error)
                refresh.refreshNow()
            }
        }
    }
}
