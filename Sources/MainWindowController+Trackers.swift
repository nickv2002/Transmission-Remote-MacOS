import AppKit

/// The Trackers tab shows announce statistics and edits the selected torrent's
/// tracker list when the connected daemon supports it.
extension MainWindowController {
    /// Identity changes when the user leaves this torrent, even if they return
    /// before a sheet or a network request finishes.
    final class TrackerTarget {
        let torrentID: Int
        let hash: String
        let profileID: UUID
        let client: TransmissionClient

        init(torrent: Torrent, profileID: UUID, client: TransmissionClient) {
            self.torrentID = torrent.id
            self.hash = torrent.hashString
            self.profileID = profileID
            self.client = client
        }

        func matches(torrent: Torrent, profileID: UUID, client: TransmissionClient) -> Bool {
            torrentID == torrent.id && hash == torrent.hashString
                && self.profileID == profileID && self.client === client
        }
    }

    enum TrackerColumn: String, CaseIterable {
        case name, source, status, updateIn, seeds, leechers

        var title: String {
            switch self {
            case .name: return String(localized: "Tracker")
            case .source: return String(localized: "Source")
            case .status: return String(localized: "Status")
            case .updateIn: return String(localized: "Update In")
            case .seeds: return String(localized: "Seeds")
            case .leechers: return String(localized: "Leechers")
            }
        }

        var width: CGFloat {
            switch self {
            case .name: return 260
            case .source: return 62
            case .status: return 200
            case .updateIn: return 80
            case .seeds, .leechers: return 70
            }
        }

        var isNumeric: Bool { self == .updateIn || self == .seeds || self == .leechers }

        var identifier: NSUserInterfaceItemIdentifier { .init(rawValue) }
    }

    // MARK: - Building

    private static let trackersColumnWidthsKey = "TrackersColumnWidths"

