import AppKit

/// Settings ▸ App ▸ General: a "General" group (poll interval, auto-update check,
/// download notifications, Files/Info tab options) over an "Incoming Torrents" group (default add-file
/// handling, add-options sheet, clipboard pickup, default-app rows).
///
/// Every control applies immediately — no Apply button — through the editor's
/// write-through setters, so a General change never touches any server's
/// pending edits or dirty state.
@MainActor
final class SettingsGeneralPane: NSObject, NSTextFieldDelegate {
    /// Runs an editor setter and persists + applies the config it returns.
    private let apply: ((inout SettingsEditor) -> AppConfig) -> Void
    private let read: () -> SettingsEditor
    private(set) var view = NSView()

    let refreshField = NSTextField()
    private let refreshStepper = NSStepper()
    private let autoCheckBox = NSButton(checkboxWithTitle: String(localized: "Automatically check for updates"), target: nil, action: nil)
    private let notifyBox = NSButton(checkboxWithTitle: String(localized: "Notify when downloads finish"), target: nil, action: nil)
    private lazy var notifyStatus = caption(String(localized: "Notifications for Transmission Remote are turned off in System Settings."))
    private let notifyButton = NSButton(title: String(localized: "Open Notification Settings"), target: nil, action: nil)
    private lazy var notifyStatusRow = stack([notifyStatus, notifyButton])
    /// The app's notifier; nil in isolated runs and tests, where the permission
    /// row stays hidden.
    var notifications: DownloadNotifications? {
        didSet { reloadNotificationStatus() }
    }
    private let removeFileMethodPopup = NSPopUpButton()
    private let showAddOptionsBox = NSButton(checkboxWithTitle: String(localized: "Show options when adding torrents"), target: nil, action: nil)
    private let foldersFirstBox = NSButton(checkboxWithTitle: String(localized: "List folders before files in the Files tab"), target: nil, action: nil)
    private let labelsBox = NSButton(checkboxWithTitle: String(localized: "Show torrent labels"), target: nil, action: nil)
    private let pieceMapBox = NSButton(checkboxWithTitle: String(localized: "Show piece map in the Info tab"), target: nil, action: nil)
    private let peerCountryBox = NSButton(checkboxWithTitle: String(localized: "Show peer countries in the Peers tab"), target: nil, action: nil)
    private let smoothSpeedsBox = NSButton(checkboxWithTitle: String(localized: "Smooth transfer speeds in the torrent list"), target: nil, action: nil)
    private let peerCountryStatus = NSTextField(wrappingLabelWithString: "")
    private let peerCountryButton = NSButton(title: String(localized: "Update Now"), target: nil, action: nil)
    private var geoObserver: NSObjectProtocol?
    private let clipboardBox = NSButton(checkboxWithTitle: String(localized: "Add magnet links copied to the clipboard"), target: nil, action: nil)
    /// "Magnet links: <app>" / ".torrent files: <app>" status + Make Default,
    /// keyed by kind. These act immediately (system-wide).
    private var handlerStatusLabels: [DefaultHandlers.Kind: NSTextField] = [:]
    private var handlerButtons: [DefaultHandlers.Kind: NSButton] = [:]
    weak var window: NSWindow?

    init(read: @escaping () -> SettingsEditor, apply: @escaping ((inout SettingsEditor) -> AppConfig) -> Void) {
        self.read = read
        self.apply = apply
        super.init()
        view = build()
    }

