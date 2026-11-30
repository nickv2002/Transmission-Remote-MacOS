import AppKit

/// The Peers tab of the detail pane: a flat, sortable table of the selected
/// torrent's connected peers — address, client, flags, progress, and transfer
/// rates, with optional hostnames and countries.
///
/// Fetched on demand per selected torrent, like the Files tab: only while the
/// tab is visible and exactly one torrent is selected, refreshed on each poll
/// with the selection (by peer identity) and focus preserved across reloads.
extension MainWindowController {
    struct PeerTarget: Equatable {
        let profileID: UUID
        let hash: String
        let client: TransmissionClient

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.profileID == rhs.profileID && lhs.hash == rhs.hash && lhs.client === rhs.client
        }
    }

    /// Column identifiers for the peers table. Raw values double as
    /// `PeerSortKey`s (which are the `NSSortDescriptor` keys).
    enum PeerColumn: String, CaseIterable {
        case address, hostname, country, client, flags, progress, down, up

        var title: String {
            switch self {
            case .address: return String(localized: "Address")
            case .hostname: return String(localized: "Hostname")
            case .country: return String(localized: "Country")
            case .client: return String(localized: "Client")
            case .flags: return String(localized: "Flags")
            case .progress: return String(localized: "Progress")
            case .down: return String(localized: "↓ Speed")
            case .up: return String(localized: "↑ Speed")
            }
        }

        var width: CGFloat {
            switch self {
            case .address: return 140
            case .hostname: return 200
            case .country: return 70
            case .client: return 150
            case .flags: return 70
            case .progress: return 90
            case .down, .up: return 80
            }
        }

        var identifier: NSUserInterfaceItemIdentifier { .init(rawValue) }
    }

    // MARK: - Building

    private static let peersColumnWidthsKey = "PeersColumnWidths"

    func buildPeersTable() -> NSScrollView {
        for column in PeerColumn.allCases {
            let col = NSTableColumn(identifier: column.identifier)
            col.title = column.title
            col.width = column.width
            col.sortDescriptorPrototype = NSSortDescriptor(key: column.rawValue, ascending: true)
            col.isHidden = (column == .country && !showPeerCountry) || (column == .hostname && !showPeerHostnames)
            peersTable.addTableColumn(col)
        }
        restorePeersColumnWidths()
        NotificationCenter.default.addObserver(self, selector: #selector(geoIPDatabaseChanged),
                                               name: .geoIPDatabaseDidChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(peersColumnResized(_:)),
                                               name: NSTableView.columnDidResizeNotification,
                                               object: peersTable)

        peersTable.usesAlternatingRowBackgroundColors = true
        peersTable.allowsMultipleSelection = true
        peersTable.columnAutoresizingStyle = .noColumnAutoresizing
        peersTable.rowHeight = 20
        peersTable.dataSource = self
        peersTable.delegate = self
        peerHostnameResolver.onChange = { [weak self] address, hostname in
            self?.peerHostnameChanged(address, hostname: hostname)
        }

        let scroll = NSScrollView()
        scroll.documentView = peersTable
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        if showPeerCountry { GeoIPStore.shared.loadIfPresent() }
        return scroll
    }

    private func restorePeersColumnWidths() {
        guard let dict = UserDefaults.standard.dictionary(forKey: Self.peersColumnWidthsKey) else { return }
        for col in peersTable.tableColumns {
            if let width = dict[col.identifier.rawValue] as? CGFloat {
                col.width = width
            }
        }
    }

    /// Show or hide the Country column to match the setting, loading the saved
    /// database when it's on (downloading is Settings' job, never implicit here).
    func applyPeerCountrySetting() {
        peersTable.tableColumn(withIdentifier: PeerColumn.country.identifier)?.isHidden = !showPeerCountry
        if showPeerCountry { GeoIPStore.shared.loadIfPresent() }
        geoIPDatabaseChanged()
    }

    func applyPeerHostnameSetting() {
        peersTable.tableColumn(withIdentifier: PeerColumn.hostname.identifier)?.isHidden = !showPeerHostnames
        invalidatePeerSelectionIfNeeded()
        peers = annotated(peers)
        updatePeerHostnameAddresses()
        if !showPeerHostnames, peersTable.sortDescriptors.contains(where: { $0.key == PeerColumn.hostname.rawValue }) {
            peersTable.sortDescriptors = peersTable.sortDescriptors.filter { $0.key != PeerColumn.hostname.rawValue }
        } else {
            reloadPeersData()
        }
    }

    @objc private func geoIPDatabaseChanged() {
        peers = annotated(peers)
        reloadPeersData()
    }

    private func annotated(_ list: [TorrentPeer]) -> [TorrentPeer] {
        let store = GeoIPStore.shared
        return list.map { peer in
            var p = peer
            p.countryCode = showPeerCountry ? (store.country(for: peer.address) ?? "") : ""
            p.hostname = showPeerHostnames ? peerHostnameResolver.cachedHostname(for: peer.address) : nil
            return p
        }
    }

    private func updatePeerHostnameAddresses() {
        peerHostnameResolver.updateAddresses(showPeerHostnames && peersTarget != nil ? peers.map(\.address) : [])
    }

    private func peerHostnameChanged(_ address: String, hostname: String?) {
        guard showPeerHostnames, let peersTarget, peersTarget == currentPeerTarget() else { return }
        var changed = false
        for index in peers.indices where peers[index].address == address && peers[index].hostname != hostname {
            peers[index].hostname = hostname
            changed = true
        }
        if changed { reloadPeersData() }
    }

    @objc private func peersColumnResized(_ notification: Notification) {
        var dict: [String: CGFloat] = [:]
        for col in peersTable.tableColumns {
            dict[col.identifier.rawValue] = col.width
        }
        UserDefaults.standard.set(dict, forKey: Self.peersColumnWidthsKey)
    }

    // MARK: - Fetching

    private func currentPeerTarget() -> PeerTarget? {
        guard !NSApp.isHidden, window?.isVisible == true, window?.isMiniaturized == false,
              !detailTabView.isHiddenOrHasHiddenAncestor,
              (detailTabView.superview as? NSSplitView)?.isSubviewCollapsed(detailTabView) != true,
              detailTabView.selectedTabViewItem?.identifier as? String == "peers",
              let client = activeTorrentListClient else { return nil }
        let selection = selectedTorrents
        guard selection.count == 1, let torrent = selection.first, !torrent.hashString.isEmpty else { return nil }
        return PeerTarget(profileID: refresh.activeServerConfig.id, hash: torrent.hashString, client: client)
    }

    @objc func synchronizePeerVisibility() {
        if peersTarget != currentPeerTarget() { loadPeersIfNeeded() }
    }

    func invalidatePeerSelectionIfNeeded() {
        if let peersTarget, peersTarget != currentPeerTarget() { clearPeers() }
    }

    func clearPeers() {
        guard peersTarget != nil else { return }
        peersFetchTask?.cancel()
        peersFetchTask = nil
        peersTarget = nil
        peerHostnameResolver.updateAddresses([])
        peers = []
        peersTable.deselectAll(nil)
        reloadPeersData()
        updatePeersTabLabel()
    }

    /// Refresh only the visible Peers tab for the current single torrent.
    func loadPeersIfNeeded() {
        let current = currentPeerTarget()
        if peersTarget != current { clearPeers() }
        guard let target = current, peersFetchTask == nil else { return }
        peersTarget = target
        peersFetchTask = Task { [weak self] in
            defer { if !Task.isCancelled { self?.peersFetchTask = nil } }
            guard !Task.isCancelled else { return }
            do {
                let fetched = try await target.client.fetchPeers(hash: target.hash)
                guard !Task.isCancelled, let self, target == currentPeerTarget() else { return }
                peers = annotated(fetched)
                updatePeerHostnameAddresses()
                reloadPeersData()
                updatePeersTabLabel()
            } catch {
                // Silent: the list poll surfaces connection errors already.
            }
        }
    }

    /// "Peers (N)" while a torrent's peers are loaded, plain "Peers" otherwise.
    private func updatePeersTabLabel() {
        guard let item = detailTabView.tabViewItems.first(where: { ($0.identifier as? String) == "peers" }) else { return }
        item.label = peers.isEmpty ? String(localized: "Peers") : String(localized: "Peers (\(peers.count))")
    }

    /// Re-derive `displayedPeers` from `peers` (the daemon's order, or the
    /// header sort) and reload, restoring focus — `reloadData()` can steal
    /// it, same as the Files tab's `reloadFilesData`.
    private func reloadPeersData() {
        let restoreFocus = window?.firstResponder === peersTable
        let selectedIDs = Set(peersTable.selectedRowIndexes.compactMap { row in
            displayedPeers.indices.contains(row) ? displayedPeers[row].id : nil
        })
        let descriptor = peersTable.sortDescriptors.first
        let key = descriptor?.key.flatMap(PeerSortKey.init(rawValue:))
        displayedPeers = PeerSortKey.sorted(peers, by: key, ascending: descriptor?.ascending ?? true)
        peersTable.reloadData()
        let rows = rowsToReselect(ids: selectedIDs, in: displayedPeers)
        if rows != peersTable.selectedRowIndexes {
            peersTable.selectRowIndexes(rows, byExtendingSelection: false)
        }
        if restoreFocus { window?.makeFirstResponder(peersTable) }
    }

    /// Re-sort after the user clicks a column header. Header clicks cycle
    /// ascending → descending → unsorted (back to the daemon's order),
    /// mirroring the Files tab, since AppKit never clears a descriptor on its
    /// own.
    func peersSortDescriptorsDidChange(from old: [NSSortDescriptor]) {
        if HeaderSortCycle.shouldClear(oldKey: old.first?.key, oldAscending: old.first?.ascending,
                                       newKey: peersTable.sortDescriptors.first?.key,
                                       newAscending: peersTable.sortDescriptors.first?.ascending) {
            peersTable.sortDescriptors = []  // re-enters via the delegate and re-sorts
            return
        }
        reloadPeersData()
    }

    // MARK: - Cell construction

    /// The `tableView(_:viewFor:row:)` body for the peers table: render one
    /// peer for one column.
    func peerCell(for tableColumn: NSTableColumn?, peer: TorrentPeer) -> NSView? {
        guard let tableColumn, let column = PeerColumn(rawValue: tableColumn.identifier.rawValue) else { return nil }

        if column == .progress {
            let cell = (peersTable.makeView(withIdentifier: ProgressCellView.reuseIdentifier, owner: self) as? ProgressCellView)
                ?? {
                    let c = ProgressCellView()
                    c.identifier = ProgressCellView.reuseIdentifier
                    return c
                }()
            cell.configure(fraction: peer.progress,
                           color: peer.progress >= 1 ? .systemGreen : .controlAccentColor)
            return cell
        }

        // address / client / flags / rates: text cells.
        let id = NSUserInterfaceItemIdentifier("PeerTextCell")
        let cell = (peersTable.makeView(withIdentifier: id, owner: self) as? NSTableCellView) ?? {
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
        case .address: value = "\(peer.address):\(peer.port)"
        case .hostname: value = peer.hostname ?? ""
        case .country:
            value = peer.countryCode.isEmpty ? "" : "\(GeoIPDatabase.flag(for: peer.countryCode)) \(peer.countryCode)"
        case .client: value = peer.clientName
        case .flags: value = peer.flagStr
        case .down: value = Formatters.speed(peer.rateToClient)
        case .up: value = Formatters.speed(peer.rateToPeer)
        case .progress: value = ""  // handled above
        }
        cell.textField?.stringValue = value
        switch column {
        case .flags: cell.toolTip = PeerFlagLegend.tooltip(for: peer.flagStr)
        case .hostname: cell.toolTip = peer.hostname
        default: cell.toolTip = nil
        }
        cell.textField?.alignment = column == .down || column == .up ? .right : .left
        return cell
    }
}