    func buildTrackersTab() -> NSView {
        for column in TrackerColumn.allCases {
            let col = NSTableColumn(identifier: column.identifier)
            col.title = column.title
            col.width = max(column.width, col.headerCell.cellSize.width + 12)
            if TrackerSortKey(rawValue: column.rawValue) != nil {
                col.sortDescriptorPrototype = NSSortDescriptor(key: column.rawValue, ascending: true)
            }
            trackersTable.addTableColumn(col)
        }
        restoreTrackersColumnWidths()
        NotificationCenter.default.addObserver(self, selector: #selector(trackersColumnResized(_:)),
                                               name: NSTableView.columnDidResizeNotification,
                                               object: trackersTable)

        trackersTable.usesAlternatingRowBackgroundColors = true
        trackersTable.allowsMultipleSelection = true
        trackersTable.rowHeight = 20
        trackersTable.dataSource = self
        trackersTable.delegate = self
        trackersTable.setAccessibilityIdentifier("torrent-trackers-table")

        // Redraw the Update In countdown between polls.
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tickTrackerCountdown() }
        }
        RunLoop.main.add(timer, forMode: .common)
        trackersCountdownTimer = timer

        let scroll = NSScrollView()
        scroll.documentView = trackersTable
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true

        let actions: [(NSButton, String, Selector, String)] = [
            (addTrackerButton, String(localized: "Add Tracker…"), #selector(addTracker), "torrent-trackers-add"),
            (editTrackerButton, String(localized: "Edit Tracker…"), #selector(editTracker), "torrent-trackers-edit"),
            (removeTrackerButton, String(localized: "Remove Tracker…"), #selector(removeTracker), "torrent-trackers-remove"),
        ]
        for (button, title, action, identifier) in actions {
            button.title = title
            button.bezelStyle = .push
            button.controlSize = .small
            button.target = self
            button.action = action
            button.setAccessibilityIdentifier(identifier)
        }
        trackerActionStatus.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        trackerActionStatus.textColor = .secondaryLabelColor
        trackerActionStatus.lineBreakMode = .byTruncatingTail
        trackerActionStatus.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        trackerActionStatus.setAccessibilityIdentifier("torrent-trackers-status")

        let footer = NSStackView(views: actions.map { $0.0 } + [trackerActionStatus])
        footer.alignment = .centerY
        footer.spacing = 8
        let separator = NSBox()
        separator.boxType = .separator
        let view = NSView()
        for child in [scroll, separator, footer] {
            child.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(child)
        }
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: view.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: separator.topAnchor),
            separator.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            separator.heightAnchor.constraint(equalToConstant: 1),
            separator.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -4),
            footer.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 8),
            footer.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -8),
            footer.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -4),
        ])
        updateTrackerActions()
        return view
    }

    /// Re-render just the Update In column from the already-fetched data.
    private func tickTrackerCountdown() {
        guard !displayedTrackers.isEmpty, trackersTable.window?.isVisible == true,
              let col = trackersTable.tableColumns.firstIndex(where: { $0.identifier == TrackerColumn.updateIn.identifier })
        else { return }
        trackersTable.reloadData(forRowIndexes: IndexSet(0..<trackersTable.numberOfRows),
                                 columnIndexes: IndexSet(integer: col))
    }

    private func restoreTrackersColumnWidths() {
        guard let dict = UserDefaults.standard.dictionary(forKey: Self.trackersColumnWidthsKey) else { return }
        for col in trackersTable.tableColumns {
            if let width = dict[col.identifier.rawValue] as? CGFloat {
                col.width = width
            }
        }
    }

    @objc private func trackersColumnResized(_ notification: Notification) {
        var dict: [String: CGFloat] = [:]
        for col in trackersTable.tableColumns {
            dict[col.identifier.rawValue] = col.width
        }
        UserDefaults.standard.set(dict, forKey: Self.trackersColumnWidthsKey)
    }

    // MARK: - Fetching

    private func trackerSelection() -> (torrent: Torrent, profileID: UUID, client: TransmissionClient)? {
        guard detailTabView.selectedTabViewItem?.identifier as? String == "trackers" else { return nil }
        let selection = selectedTorrents
        let profileID = refresh.activeServerConfig.id
        guard selection.count == 1, let torrent = selection.first, !torrent.hashString.isEmpty,
              let client = refresh.activeClient,
              trackersSourceClient === client, refresh.resolvedServer?.id == profileID else { return nil }
        return (torrent, profileID, client)
    }

    private func isCurrentTrackerTarget(_ target: TrackerTarget) -> Bool {
        guard trackerTarget === target, let selection = trackerSelection() else { return false }
        return target.matches(torrent: selection.torrent, profileID: selection.profileID, client: selection.client)
    }

    func invalidateTrackerSelectionIfNeeded() {
        guard let target = trackerTarget, !isCurrentTrackerTarget(target) else { return }
        trackersFetchTask?.cancel()
        trackersFetchTask = nil
        trackerTarget = nil
        trackerListURLs = nil
        trackerListWasRead = false
        trackerActionMessage = nil
        trackersTable.deselectAll(nil)
        trackers = []
        reloadTrackersData()
        updateTrackersTabLabel()
    }

    /// Only fetch the visible tab for a single selected torrent.
    func loadTrackersIfNeeded() {
        invalidateTrackerSelectionIfNeeded()
        guard let selection = trackerSelection(), trackersFetchTask == nil else { return }
        let target = trackerTarget ?? TrackerTarget(torrent: selection.torrent, profileID: selection.profileID,
                                                   client: selection.client)
        trackerTarget = target
        updateTrackerActions()
        guard trackerMutationTarget !== target else { return }
        let includeTrackerList = refresh.session?.supportsTrackerList == true
        trackersFetchTask = Task { [weak self] in
            defer {
                if !Task.isCancelled, self?.trackerTarget === target { self?.trackersFetchTask = nil }
            }
            do {
                let entry = try await target.client.fetchTrackers(hash: target.hash, includeTrackerList: includeTrackerList)
                guard !Task.isCancelled, let self, self.isCurrentTrackerTarget(target) else { return }
                trackers = entry?.trackerStats ?? []
                trackerListURLs = entry?.trackerList.map { Set(TrackerListText.tiers($0).joined()) }
                trackerListWasRead = entry != nil
                reloadTrackersData()
                updateTrackersTabLabel()
            } catch {
                // The main list poll surfaces connection errors.
            }
        }
    }

    // MARK: - Tracker actions

    private enum TrackerSource {
        case torrent, server

        var title: String {
            switch self {
            case .torrent: String(localized: "Torrent")
            case .server: String(localized: "Server")
            }
        }
    }

    private func trackerSource(for announce: String) -> TrackerSource? {
        if let trackerListURLs { return trackerListURLs.contains(announce) ? .torrent : .server }
        // Transmission introduced server-wide default trackers with RPC 17.
        if let capabilities = refresh.session?.capabilities, capabilities.isKnown, !capabilities.supportsTrackerList {
            return .torrent
        }
        return nil
    }

    private var editableTrackerURL: String? {
        guard trackersTable.selectedRowIndexes.count == 1,
              displayedTrackers.indices.contains(trackersTable.selectedRow) else { return nil }
        let announce = displayedTrackers[trackersTable.selectedRow].announce
        return trackerListURLs?.contains(announce) == true ? announce : nil
    }

    private static let trackerEditingUnsupported = String(localized: "Editing trackers needs Transmission 4.0 or later.")

    func updateTrackerActions() {
        let canEdit = trackerTarget != nil && trackerListURLs != nil && trackerMutationTarget == nil
        addTrackerButton.isEnabled = canEdit
        editTrackerButton.isEnabled = canEdit && editableTrackerURL != nil
        removeTrackerButton.isEnabled = editTrackerButton.isEnabled
        let message: String
        if trackerTarget == nil {
            message = ""
        } else if trackerMutationTarget != nil {
            message = String(localized: "Updating trackers…")
        } else if let trackerActionMessage {
            message = trackerActionMessage
        } else if refresh.session?.supportsTrackerList == false || (trackerListWasRead && trackerListURLs == nil) {
            message = Self.trackerEditingUnsupported
        } else {
            message = ""
        }
        trackerActionStatus.stringValue = message
        trackerActionStatus.toolTip = message.isEmpty ? nil : message
    }

    @objc private func addTracker() { promptForTrackerURL(replacing: nil) }

    @objc private func editTracker() {
        guard let announce = editableTrackerURL else { return }
        promptForTrackerURL(replacing: announce)
    }

    private func promptForTrackerURL(replacing announce: String?) {
        guard let target = trackerTarget, isCurrentTrackerTarget(target), let trackerListURLs,
              trackerMutationTarget == nil, let window, window.attachedSheet == nil else { return }
        let sheet = TrackerURLSheet(announce: announce, existing: trackerListURLs)
        sheet.begin(on: window) { [weak self] value in
            let action: TrackerRowAction = announce.map { .replace(announce: $0, with: value) } ?? .add(value)
            self?.applyTrackerAction(action, to: target)
        }
    }

    @objc private func removeTracker() {
        guard let target = trackerTarget, isCurrentTrackerTarget(target),
              let announce = editableTrackerURL, trackerMutationTarget == nil,
              let window, window.attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "Remove this tracker?")
        alert.informativeText = String(localized: "“\(announce)” will be removed from this torrent.")
        let cancel = alert.addButton(withTitle: String(localized: "Cancel"))
        cancel.setAccessibilityIdentifier("torrent-tracker-cancel")
        let remove = alert.addButton(withTitle: String(localized: "Remove"))
        remove.setAccessibilityIdentifier("torrent-tracker-confirm")
        remove.keyEquivalent = ""
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertSecondButtonReturn else { return }
            self?.applyTrackerAction(.remove(announce: announce), to: target)
        }
    }

    private func applyTrackerAction(_ action: TrackerRowAction, to target: TrackerTarget) {
        guard trackerMutationTarget == nil, isCurrentTrackerTarget(target) else { return }
        trackerMutationTarget = target
        trackerActionMessage = nil
        trackerListURLs = nil
        trackerListWasRead = false
        trackersFetchTask?.cancel()
        trackersFetchTask = nil
        updateTrackerActions()
        Task { [weak self] in
            var message: String?
            do {
                try await TrackerRowEditor.apply(action, service: target.client, hash: target.hash) { [weak self] in
                    self?.isCurrentTrackerTarget(target) == true
                }
            } catch let error as TrackerRowEditError {
                switch error {
                case .unsupported:
                    message = Self.trackerEditingUnsupported
                case .staleTracker, .conflict:
                    message = String(localized: "Trackers changed on the server. Check the current list and try again.")
                case .invalidURL:
                    message = TrackerURLSheet.invalidURLMessage
                case .duplicateURL:
                    message = TrackerURLSheet.duplicateURLMessage
                case .tierConflict:
                    message = String(localized: "Another tracker group already uses this host and path. Enter a URL with a different host or path.")
                case .unverified:
                    message = String(localized: "Couldn’t verify tracker changes. Check the tracker list before trying again.")
                case .targetChanged:
                    break
                }
            } catch {
                message = String(localized: "Couldn’t update trackers")
            }
            guard let self else { return }
            trackerMutationTarget = nil
            if isCurrentTrackerTarget(target) {
                trackerActionMessage = message
            }
            loadTrackersIfNeeded()
            updateTrackerActions()
        }
    }

    /// "Trackers (N)" while a torrent's trackers are loaded, plain "Trackers" otherwise.
    private func updateTrackersTabLabel() {
        guard let item = detailTabView.tabViewItems.first(where: { ($0.identifier as? String) == "trackers" }) else { return }
        item.label = !trackers.isEmpty ? String(localized: "Trackers (\(trackers.count))") : String(localized: "Trackers")
    }

    /// Re-derive the sorted display, preserving the selected announce URLs and focus.
    private func reloadTrackersData() {
        let selectedURLs = Set(trackersTable.selectedRowIndexes.compactMap { row in
            displayedTrackers.indices.contains(row) ? displayedTrackers[row].announce : nil
        })
        let restoreFocus = window?.firstResponder === trackersTable
        let descriptor = trackersTable.sortDescriptors.first
        let key = descriptor?.key.flatMap(TrackerSortKey.init(rawValue:))
        displayedTrackers = TrackerSortKey.sorted(trackers, by: key, ascending: descriptor?.ascending ?? true)
        trackersTable.reloadData()
        let rows = IndexSet(displayedTrackers.indices.filter { selectedURLs.contains(displayedTrackers[$0].announce) })
        if rows != trackersTable.selectedRowIndexes {
            trackersTable.selectRowIndexes(rows, byExtendingSelection: false)
        }
        if restoreFocus { window?.makeFirstResponder(trackersTable) }
        updateTrackerActions()
    }

    /// Re-sort after a header click. Clicks cycle ascending → descending →
    /// unsorted (the daemon's order), mirroring the Peers and Files tabs.
    func trackersSortDescriptorsDidChange(from old: [NSSortDescriptor]) {
        if HeaderSortCycle.shouldClear(oldKey: old.first?.key, oldAscending: old.first?.ascending,
                                       newKey: trackersTable.sortDescriptors.first?.key,
                                       newAscending: trackersTable.sortDescriptors.first?.ascending) {
            trackersTable.sortDescriptors = []  // re-enters via the delegate and re-sorts
            return
        }
        reloadTrackersData()
    }

    // MARK: - Cell construction

    /// The `tableView(_:viewFor:row:)` body for the trackers table.
    func trackerCell(for tableColumn: NSTableColumn?, tracker: TrackerStatsInfo) -> NSView? {
        guard let tableColumn, let column = TrackerColumn(rawValue: tableColumn.identifier.rawValue) else { return nil }

        let id = NSUserInterfaceItemIdentifier("TrackerTextCell")
        let cell = (trackersTable.makeView(withIdentifier: id, owner: self) as? NSTableCellView) ?? {
            let c = NSTableCellView()
            let tf = NSTextField(labelWithString: "")
            tf.translatesAutoresizingMaskIntoConstraints = false
            tf.lineBreakMode = .byTruncatingTail
            tf.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            c.addSubview(tf)
            c.textField = tf
            c.identifier = id
            NSLayoutConstraint.activate([
                tf.leadingAnchor.constraint(equalTo: c.leadingAnchor, constant: 4),
                tf.trailingAnchor.constraint(equalTo: c.trailingAnchor, constant: -4),
                tf.centerYAnchor.constraint(equalTo: c.centerYAnchor),
            ])
            return c
        }()

        let value: String
        switch column {
        case .name: value = tracker.announce
        case .source: value = trackerSource(for: tracker.announce)?.title ?? "—"
        case .status: value = tracker.statusText
        case .updateIn: value = tracker.updateInText()
        case .seeds: value = tracker.seedsText
        case .leechers: value = tracker.leechersText
        }
        cell.textField?.stringValue = value
        cell.textField?.setAccessibilityValue(value)
        cell.textField?.alignment = column.isNumeric ? .right : .left
        cell.textField?.toolTip = column == .status || column == .name ? value : nil
        return cell
    }
}