    private func build() -> NSView {
        refreshField.translatesAutoresizingMaskIntoConstraints = false
        refreshField.target = self
        refreshField.setAccessibilityLabel(String(localized: "Refresh interval in seconds"))
        refreshField.action = #selector(refreshChanged)
        refreshField.delegate = self
        refreshField.widthAnchor.constraint(equalToConstant: 60).isActive = true
        refreshStepper.target = self
        refreshStepper.setAccessibilityLabel(String(localized: "Adjust refresh interval in seconds"))
        refreshStepper.action = #selector(stepperChanged)
        refreshStepper.minValue = 1
        refreshStepper.maxValue = 600
        refreshStepper.increment = 1
        refreshStepper.valueWraps = false
        autoCheckBox.target = self
        autoCheckBox.action = #selector(autoCheckChanged)
        notifyBox.target = self
        notifyBox.action = #selector(notifyChanged)
        notifyBox.setAccessibilityIdentifier("settings-notify-downloads")
        notifyBox.toolTip = String(localized: "Show a notification when a torrent on the server in view finishes downloading, while Transmission Remote is open. Click it to select the torrent.")
        notifyButton.controlSize = .small
        notifyButton.bezelStyle = .push
        notifyButton.target = self
        notifyButton.action = #selector(openNotificationSettings)
        notifyButton.setAccessibilityIdentifier("settings-notification-settings")
        notifyStatusRow.isHidden = true
        removeFileMethodPopup.target = self
        removeFileMethodPopup.action = #selector(removeFileMethodChanged)
        removeFileMethodPopup.configure(for: TorrentFileRemoval.self)
        showAddOptionsBox.target = self
        showAddOptionsBox.action = #selector(showAddOptionsChanged)
        showAddOptionsBox.toolTip = String(localized: "When off, clicked magnet links, opened .torrent files, drops, and clipboard links are added straight away to the server's default folder and started.")
        foldersFirstBox.target = self
        foldersFirstBox.action = #selector(foldersFirstChanged)
        foldersFirstBox.toolTip = String(localized: "When sorting the Files tab by a column, keep folders above files. Off mixes them by the sort order.")
        labelsBox.target = self
        labelsBox.action = #selector(labelsChanged)
        labelsBox.toolTip = String(localized: "Adds a Labels group to the sidebar, an optional Labels column, and Add Label… / Remove Label… to the torrent menus. Needs Transmission 3.00 or later.")
        pieceMapBox.target = self
        pieceMapBox.action = #selector(pieceMapChanged)
        pieceMapBox.toolTip = String(localized: "Show the progress bar and map of downloaded pieces at the top of the Info tab. Off also stops fetching the piece bitfield.")
        peerCountryBox.target = self
        peerCountryBox.action = #selector(peerCountryChanged)
        peerCountryBox.toolTip = String(localized: "Downloads a free country database (about 5 MB) from DB-IP.com and adds a Country column to the Peers tab. Turning this off deletes the download.")
        peerCountryStatus.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        peerCountryStatus.textColor = .secondaryLabelColor
        peerCountryStatus.preferredMaxLayoutWidth = 420
        peerCountryButton.controlSize = .small
        peerCountryButton.bezelStyle = .push
        peerCountryButton.target = self
        peerCountryButton.action = #selector(peerCountryUpdate)
        geoObserver = NotificationCenter.default.addObserver(forName: .geoIPDatabaseDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reloadPeerCountryStatus() }
        }
        smoothSpeedsBox.target = self
        smoothSpeedsBox.action = #selector(smoothSpeedsChanged)
        smoothSpeedsBox.toolTip = String(localized: "Show each torrent’s download and upload speeds as the average of the last three refreshes, so the numbers and the speed sort jump around less. The status bar totals stay exact.")
        clipboardBox.target = self
        clipboardBox.action = #selector(clipboardChanged)
        clipboardBox.toolTip = String(localized: "When the app becomes active, add a magnet link, .torrent URL, or info-hash that was newly copied to the clipboard.")

