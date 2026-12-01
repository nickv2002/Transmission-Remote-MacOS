import AppKit

/// Settings ▸ App ▸ General: a "General" group (poll interval, auto-update check,
/// Files/Info tab options) over an "Incoming Torrents" group (default add-file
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
    #if !DEBUG
    private let autoCheckBox = NSButton(checkboxWithTitle: String(localized: "Automatically check for updates"), target: nil, action: nil)
    #endif
    private let downloadNotificationsBox = NSButton(checkboxWithTitle: String(localized: "Notify when downloads finish"), target: nil, action: nil)
    private let downloadNotificationStatus = NSTextField(wrappingLabelWithString: "")
    private let downloadNotificationAction = NSButton()
    private lazy var downloadNotificationRow = stack([downloadNotificationStatus, downloadNotificationAction])
    var downloadNotifications: DownloadNotifications? {
        didSet { reloadDownloadNotificationStatus() }
    }
    private let removeFileMethodPopup = NSPopUpButton()
    private let showAddOptionsBox = NSButton(checkboxWithTitle: String(localized: "Show options when adding torrents"), target: nil, action: nil)
    private let foldersFirstBox = NSButton(checkboxWithTitle: String(localized: "List folders before files in the Files tab"), target: nil, action: nil)
    private let pieceMapBox = NSButton(checkboxWithTitle: String(localized: "Show piece map in the Info tab"), target: nil, action: nil)
    private let peerCountryBox = NSButton(checkboxWithTitle: String(localized: "Show peer countries in the Peers tab"), target: nil, action: nil)
    private let peerHostnamesBox = NSButton(checkboxWithTitle: String(localized: "Show peer hostnames in the Peers tab"), target: nil, action: nil)
    private let smoothTorrentSpeedsBox = NSButton(checkboxWithTitle: String(localized: "Smooth displayed torrent speeds"), target: nil, action: nil)
    private let relativeTorrentDatesBox = NSButton(checkboxWithTitle: String(localized: "Show relative dates in the torrent list"), target: nil, action: nil)
    private let keepInMenuBarBox = NSButton(checkboxWithTitle: String(localized: "Keep app in the menu bar when the main window closes"), target: nil, action: nil)
    private let hideDockIconBox = NSButton(checkboxWithTitle: String(localized: "Hide Dock icon"), target: nil, action: nil)
    private let peerCountryStatus = NSTextField(wrappingLabelWithString: "")
    private let peerCountryButton = NSButton(title: String(localized: "Update Now"), target: nil, action: nil)
    private var geoObserver: NSObjectProtocol?
    private let clipboardBox = NSButton(checkboxWithTitle: String(localized: "Add magnet links copied to the clipboard"), target: nil, action: nil)
    private let watchFolderBox = NSButton(checkboxWithTitle: String(localized: "Watch a folder for .torrent files"), target: nil, action: nil)
    private let configureWatchFolderButton = NSButton(title: String(localized: "Configure Watch Folder…"), target: nil, action: nil)
    private lazy var watchFolderSummary = caption("")
    private lazy var watchFolderReceiptStatus = caption("")
    var watchFolderReceiptAvailable = true {
        didSet { reloadWatchFolderReceiptStatus() }
    }
    var chooseWatchFolder: WatchFolderSettingsSheet.FolderChooser = WatchFolderSettingsSheet.chooseFolder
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
        let pane = SettingsFlippedView()
        refreshField.translatesAutoresizingMaskIntoConstraints = false
        refreshField.target = self
        refreshField.cell?.setAccessibilityLabel(String(localized: "Refresh interval in seconds"))
        refreshField.action = #selector(refreshChanged)
        refreshField.delegate = self
        refreshField.widthAnchor.constraint(equalToConstant: 60).isActive = true
        refreshStepper.target = self
        refreshStepper.cell?.setAccessibilityLabel(String(localized: "Adjust refresh interval in seconds"))
        refreshStepper.action = #selector(stepperChanged)
        refreshStepper.minValue = 1
        refreshStepper.maxValue = 600
        refreshStepper.increment = 1
        refreshStepper.valueWraps = false
        downloadNotificationsBox.target = self
        downloadNotificationsBox.action = #selector(downloadNotificationsChanged)
        let notificationHelp = String(localized: "Get notifications for the active server while Transmission Remote is running. macOS may ask for permission when you turn this on.")
        downloadNotificationsBox.setAccessibilityIdentifier("settings-notify-download-completion")
        downloadNotificationsBox.toolTip = notificationHelp
        downloadNotificationsBox.setAccessibilityHelp(notificationHelp)
        downloadNotificationStatus.setAccessibilityIdentifier("settings-download-notification-status")
        downloadNotificationStatus.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        downloadNotificationStatus.textColor = .secondaryLabelColor
        downloadNotificationStatus.preferredMaxLayoutWidth = 235
        downloadNotificationStatus.maximumNumberOfLines = 2
        downloadNotificationAction.target = self
        downloadNotificationAction.action = #selector(downloadNotificationPermissionAction)
        downloadNotificationAction.setAccessibilityIdentifier("settings-download-notification-permission")
        downloadNotificationAction.controlSize = .small
        downloadNotificationAction.bezelStyle = .push
        downloadNotificationRow.isHidden = true
        removeFileMethodPopup.target = self
        removeFileMethodPopup.action = #selector(removeFileMethodChanged)
        removeFileMethodPopup.configure(for: TorrentFileRemoval.self)
        showAddOptionsBox.target = self
        showAddOptionsBox.action = #selector(showAddOptionsChanged)
        showAddOptionsBox.toolTip = String(localized: "When off, clicked magnet links, opened .torrent files, drops, and clipboard links are added straight away to the server's default folder and started.")
        foldersFirstBox.target = self
        foldersFirstBox.action = #selector(foldersFirstChanged)
        foldersFirstBox.toolTip = String(localized: "When sorting the Files tab by a column, keep folders above files. Off mixes them by the sort order.")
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
        let hostnameHelp = String(localized: "Uses this Mac’s DNS to look up peer hostnames. IP addresses and ports stay visible. If DNS returns no name, the cell stays blank.")
        peerHostnamesBox.target = self
        peerHostnamesBox.action = #selector(peerHostnamesChanged)
        peerHostnamesBox.setAccessibilityIdentifier("settings-peer-hostnames")
        peerHostnamesBox.toolTip = hostnameHelp
        peerHostnamesBox.setAccessibilityHelp(hostnameHelp)
        let smoothingHelp = String(localized: "Shows average download and upload speeds from the last three polls.")
        smoothTorrentSpeedsBox.target = self
        smoothTorrentSpeedsBox.action = #selector(smoothTorrentSpeedsChanged)
        smoothTorrentSpeedsBox.setAccessibilityIdentifier("settings-smooth-torrent-speeds")
        smoothTorrentSpeedsBox.toolTip = smoothingHelp
        smoothTorrentSpeedsBox.setAccessibilityHelp(smoothingHelp)
        let relativeDateHelp = String(localized: "Applies to Added, Completed, and Last Activity. Hover over a value to see the exact date and time.")
        relativeTorrentDatesBox.target = self
        relativeTorrentDatesBox.action = #selector(relativeTorrentDatesChanged)
        relativeTorrentDatesBox.setAccessibilityIdentifier("settings-relative-torrent-dates")
        relativeTorrentDatesBox.toolTip = relativeDateHelp
        relativeTorrentDatesBox.setAccessibilityHelp(relativeDateHelp)
        let menuBarHelp = String(localized: "Use the menu bar icon to reopen the main window. Choose Quit Transmission Remote to exit.")
        keepInMenuBarBox.target = self
        keepInMenuBarBox.action = #selector(keepInMenuBarChanged)
        keepInMenuBarBox.setAccessibilityIdentifier("settings-keep-in-menu-bar-on-close")
        keepInMenuBarBox.toolTip = menuBarHelp
        keepInMenuBarBox.setAccessibilityHelp(menuBarHelp)
        hideDockIconBox.target = self
        hideDockIconBox.action = #selector(hideDockIconChanged)
        hideDockIconBox.setAccessibilityIdentifier("settings-hide-dock-icon")
        geoObserver = NotificationCenter.default.addObserver(forName: .geoIPDatabaseDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reloadPeerCountryStatus() }
        }
        clipboardBox.target = self
        clipboardBox.action = #selector(clipboardChanged)
        clipboardBox.toolTip = String(localized: "When the app becomes active, add a magnet link, .torrent URL, or info-hash that was newly copied to the clipboard.")
        watchFolderBox.target = self
        watchFolderBox.action = #selector(watchFolderChanged)
        watchFolderBox.setAccessibilityIdentifier("settings-watch-folder-enabled")
        configureWatchFolderButton.target = self
        configureWatchFolderButton.action = #selector(configureWatchFolder)
        configureWatchFolderButton.controlSize = .small
        configureWatchFolderButton.bezelStyle = .push
        configureWatchFolderButton.setAccessibilityIdentifier("settings-watch-folder-configure")
        watchFolderSummary.setAccessibilityIdentifier("settings-watch-folder-summary")
        watchFolderSummary.isHidden = true
        watchFolderReceiptStatus.setAccessibilityIdentifier("settings-watch-folder-receipt-status")
        watchFolderReceiptStatus.isHidden = true

        var generalRows: [NSView] = [
            sectionHeader(String(localized: "General")),
            stack([label(String(localized: "Refresh every:")), refreshField, refreshStepper, label(String(localized: "seconds"))]),
        ]
        #if !DEBUG
        autoCheckBox.target = self
        autoCheckBox.action = #selector(autoCheckChanged)
        generalRows.append(autoCheckBox)
        #endif
        generalRows += [
            downloadNotificationsBox,
            downloadNotificationRow,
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
            let accessibilityName = kind == .magnetLinks
                ? String(localized: "Make Default for Magnet Links")
                : String(localized: "Make Default for .torrent Files")
            button.cell?.setAccessibilityLabel(accessibilityName)
            button.cell?.setAccessibilityTitle(accessibilityName)
            handlerStatusLabels[kind] = status
            handlerButtons[kind] = button
            incomingRows.append(stack([label(kind.title), status, button]))
        }
        incomingRows += [sectionHeader(String(localized: "Watch Folder")), stack([watchFolderBox, configureWatchFolderButton]),
                         watchFolderSummary, watchFolderReceiptStatus]
        let advancedRows: [NSView] = [
            sectionHeader(String(localized: "Advanced")),
            peerCountryBox,
            stack([peerCountryStatus, peerCountryButton]),
            attributionCaption(),
            peerHostnamesBox,
            smoothTorrentSpeedsBox,
            relativeTorrentDatesBox,
            keepInMenuBarBox,
            hideDockIconBox,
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
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        pane.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = pane
        pane.addSubview(column)
        NSLayoutConstraint.activate([
            pane.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            column.topAnchor.constraint(equalTo: pane.topAnchor, constant: 4),
            column.leadingAnchor.constraint(equalTo: pane.leadingAnchor, constant: 0),
            column.trailingAnchor.constraint(lessThanOrEqualTo: pane.trailingAnchor),
            column.bottomAnchor.constraint(equalTo: pane.bottomAnchor, constant: -10),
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
        #if !DEBUG
        autoCheckBox.state = editor.autoCheckForUpdates ? .on : .off
        #endif
        downloadNotificationsBox.state = editor.notifyOnDownloadCompletion ? .on : .off
        removeFileMethodPopup.select(editor.removeTorrentFileMethod)
        showAddOptionsBox.state = editor.showAddOptions ? .on : .off
        foldersFirstBox.state = editor.filesFoldersFirst ? .on : .off
        pieceMapBox.state = editor.showPieceMap ? .on : .off
        clipboardBox.state = editor.addLinksFromClipboard ? .on : .off
        peerCountryBox.state = editor.showPeerCountry ? .on : .off
        peerHostnamesBox.state = editor.showPeerHostnames ? .on : .off
        smoothTorrentSpeedsBox.state = editor.smoothTorrentSpeeds ? .on : .off
        relativeTorrentDatesBox.state = editor.showRelativeTorrentDates ? .on : .off
        reloadMenuBarSettings(editor)
        reloadPeerCountryStatus()
        reloadHandlerStatus()
        reloadDownloadNotificationStatus()
        reloadWatchFolder()
    }

    private func reloadWatchFolder() {
        let editor = read()
        let settings = editor.watchFolder
        watchFolderBox.state = settings.enabled ? .on : .off
        watchFolderSummary.isHidden = !settings.enabled
        let server = settings.serverID.flatMap { editor.savedConfig.server(id: $0) }
        let target = server.map { String(localized: "Server Profile — \($0.name)") } ?? String(localized: "Choose a server profile.")
        watchFolderSummary.stringValue = String(localized: "Folder on This Mac — \(settings.localFolder)\n\(target)\nDownload Folder on Server — \(settings.downloadDir)")
        reloadWatchFolderReceiptStatus()
    }

    private func reloadWatchFolderReceiptStatus() {
        watchFolderReceiptStatus.isHidden = !read().watchFolder.enabled || watchFolderReceiptAvailable
        guard !watchFolderReceiptStatus.isHidden else { return }
        let filename = WatchFolderProcessor.defaultReceiptURL.lastPathComponent
        watchFolderReceiptStatus.stringValue = String(localized: "Watch Folder is paused because its import history couldn’t be read.\nUse Reveal Preferences in Finder to locate the preferences folder, then restore a readable copy of \(filename).")
    }

    @objc private func watchFolderChanged() {
        let editor = read()
        var settings = editor.watchFolder
        let enabling = watchFolderBox.state == .on
        let hasServer = settings.serverID.flatMap { editor.savedConfig.server(id: $0) } != nil
        if enabling, !settings.hasValidPaths || !hasServer {
            reloadWatchFolder()
            presentWatchFolderSetup(enableOnSave: true)
            return
        }
        settings.enabled = enabling
        apply { $0.setWatchFolder(settings) }
        reloadWatchFolder()
    }

    @objc private func configureWatchFolder() { presentWatchFolderSetup(enableOnSave: false) }

    private func presentWatchFolderSetup(enableOnSave: Bool) {
        guard let window, window.attachedSheet == nil else { return }
        let editor = read()
        let sheet = WatchFolderSettingsSheet(settings: editor.watchFolder, servers: editor.savedConfig.servers,
                                            choose: chooseWatchFolder)
        sheet.present(on: window) { [weak self] settings in
            guard let self, let serverID = settings.serverID, read().savedConfig.server(id: serverID) != nil else { return }
            var settings = settings
            if enableOnSave { settings.enabled = true }
            apply { $0.setWatchFolder(settings) }
            reloadWatchFolder()
        }
    }

    func reloadDownloadNotificationStatus() {
        guard read().notifyOnDownloadCompletion else {
            downloadNotificationRow.isHidden = true
            return
        }
        switch downloadNotifications?.authorization {
        case .denied:
            downloadNotificationStatus.stringValue = String(localized: "Allow notifications for Transmission Remote in System Settings.")
            downloadNotificationAction.title = String(localized: "Open Notification Settings")
        case .notDetermined:
            downloadNotificationStatus.stringValue = String(localized: "macOS hasn’t granted notification permission yet.")
            downloadNotificationAction.title = String(localized: "Allow Notifications…")
        case .unavailable:
            downloadNotificationStatus.stringValue = String(localized: "Couldn’t request notification permission.")
            downloadNotificationAction.title = String(localized: "Allow Notifications…")
        case .allowed, nil:
            downloadNotificationRow.isHidden = true
            return
        }
        downloadNotificationRow.isHidden = false
    }

    @objc private func downloadNotificationsChanged() {
        let enabled = downloadNotificationsBox.state == .on
        apply { $0.setNotifyOnDownloadCompletion(enabled) }
        if enabled { downloadNotifications?.refreshAuthorization(requestIfNeeded: true) }
        reloadDownloadNotificationStatus()
    }

    @objc private func downloadNotificationPermissionAction() {
        if downloadNotifications?.authorization == .denied {
            downloadNotifications?.openSettings()
        } else {
            downloadNotifications?.refreshAuthorization(requestIfNeeded: true)
        }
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
    @objc private func pieceMapChanged() { let on = pieceMapBox.state == .on; apply { $0.setShowPieceMap(on) } }
    @objc private func showAddOptionsChanged() { let on = showAddOptionsBox.state == .on; apply { $0.setShowAddOptions(on) } }
    @objc private func clipboardChanged() { let on = clipboardBox.state == .on; apply { $0.setAddLinksFromClipboard(on) } }
    @objc private func peerHostnamesChanged() {
        let on = peerHostnamesBox.state == .on
        apply { $0.setShowPeerHostnames(on) }
    }

    @objc private func smoothTorrentSpeedsChanged() {
        let on = smoothTorrentSpeedsBox.state == .on
        apply { $0.setSmoothTorrentSpeeds(on) }
    }

    @objc private func relativeTorrentDatesChanged() {
        let on = relativeTorrentDatesBox.state == .on
        apply { $0.setShowRelativeTorrentDates(on) }
    }

    private func reloadMenuBarSettings(_ editor: SettingsEditor) {
        keepInMenuBarBox.state = editor.keepInMenuBarOnClose ? .on : .off
        hideDockIconBox.state = editor.hideDockIcon ? .on : .off
        hideDockIconBox.isEnabled = editor.keepInMenuBarOnClose
        let help = editor.keepInMenuBarOnClose
            ? String(localized: "macOS hides the Dock icon and the app’s menus. Use Settings from the menu bar icon to show them again.")
            : String(localized: "Available when the menu bar icon is enabled.")
        hideDockIconBox.toolTip = help
        hideDockIconBox.setAccessibilityHelp(help)
    }

    @objc private func keepInMenuBarChanged() {
        let on = keepInMenuBarBox.state == .on
        apply { $0.setKeepInMenuBarOnClose(on) }
        reloadMenuBarSettings(read())
    }

    @objc private func hideDockIconChanged() {
        let on = hideDockIconBox.state == .on
        apply { $0.setHideDockIcon(on) }
    }
    #if !DEBUG
    @objc private func autoCheckChanged() { let on = autoCheckBox.state == .on; apply { $0.setAutoCheckForUpdates(on) } }
    #endif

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