@MainActor
private final class TrackerURLSheet: NSObject, NSTextFieldDelegate {
    static let invalidURLMessage = String(localized: "Enter an HTTP, HTTPS, or UDP tracker URL.")
    static let duplicateURLMessage = String(localized: "This torrent already has that tracker.")

    private let alert = NSAlert()
    private let field = NSTextField()
    private let validation = NSTextField(labelWithString: "")
    private let original: String?
    private let existing: Set<String>
    private let confirm: NSButton

    init(announce: String?, existing: Set<String>) {
        original = announce
        self.existing = existing
        alert.messageText = announce == nil ? String(localized: "Add Tracker") : String(localized: "Edit Tracker")
        confirm = alert.addButton(withTitle: announce == nil ? String(localized: "Add") : String(localized: "Save"))
        super.init()

        confirm.setAccessibilityIdentifier("torrent-tracker-confirm")
        let cancel = alert.addButton(withTitle: String(localized: "Cancel"))
        cancel.setAccessibilityIdentifier("torrent-tracker-cancel")
        cancel.keyEquivalent = "\u{1b}"

        let label = NSTextField(labelWithString: String(localized: "Tracker URL"))
        field.stringValue = announce ?? ""
        field.delegate = self
        field.cell?.usesSingleLineMode = true
        field.setAccessibilityIdentifier("torrent-tracker-url")
        field.setAccessibilityLabel(String(localized: "Tracker URL"))
        field.setAccessibilityTitleUIElement(label)
        validation.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        validation.textColor = .secondaryLabelColor
        validation.setAccessibilityIdentifier("torrent-tracker-validation")

        let width: CGFloat = 340
        let form = NSView(frame: NSRect(x: 0, y: 0, width: width, height: 70))
        label.frame = NSRect(x: 0, y: 49, width: width, height: 18)
        field.frame = NSRect(x: 0, y: 24, width: width, height: 22)
        validation.frame = NSRect(x: 0, y: 3, width: width, height: 16)
        for view in [label, field, validation] { form.addSubview(view) }
        alert.accessoryView = form
        alert.window.initialFirstResponder = field
        updateValidation()
    }

    func begin(on window: NSWindow, completion: @escaping (String) -> Void) {
        alert.beginSheetModal(for: window) { [self] response in
            guard response == .alertFirstButtonReturn, updateValidation() else { return }
            completion(url)
        }
    }

    private var url: String { field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) }

    @discardableResult
    private func updateValidation() -> Bool {
        let value = url
        if value.isEmpty || value == original {
            validation.stringValue = ""
            confirm.isEnabled = false
        } else if !TrackerListText.isValidURL(value) {
            validation.stringValue = Self.invalidURLMessage
            confirm.isEnabled = false
        } else if existing.contains(value) {
            validation.stringValue = Self.duplicateURLMessage
            confirm.isEnabled = false
        } else {
            validation.stringValue = ""
            confirm.isEnabled = true
        }
        return confirm.isEnabled
    }

    func controlTextDidChange(_ obj: Notification) { updateValidation() }
}