        let generalRows: [NSView] = [
            sectionHeader(String(localized: "General")),
            stack([label(String(localized: "Refresh every:")), refreshField, refreshStepper, label(String(localized: "seconds"))]),
            autoCheckBox,
            notifyBox,
            notifyStatusRow,
            foldersFirstBox,
            pieceMapBox,
        ]
        var incomingRows: [NSView] = [
            sectionHeader(String(localized: "Incoming Torrents")),
            stack([label(String(localized: "Default when adding torrents:")), removeFileMethodPopup]),
            showAddOptionsBox,
            caption(String(localized: "Each server’s Transfers tab has its own “Start new torrents automatically” default, stored on the server.")),
            clipboardBox,
        ]
        for kind in DefaultHandlers.Kind.allCases {
            let status = NSTextField(labelWithString: "")
            status.textColor = .secondaryLabelColor
            let button = NSButton(title: String(localized: "Make Default"), target: self, action: #selector(makeDefaultHandler(_:)))
            button.controlSize = .small
            button.bezelStyle = .push
            button.setAccessibilityLabel(kind.makeDefaultAccessibilityLabel)
            handlerStatusLabels[kind] = status
            handlerButtons[kind] = button
            incomingRows.append(stack([label(kind.title), status, button]))
        }
        let advancedRows: [NSView] = [
            sectionHeader(String(localized: "Advanced")),
            peerCountryBox,
            stack([peerCountryStatus, peerCountryButton]),
            attributionCaption(),
            smoothSpeedsBox,
            caption(String(localized: "Averages each torrent’s speed over its last three refreshes.")),
            labelsBox,
            caption(String(localized: "Labels are tags stored on the server. Off hides every label control and stops fetching them.")),
        ]
        let separator = NSBox()
        separator.boxType = .separator
        separator.translatesAutoresizingMaskIntoConstraints = false
        let scope = NSTextField(labelWithString: String(localized: "Stored on this Mac · changes apply immediately"))
        scope.font = .systemFont(ofSize: NSFont.smallSystemFontSize - 1)
        scope.textColor = .secondaryLabelColor
        scope.setAccessibilityHelp(ServerSettingsScope.Storage.mac.help)

        let separator2 = NSBox()
        separator2.boxType = .separator
        separator2.translatesAutoresizingMaskIntoConstraints = false
        separator2.widthAnchor.constraint(equalToConstant: 400).isActive = true
        let column = NSStackView(views: [scope] + generalRows + [separator] + incomingRows + [separator2] + advancedRows)
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 8
        column.setCustomSpacing(14, after: scope)
        column.setCustomSpacing(14, after: separator)
        column.setCustomSpacing(14, after: separator2)
        separator.widthAnchor.constraint(equalToConstant: 400).isActive = true
        column.translatesAutoresizingMaskIntoConstraints = false
        // Scrolls like the Connection tab, so the pane never forces the window
        // taller than its minimum size.
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        let document = SettingsFlippedView()
        document.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = document
        document.addSubview(column)
        NSLayoutConstraint.activate([
            document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            column.topAnchor.constraint(equalTo: document.topAnchor, constant: 4),
            column.leadingAnchor.constraint(equalTo: document.leadingAnchor),
            column.trailingAnchor.constraint(lessThanOrEqualTo: document.trailingAnchor),
            column.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -16),
        ])
        return scroll
    }

    private func sectionHeader(_ text: String) -> NSTextField {
        let l = label(text)
        l.font = .boldSystemFont(ofSize: 12)
        return l
    }

    private func caption(_ text: String) -> NSTextField {
        let l = NSTextField(wrappingLabelWithString: text)
        l.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        l.textColor = .secondaryLabelColor
        l.preferredMaxLayoutWidth = 420
        return l
    }

    /// Country-data credit with clickable links (DB-IP's CC BY 4.0 attribution).
    private func attributionCaption() -> NSTextField {
        let font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
        let dataName = "IP to Country Lite"
        let providerName = "DB-IP.com"
        let licenseName = "CC BY 4.0"
        let text = String(localized: "Country data: \(dataName) by \(providerName), licensed \(licenseName). Nothing is downloaded unless this is on.")
        let result = NSMutableAttributedString(string: text, attributes: [.font: font, .foregroundColor: NSColor.secondaryLabelColor])
        for (name, address) in [(dataName, "https://db-ip.com/db/download/ip-to-country-lite"),
                                (providerName, "https://db-ip.com"), (licenseName, "https://creativecommons.org/licenses/by/4.0/")] {
            let range = (text as NSString).range(of: name)
            if range.location != NSNotFound, let url = URL(string: address) {
                result.addAttribute(.link, value: url, range: range)
            }
        }
        let l = NSTextField(labelWithAttributedString: result)
        l.allowsEditingTextAttributes = true
        l.isSelectable = true
        l.lineBreakMode = .byWordWrapping
        l.maximumNumberOfLines = 0
        l.preferredMaxLayoutWidth = 420
        return l
    }

    private func label(_ text: String) -> NSTextField { NSTextField(labelWithString: text) }

    private func stack(_ views: [NSView]) -> NSStackView {
        let s = NSStackView(views: views)
        s.orientation = .horizontal
        s.spacing = 6
        s.alignment = .firstBaseline
        return s
    }

    /// Refresh every control from the editor.
    func reload() {
        let editor = read()
        refreshField.stringValue = String(format: "%g", editor.refreshSeconds)
        refreshStepper.doubleValue = editor.refreshSeconds
        autoCheckBox.state = editor.autoCheckForUpdates ? .on : .off
        notifyBox.state = editor.notifyOnDownloadCompletion ? .on : .off
        reloadNotificationStatus()
        removeFileMethodPopup.select(editor.removeTorrentFileMethod)
        showAddOptionsBox.state = editor.showAddOptions ? .on : .off
        foldersFirstBox.state = editor.filesFoldersFirst ? .on : .off
        pieceMapBox.state = editor.showPieceMap ? .on : .off
        labelsBox.state = editor.showLabels ? .on : .off
        smoothSpeedsBox.state = editor.smoothTorrentSpeeds ? .on : .off
        clipboardBox.state = editor.addLinksFromClipboard ? .on : .off
        peerCountryBox.state = editor.showPeerCountry ? .on : .off
        reloadPeerCountryStatus()
        reloadHandlerStatus()
    }

    /// Refresh the "Magnet links / .torrent files: <app>" rows from Launch Services.
    func reloadHandlerStatus() {
        for kind in DefaultHandlers.Kind.allCases {
            let status = DefaultHandlers.status(of: kind)
            switch status {
            case .thisApp: handlerStatusLabels[kind]?.stringValue = String(localized: "Transmission Remote ✓")
            case .other(let name): handlerStatusLabels[kind]?.stringValue = name
            case .none: handlerStatusLabels[kind]?.stringValue = String(localized: "No app")
            }
            handlerButtons[kind]?.isHidden = status == .thisApp
        }
    }

    /// Status line + button under the peer-country checkbox, from `GeoIPStore.shared`.
    func reloadPeerCountryStatus() {
        let enabled = peerCountryBox.state == .on
        let state = GeoIPStore.shared.state
        var text = String(localized: "Off. Nothing is downloaded.")
        var button: String?
        if enabled {
            switch state {
            case .absent: text = String(localized: "Not downloaded yet."); button = String(localized: "Download")
            case .loading: text = String(localized: "Loading…")
            case .downloading: text = String(localized: "Downloading…")
            case .ready(let date, let ranges):
                text = String(localized: "Downloaded \(date.formatted(date: .abbreviated, time: .omitted)) · \(ranges) ranges")
                button = String(localized: "Update Now")
            case .failed(let message): text = message; button = String(localized: "Retry")
            }
        }
        peerCountryStatus.stringValue = text
        peerCountryButton.title = button ?? ""
        peerCountryButton.isHidden = button == nil
    }

    @objc private func peerCountryChanged() {
        let on = peerCountryBox.state == .on
        apply { $0.setShowPeerCountry(on) }
        if on {
            GeoIPStore.shared.loadIfPresent()
            if GeoIPStore.shared.state == .absent { GeoIPStore.shared.download() }
        } else {
            GeoIPStore.shared.remove()
        }
        reloadPeerCountryStatus()
    }

    @objc private func peerCountryUpdate() {
        GeoIPStore.shared.download()
        reloadPeerCountryStatus()
    }

    @objc private func makeDefaultHandler(_ sender: NSButton) {
        guard let kind = handlerButtons.first(where: { $0.value === sender })?.key else { return }
        Task { @MainActor in
            do {
                try await DefaultHandlers.makeDefault(kind)
            } catch {
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = String(localized: "Couldn't change the default app")
                alert.informativeText = error.localizedDescription
                if let window { alert.beginSheetModal(for: window, completionHandler: nil) }
            }
            reloadHandlerStatus()
        }
    }

    @objc private func foldersFirstChanged() { let on = foldersFirstBox.state == .on; apply { $0.setFilesFoldersFirst(on) } }
    @objc private func labelsChanged() { let on = labelsBox.state == .on; apply { $0.setShowLabels(on) } }
    @objc private func pieceMapChanged() { let on = pieceMapBox.state == .on; apply { $0.setShowPieceMap(on) } }
    @objc private func smoothSpeedsChanged() { let on = smoothSpeedsBox.state == .on; apply { $0.setSmoothTorrentSpeeds(on) } }
    @objc private func showAddOptionsChanged() { let on = showAddOptionsBox.state == .on; apply { $0.setShowAddOptions(on) } }
    @objc private func clipboardChanged() { let on = clipboardBox.state == .on; apply { $0.setAddLinksFromClipboard(on) } }
    /// Shows the way to System Settings while the setting is on but macOS says no.
    func reloadNotificationStatus() {
        notifyStatusRow.isHidden = !(read().notifyOnDownloadCompletion && notifications?.authorization == .denied)
    }

    @objc private func notifyChanged() {
        let on = notifyBox.state == .on
        apply { $0.setNotifyOnDownloadCompletion(on) }
        // Only this click ever asks macOS for permission.
        if on { notifications?.refreshAuthorization(request: true) }
        reloadNotificationStatus()
    }

    @objc private func openNotificationSettings() { notifications?.openSettings() }
    @objc private func autoCheckChanged() { let on = autoCheckBox.state == .on; apply { $0.setAutoCheckForUpdates(on) } }

    @objc private func removeFileMethodChanged() {
        let method = removeFileMethodPopup.selectedCase(default: TorrentFileRemoval.none)
        apply { $0.setRemoveTorrentFileMethod(method) }
    }

    /// Applies on end-of-edit only, not per keystroke — typing "10" would otherwise apply "1" first.
    @objc private func refreshChanged() {
        let seconds = max(1, Double(refreshField.stringValue) ?? read().refreshSeconds)
        apply { $0.setRefreshSeconds(seconds) }
        refreshStepper.doubleValue = read().refreshSeconds
        refreshField.stringValue = String(format: "%g", read().refreshSeconds)
    }

    @objc private func stepperChanged() {
        let seconds = max(1, refreshStepper.doubleValue)
        apply { $0.setRefreshSeconds(seconds) }
        refreshField.stringValue = String(format: "%g", read().refreshSeconds)
    }

    /// Reflect the in-progress typed value on the stepper, without applying it.
    func controlTextDidChange(_ obj: Notification) {
        if let value = Double(refreshField.stringValue) { refreshStepper.doubleValue = max(1, value) }
    }
}
