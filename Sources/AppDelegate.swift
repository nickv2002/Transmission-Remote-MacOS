import AppKit
import Sparkle
import UserNotifications

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, FolderTreeToggling {
    private(set) var windowController: MainWindowController?
    /// The Server menu's submenu, rebuilt on demand from the configured servers.
    private let serverMenu = NSMenu(title: String(localized: "Server"))
    private let titleBarItem = NSMenuItem(title: String(localized: "Show Title Bar"),
                                           action: #selector(toggleTitleBar(_:)), keyEquivalent: "")
    private let toolbarItem = NSMenuItem(title: String(localized: "Show Toolbar"),
                                         action: #selector(toggleToolbar(_:)), keyEquivalent: "")
    private let toolbarLabelsItem = NSMenuItem(title: String(localized: "Show Button Labels"),
                                               action: #selector(toggleToolbarLabels(_:)), keyEquivalent: "")
    private let statusIconsItem = NSMenuItem(title: String(localized: "Show Status Icons"),
                                             action: #selector(toggleStatusIcons(_:)), keyEquivalent: "")
    private let folderTreeItem = NSMenuItem(title: String(localized: "Show Folder Tree"),
                                            action: #selector(toggleFolderTree(_:)), keyEquivalent: "")
    private let ratioProgressItem = NSMenuItem(title: String(localized: "Show Seed Ratio Progress"),
                                               action: #selector(toggleRatioProgress(_:)), keyEquivalent: "")
    /// The one Settings window (General + per-server settings), created lazily on first open.
    private var settingsController: SettingsWindowController?
    private var statisticsController: ServerStatisticsWindowController?
    /// Nil in isolated runs (`-PreferencesPath`), which never post notifications.
    private var downloadNotifications: DownloadNotifications?
    /// The live app config (servers + poll interval), kept in sync with the
    /// preferences store and the Settings window.
    private(set) var config = AppConfig.default
    private var updaterController: SPUStandardUpdaterController?
    /// URLs delivered via `application(_:open:)` before the window controller
    /// exists (cold launch by opening a `.torrent` or clicking a magnet link). Held here and flushed once
    /// `applicationDidFinishLaunching` has built the controller.
    private var pendingURLs: [URL] = []

    /// The stored preferences as `main.swift` loaded them.
    private let preferences: Result<(config: AppConfig, isFirstRun: Bool), Error>
    /// Already connecting while the UI is built; handed to the window controller.
    private var earlyRefresh: RefreshController?

    init(preferences: Result<(config: AppConfig, isFirstRun: Bool), Error>, refresh: RefreshController?) {
        self.preferences = preferences
        self.earlyRefresh = refresh
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        perfLog("didFinishLaunching")
        // Single-window app: keeps AppKit from adding Show Tab Bar / Show All Tabs
        // to the View menu.
        NSWindow.allowsAutomaticWindowTabbing = false
        // Sparkle must be initialized before setupMainMenu() so the
        // "Check for Update…" item can target the controller. Its automatic
        // background checking is deliberately NOT started yet — the app decides
        // (via the first-run prompt / saved preference below) before any check
        // can fire, so it never races Sparkle's own built-in permission prompt.
        // Release builds only: an update would replace a locally built Debug
        // bundle with the published release.
        #if !DEBUG
        updaterController = SPUStandardUpdaterController(
            startingUpdater: false,
            updaterDelegate: nil,
            userDriverDelegate: nil
        )
        #endif

        NSApp.setActivationPolicy(.regular)
        // Escape macOS 26+'s "squircle jail": a runtime icon set from raw pixels
        // isn't masked into a gray squircle the way the bundle icon is. Loaded from
        // a plain PNG (not the asset catalog, whose rendition is already jailed).
        // The DockTile plug-in does the same for the Dock tile while not running.
        if let url = Bundle.main.url(forResource: "DockIcon", withExtension: "png"),
           let icon = NSImage(contentsOf: url) {
            NSApp.applicationIconImage = icon
        }
        perfLog("icon set")
        applyFinderIconIfNeeded()
        setupMainMenu()
        perfLog("menu built")

        let isFirstRun: Bool
        do {
            (config, isFirstRun) = try preferences.get()
        } catch {
            presentStartupError(error)
            return
        }

        // Activate before the first-run alert so it isn't hidden behind other apps.
        // Skipped under test isolation so a scripted run never steals focus from
        // whatever app is frontmost (it never shows the alert anyway, see below).
        if !TestIsolation.isActive {
            NSApp.activate(ignoringOtherApps: true)
        }

        let hasPromptedKey = "HasPromptedAutoUpdateCheck"
        if updaterController != nil, !TestIsolation.isActive, !UserDefaults.standard.bool(forKey: hasPromptedKey) {
            config.autoCheckForUpdates = presentAutoUpdatePrompt()
            try? PreferencesStore.save(config)
            UserDefaults.standard.set(true, forKey: hasPromptedKey)
        }
        updaterController?.updater.automaticallyChecksForUpdates = config.autoCheckForUpdates
        updaterController?.startUpdater()

        let controller = MainWindowController(config: config, refresh: earlyRefresh)
        earlyRefresh = nil
        perfLog("window built")
        windowController = controller
        controller.onToolbarLayoutChange = { [weak self] in self?.setToolbarLayout($0) }
        controller.onServerSettings = { [weak self] in self?.showServerSettings(nil) }
        controller.onEditPresets = { [weak self] in self?.openSettings(.activeServer(.speed), focusPresets: true) }
        controller.onSessionObserved = { [weak self] info in
            guard let self, let settings = settingsController, settings.window?.isVisible == true else { return }
            settings.sessionObserved(info, serverID: windowController?.refresh.activeServerConfig.id)
        }
        configureDownloadNotifications(for: controller.refresh)
        perfLog("notifications configured")
        controller.showWindow(nil)
        perfLog("window shown")
        rebuildServerMenu()
        DispatchQueue.main.async { perfLog("launch finished") }

        // First launch: the placeholder server can't work, so send the user
        // straight to its Connection tab to add theirs.
        if isFirstRun, !TestIsolation.isActive { openSettings(.activeServer(.connection)) }
        // Verification hook, only with an isolated -PreferencesPath: open Settings
        // at launch (`-OpenSettings general|connection|transfers|speed|network|advanced`).
        if TestIsolation.isActive, let raw = Self.launchArgument("-OpenSettings") {
            openSettings(raw == "general" ? .general : .activeServer(SettingsWindowController.Tab(rawValue: raw.capitalized) ?? .transfers))
        }

        // Flush any files opened before the controller existed (cold launch via
        // double-clicking a .torrent, where `application(_:open:)` fires first).
        if !pendingURLs.isEmpty {
            controller.handleOpened(pendingURLs)
            pendingURLs.removeAll()
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    /// Notification permission can change in System Settings while we're away.
    func applicationDidBecomeActive(_ notification: Notification) {
        downloadNotifications?.refreshAuthorization()
    }

    /// Set up before launch finishes, so a click on a notification that launched
    /// the app still reaches `didReceive`.
    private func configureDownloadNotifications(for refresh: RefreshController) {
        guard !TestIsolation.isActive || Self.simulatedCompletions != nil else { return }
        UNUserNotificationCenter.current().delegate = self
        let notifications = DownloadNotifications(environment: .system)
        notifications.onChange = { [weak self, weak notifications, weak refresh] in
            refresh?.notifiesCompletions = notifications?.canDeliver == true
            self?.settingsController?.generalPane.reloadNotificationStatus()
        }
        refresh.onDownloadsCompleted = { [weak notifications] completed, server in
            notifications?.deliver(completed, serverID: server.id)
        }
        downloadNotifications = notifications
        notifications.isEnabled = config.notifyOnDownloadCompletion
        if let count = Self.simulatedCompletions { simulateCompletions(count, with: notifications) }
    }

    /// Verification hook, Debug builds with an isolated -PreferencesPath only:
    /// `-SimulateCompletions N` turns notifications on (asking permission if
    /// needed) and, 5 s after the list has loaded (time to put the window away,
    /// or there's no banner), posts N completions for the first N torrents, so
    /// the banner, the summary and a click can be checked.
    private static var simulatedCompletions: Int? {
        #if DEBUG
        guard TestIsolation.isActive, let raw = launchArgument("-SimulateCompletions") else { return nil }
        return Int(raw).map { max(1, $0) }
        #else
        return nil
        #endif
    }

    private func simulateCompletions(_ count: Int, with notifications: DownloadNotifications) {
        notifications.isEnabled = true
        notifications.refreshAuthorization(request: true)
        Task { [weak self] in
            for _ in 0..<600 {
                if let self, notifications.canDeliver, let controller = windowController,
                   case .connected = controller.refresh.state, !controller.torrents.isEmpty {
                    try? await Task.sleep(for: .seconds(5))
                    let completed = controller.torrents.prefix(count).map {
                        DownloadCompletionDetector.Completion(name: $0.name, hashString: $0.hashString)
                    }
                    notifications.deliver(Array(completed), serverID: controller.refresh.activeServerConfig.id)
                    NSLog("SimulateCompletions: posted \(completed.map(\.name))")
                    return
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
            NSLog("SimulateCompletions: gave up (not connected or notifications not allowed)")
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let properties = windowController?.propertiesPane
        guard properties?.hasUnsavedEdits == true || properties?.applying == true
                || settingsController?.hasPendingEdits == true else { return .terminateNow }
        // Apply / Discard / Cancel; Apply is a server round trip, so answer later.
        // The Properties tab is asked first, then Settings.
        DispatchQueue.main.async { [weak self] in
            let afterProperties: @MainActor (Bool) -> Void = { ok in
                guard ok else { NSApp.reply(toApplicationShouldTerminate: false); return }
                guard let settings = self?.settingsController, settings.hasPendingEdits else {
                    NSApp.reply(toApplicationShouldTerminate: true)
                    return
                }
                settings.confirmQuit { NSApp.reply(toApplicationShouldTerminate: $0) }
            }
            if let properties { properties.confirmQuit(afterProperties) } else { afterProperties(true) }
        }
        return .terminateLater
    }

    private static func launchArgument(_ name: String) -> String? {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: name), args.indices.contains(i + 1) else { return nil }
        return args[i + 1]
    }

    /// Persist the window frame on quit. AppKit's automatic frame autosave doesn't
    /// reliably flush under this app's manual `main.swift` run loop, so save it
    /// explicitly here (paired with `setFrameUsingName` restore on launch).
    func applicationWillTerminate(_ notification: Notification) {
        windowController?.window?.saveFrame(usingName: "MainWindow")
        windowController?.refresh.saveList()
    }

    /// Clicked `magnet:` links, and Dock drop / "Open With" of `.torrent` files.
    func application(_ application: NSApplication, open urls: [URL]) {
        if let windowController {
            windowController.handleOpened(urls)
        } else {
            // Cold launch: the open event arrives before the controller is built.
            // Buffer the URLs; `applicationDidFinishLaunching` flushes them.
            pendingURLs.append(contentsOf: urls)
        }
    }

    // MARK: - Add menu forwarding

    @objc private func addTorrentFile(_ sender: Any?) { windowController?.addFile(sender) }
    @objc private func addTorrentLink(_ sender: Any?) { windowController?.addLink(sender) }

    // MARK: - Menu actions

    /// Where a menu item or button opens Settings.
    enum SettingsDestination {
        /// ⌘,: whatever was selected last.
        case lastSelection
        case general
        /// The active server: a given tab, or nil for its last-used tab.
        case activeServer(SettingsWindowController.Tab?)
    }

    /// App ▸ Settings… (⌘,): the last selection.
    @objc private func showSettings(_ sender: Any?) {
        openSettings(.lastSelection)
    }

    /// Server ▸ Manage Servers…: the active server's Connection tab.
    @objc private func manageServers(_ sender: Any?) {
        openSettings(.activeServer(.connection))
    }

    /// Server ▸ Server Settings… (⌥⌘,) and the toolbar button: the active
    /// server's last-used tab.
    @objc private func showServerSettings(_ sender: Any?) {
        openSettings(.activeServer(nil))
    }

    /// Open (or focus) Settings. A window that isn't open is re-seeded from the
    /// saved config; an open one keeps its unsaved edits and only changes the
    /// selection (asking first if another server has unsaved edits).
    func openSettings(_ destination: SettingsDestination, focusPresets: Bool = false) {
        let controller: SettingsWindowController
        if let existing = settingsController {
            controller = existing
            existing.reopen(with: config)   // keeps unsaved edits, even if minimized
        } else {
            controller = SettingsWindowController(config: config)
            controller.generalPane.notifications = downloadNotifications
            controller.onChange = { [weak self] updated in
                guard let self else { return }
                self.config = updated
                do {
                    try PreferencesStore.save(updated)
                } catch {
                    NSLog("Failed to save preferences: \(error.localizedDescription)")
                }
                self.windowController?.applyConfig(updated)
                self.downloadNotifications?.isEnabled = updated.notifyOnDownloadCompletion
                self.rebuildServerMenu()
                self.updaterController?.updater.automaticallyChecksForUpdates = updated.autoCheckForUpdates
            }
            controller.onApplied = { [weak self] _ in
                // The toolbar speed pull-down and Server ▸ Speed Limits re-render
                // from the refreshed session (onSessionChanged); rebuild the menu now too.
                self?.windowController?.refresh.refreshNow()
                self?.rebuildServerMenu()
            }
            controller.activeServerID = { [weak self] in self?.windowController?.refresh.activeServerConfig.id }
            controller.serviceProvider = { [weak self] server in
                // The active server reuses the live, already-resolved client.
                if let refresh = self?.windowController?.refresh, refresh.activeServerConfig.id == server.id,
                   let client = refresh.activeClient, let resolved = refresh.resolvedServer {
                    return .init(service: client, endpoint: SettingsConnectionPane.endpointLabel(resolved))
                }
                return try await SettingsWindowController.resolveService(server)
            }
            settingsController = controller
        }
        switch destination {
        case .lastSelection: controller.route(to: nil)
        case .general: controller.route(to: .general)
        case .activeServer(let tab):
            let id = windowController?.refresh.activeServerConfig.id ?? config.servers.first?.id
            controller.route(to: id.map { .server($0) } ?? .general, tab: tab, focusPresets: focusPresets)
        }
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
        if !TestIsolation.isActive { NSApp.activate(ignoringOtherApps: true) }
    }

    @objc private func showAboutPanel(_ sender: Any?) {
        let repoURL = URL(string: "https://github.com/nickv2002/Transmission-Remote-MacOS")!
        let linkStr = NSMutableAttributedString(string: String(localized: "GitHub Project"))
        let range = NSRange(location: 0, length: linkStr.length)
        linkStr.addAttribute(.link, value: repoURL, range: range)
        linkStr.addAttribute(.font, value: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize), range: range)
        NSApplication.shared.orderFrontStandardAboutPanel(options: [.credits: linkStr])
    }

    @objc private func revealPreferences(_ sender: Any?) {
        NSWorkspace.shared.activateFileViewerSelecting([PreferencesStore.storeURL])
    }

    @objc private func findInList(_ sender: Any?) {
        windowController?.focusSearch()
    }

    /// Finder squircle-jails the bundle icon too, but not a *custom* icon set on
    /// the bundle (an `Icon\r` file + Finder-info flag at the bundle root). A
    /// Sparkle update replaces the bundle, so re-apply whenever it's missing.
    /// Plain `codesign --verify` still passes afterwards (only `--strict` flags the
    /// root detritus). Release-only: in a Debug build the detritus would make
    /// Xcode's next incremental codesign of the product fail. Retries a few times:
    /// the very first launch of a freshly copied bundle was seen to miss once.
    /// Uses the multi-size `AppIcon.icns`: handing `setIcon` the single 1024px PNG
    /// makes IconServices log a fault (filed as an ExcUserFault report) while it
    /// synthesizes the smaller sizes.
    private func applyFinderIconIfNeeded(attempt: Int = 0) {
        #if !DEBUG
        let path = Bundle.main.bundlePath
        let marker = (path as NSString).appendingPathComponent("Icon\r")
        guard !FileManager.default.fileExists(atPath: marker),
              FileManager.default.isWritableFile(atPath: path), attempt < 4,
              let url = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
              let icon = NSImage(contentsOf: url) else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + (attempt == 0 ? 0 : 5)) { [weak self] in
            NSWorkspace.shared.setIcon(icon, forFile: path, options: [])
            self?.applyFinderIconIfNeeded(attempt: attempt + 1)
        }
        #endif
    }

    /// Asked once, on first launch, before Sparkle's updater starts. Returns
    /// whether automatic update checks should be enabled.
    private func presentAutoUpdatePrompt() -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = String(localized: "Automatically Check for Updates?")
        alert.informativeText = String(localized: "Transmission Remote can check for new versions automatically (at most once a day) and let you know when one is available. You can change this later in Settings.")
        alert.addButton(withTitle: String(localized: "Enable"))
        alert.addButton(withTitle: String(localized: "Disable"))
        return alert.runModal() == .alertFirstButtonReturn
    }

    private func presentStartupError(_ error: Error) {
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = String(localized: "Could not start")
        alert.informativeText = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        alert.addButton(withTitle: String(localized: "Quit"))
        alert.runModal()
        NSApp.terminate(nil)
    }

    // MARK: - Menu

    private func setupMainMenu() {
        let mainMenu = NSMenu()
        let appName = ProcessInfo.processInfo.processName

        // App menu.
        let appMenuItem = NSMenuItem()
        mainMenu.addItem(appMenuItem)
        let appMenu = NSMenu()
        let about = appMenu.addItem(withTitle: String(localized: "About \(appName)"),
                        action: #selector(showAboutPanel(_:)), keyEquivalent: "")
        about.target = self
        if let updaterController {
            let checkUpdate = appMenu.addItem(
                withTitle: String(localized: "Check for Update…"),
                action: #selector(SPUStandardUpdaterController.checkForUpdates(_:)),
                keyEquivalent: ""
            )
            checkUpdate.target = updaterController
        }
        appMenu.addItem(.separator())
        // Standard "Settings…" (⌘,) opens the native preferences window.
        let settings = appMenu.addItem(withTitle: String(localized: "Settings…"),
                        action: #selector(showSettings(_:)), keyEquivalent: ",")
        settings.target = self
        appMenu.addItem(.separator())
        // Standard Hide / Hide Others / Show All (⌘H, ⌥⌘H). Without these explicit
        // items the key equivalents are unbound and ⌘H does nothing.
        appMenu.addItem(withTitle: String(localized: "Hide \(appName)"),
                        action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthers = appMenu.addItem(withTitle: String(localized: "Hide Others"),
                        action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(withTitle: String(localized: "Show All"),
                        action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: String(localized: "Quit \(appName)"),
                        action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenuItem.submenu = appMenu

        // File menu.
        let fileMenuItem = NSMenuItem()
        mainMenu.addItem(fileMenuItem)
        let fileMenu = NSMenu(title: String(localized: "File"))
        let addFile = fileMenu.addItem(withTitle: String(localized: "Add Torrent File…"),
                                       action: #selector(addTorrentFile(_:)), keyEquivalent: "o")
        addFile.target = self
        let addLink = fileMenu.addItem(withTitle: String(localized: "Add Magnet or URL…"),
                                       action: #selector(addTorrentLink(_:)), keyEquivalent: "l")
        addLink.target = self
        fileMenu.addItem(.separator())
        fileMenu.addItem(withTitle: String(localized: "Import Server Profiles…"),
                         action: #selector(importServerProfiles(_:)), keyEquivalent: "").target = self
        fileMenu.addItem(withTitle: String(localized: "Export Server Profiles…"),
                         action: #selector(exportServerProfiles(_:)), keyEquivalent: "").target = self
        fileMenu.addItem(.separator())
        // Standard Close (⌘W) — routes via the responder chain to the key window,
        // so it closes the Settings window (and any other) with a nil target.
        fileMenu.addItem(withTitle: String(localized: "Close"),
                         action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        let reveal = fileMenu.addItem(withTitle: String(localized: "Reveal Preferences in Finder"),
                                      action: #selector(revealPreferences(_:)), keyEquivalent: "")
        reveal.target = self
        fileMenuItem.submenu = fileMenu

        // Edit menu (gives text fields standard cut/copy/paste + select all).
        let editMenuItem = NSMenuItem()
        mainMenu.addItem(editMenuItem)
        let editMenu = NSMenu(title: String(localized: "Edit"))
        // Undo/Redo route to the key window's undo manager (text fields; Settings'
        // Remove Server is undoable).
        editMenu.addItem(withTitle: String(localized: "Undo"), action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: String(localized: "Redo"), action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: String(localized: "Cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: String(localized: "Copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: String(localized: "Paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: String(localized: "Select All"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenu.addItem(.separator())
        // Torrent copy actions. "Copy Name" carries no key equivalent — the standard
        // Copy above (⌘C) already copies selected names when the table is focused
        // (shared `copy:` selector); a second ⌘C here would just duplicate it.
        editMenu.addItem(withTitle: String(localized: "Copy Name"),
                         action: #selector(MainWindowController.copyNameSelected(_:)), keyEquivalent: "")
        editMenu.addItem(withTitle: String(localized: "Copy Remote Path"),
                         action: #selector(MainWindowController.copyRemotePathSelected(_:)), keyEquivalent: "c")
            .keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(.separator())
        let find = editMenu.addItem(withTitle: String(localized: "Find"), action: #selector(findInList(_:)), keyEquivalent: "f")
        find.target = self
        editMenuItem.submenu = editMenu

        // View menu. The toolbar items are nil-targeted: they route to the key
        // window, and AppKit disables them when it has no toolbar (e.g. Settings).
        let viewMenuItem = NSMenuItem()
        mainMenu.addItem(viewMenuItem)
        let viewMenu = NSMenu(title: String(localized: "View"))
        statusIconsItem.target = self
        viewMenu.addItem(statusIconsItem)
        folderTreeItem.target = self
        viewMenu.addItem(folderTreeItem)
        ratioProgressItem.target = self
        viewMenu.addItem(ratioProgressItem)
        viewMenu.addItem(.separator())
        // Three checkable toggles, all "Show …": the two layout settings and the toolbar itself.
        titleBarItem.target = self
        viewMenu.addItem(titleBarItem)
        toolbarLabelsItem.target = self
        viewMenu.addItem(toolbarLabelsItem)
        toolbarItem.target = self
        viewMenu.addItem(toolbarItem)
        viewMenu.addItem(withTitle: String(localized: "Customize Toolbar…"),
                         action: #selector(NSWindow.runToolbarCustomizationPalette(_:)), keyEquivalent: "")
        viewMenuItem.submenu = viewMenu

        // Torrent menu — mirrors the right-click context menu. Targets are nil so
        // actions route through the first-responder chain to MainWindowController.
        let torrentMenuItem = NSMenuItem()
        mainMenu.addItem(torrentMenuItem)
        let torrentMenu = NSMenu(title: String(localized: "Torrent"))

        torrentMenu.addItem(withTitle: String(localized: "Start"),
                            action: #selector(MainWindowController.startSelected(_:)),
                            keyEquivalent: "s")
            .keyEquivalentModifierMask = [.command]
        torrentMenu.addItem(withTitle: String(localized: "Stop"),
                            action: #selector(MainWindowController.stopSelected(_:)),
                            keyEquivalent: ".")
            .keyEquivalentModifierMask = [.command]
        torrentMenu.addItem(withTitle: String(localized: "Force Start"),
                            action: #selector(MainWindowController.forceStartSelected(_:)),
                            keyEquivalent: "s")
            .keyEquivalentModifierMask = [.command, .option]

        torrentMenu.addItem(.separator())

        torrentMenu.addItem(withTitle: String(localized: "Verify"),
                            action: #selector(MainWindowController.verifySelected(_:)),
                            keyEquivalent: "")
        torrentMenu.addItem(withTitle: String(localized: "Reannounce"),
                            action: #selector(MainWindowController.reannounceSelected(_:)),
                            keyEquivalent: "")

        let queueSub = NSMenu(title: String(localized: "Queue"))
        for (title, tag) in [(String(localized: "Move to Top"), 0), (String(localized: "Move Up"), 1),
                              (String(localized: "Move Down"), 2), (String(localized: "Move to Bottom"), 3)] {
            queueSub.addItem(withTitle: title,
                             action: #selector(MainWindowController.queueMoveSelected(_:)),
                             keyEquivalent: "").tag = tag
        }
        torrentMenu.addItem(withTitle: String(localized: "Queue"), action: nil, keyEquivalent: "")
            .submenu = queueSub

        torrentMenu.addItem(withTitle: String(localized: "Bandwidth Group…"), action: #selector(MainWindowController.assignBandwidthGroupSelected(_:)), keyEquivalent: "")
        torrentMenu.addItem(withTitle: String(localized: "Add Label…"), action: #selector(MainWindowController.addLabelSelected(_:)), keyEquivalent: "")
        torrentMenu.addItem(withTitle: String(localized: "Remove Label…"), action: #selector(MainWindowController.removeLabelSelected(_:)), keyEquivalent: "")
        let prioritySub = NSMenu(title: String(localized: "Priority"))
        for p in [BandwidthPriority.high, .normal, .low] {
            prioritySub.addItem(withTitle: p.displayName,
                                action: #selector(MainWindowController.setPrioritySelected(_:)),
                                keyEquivalent: "").tag = p.rawValue
        }
        torrentMenu.addItem(withTitle: String(localized: "Priority"), action: nil, keyEquivalent: "")
            .submenu = prioritySub

        torrentMenu.addItem(.separator())

        torrentMenu.addItem(withTitle: String(localized: "Reveal in Finder"),
                            action: #selector(MainWindowController.revealInFinderSelected(_:)),
                            keyEquivalent: "r")
            .keyEquivalentModifierMask = [.command, .shift]
        torrentMenu.addItem(withTitle: String(localized: "Open"),
                            action: #selector(MainWindowController.openSelected(_:)),
                            keyEquivalent: "\r")
            .keyEquivalentModifierMask = [.command]

        torrentMenu.addItem(.separator())

        torrentMenu.addItem(withTitle: String(localized: "Rename…"),
                            action: #selector(MainWindowController.renameSelected(_:)),
                            keyEquivalent: "\r")
            .keyEquivalentModifierMask = []
        torrentMenu.addItem(withTitle: String(localized: "Move…"),
                            action: #selector(MainWindowController.moveSelected(_:)),
                            keyEquivalent: "m")
            .keyEquivalentModifierMask = [.command, .shift]

        torrentMenu.addItem(.separator())

        // "Remove Torrent" needs no confirmation; "Remove + Data…" does — Option skips it.
        torrentMenu.addItem(withTitle: String(localized: "Remove Torrent"),
                            action: #selector(MainWindowController.removeTorrentDirectly(_:)),
                            keyEquivalent: "\u{08}")
        do {
            let item = torrentMenu.addItem(withTitle: String(localized: "Remove Torrent + Data…"),
                                           action: #selector(MainWindowController.removeTorrentWithDataConfirm(_:)),
                                           keyEquivalent: "\u{08}")
            item.keyEquivalentModifierMask = [.command, .shift]
        }
        do {
            let alt = torrentMenu.addItem(withTitle: String(localized: "Remove + Data Without Confirmation"),
                                          action: #selector(MainWindowController.removeTorrentWithDataDirectly(_:)),
                                          keyEquivalent: "\u{08}")
            alt.isAlternate = true
            alt.keyEquivalentModifierMask = [.command, .shift, .option]
        }

        torrentMenuItem.submenu = torrentMenu

        // Server menu — lists the configured servers; the active one is checked.
        let serverMenuItem = NSMenuItem()
        mainMenu.addItem(serverMenuItem)
        serverMenu.delegate = self
        serverMenu.autoenablesItems = false
        serverMenuItem.submenu = serverMenu

        // Help menu — assigning it to NSApp.helpMenu gets the system's
        // built-in "Search" field for menu items for free.
        let helpMenuItem = NSMenuItem()
        mainMenu.addItem(helpMenuItem)
        let helpMenu = NSMenu(title: String(localized: "Help"))
        let projectHome = helpMenu.addItem(withTitle: String(localized: "\(appName) on GitHub"),
                                            action: #selector(openProjectHome), keyEquivalent: "")
        projectHome.target = self
        helpMenuItem.submenu = helpMenu

        NSApp.mainMenu = mainMenu
        NSApp.helpMenu = helpMenu
    }

    @objc private func openProjectHome(_ sender: Any?) {
        guard let url = URL(string: "https://github.com/nickv2002/Transmission-Remote-MacOS") else { return }
        NSWorkspace.shared.open(url)
    }

    /// Rebuild or update the Server submenu from the controller's configured servers,
    /// keeping checkmarks current on the active server.
    private func rebuildServerMenu() {
        guard let controller = windowController else {
            serverMenu.removeAllItems()
            return
        }
        let active = controller.refresh.currentServerName
        let available = controller.refresh.availableServerNames

        // Extract existing server names from the menu (all items prior to separator).
        let existingNames: [String] = serverMenu.items.compactMap { item in
            guard item.action == #selector(selectServer(_:)),
                  let name = item.representedObject as? String else { return nil }
            return name
        }

        // If the server list hasn't structurally changed, update states in-place.
        // This avoids destroying items while NSMenuTrackingSession or linked menu
        // dismissal holds references to them.
        if ServerMenuSync.canUpdateInPlace(existingNames: existingNames, available: available) {
            for item in serverMenu.items where item.action == #selector(selectServer(_:)) {
                let name = item.representedObject as? String
                item.state = (name == active) ? .on : .off
            }
            refreshSpeedSubmenu(controller)
            updateAccessItem(controller)
            return
        }

        // Structural change: rebuild the menu items.
        serverMenu.removeAllItems()
        for (index, name) in available.enumerated() {
            let item = serverMenu.addItem(withTitle: name,
                                          action: #selector(selectServer(_:)),
                                          keyEquivalent: ServerMenuSync.shortcutKey(forIndex: index))
            item.target = self
            item.representedObject = name
            item.state = (name == active) ? .on : .off
        }
        serverMenu.addItem(.separator())
        // ⌥⌘, — the conventional sibling of ⌘, (Settings…). Always enabled: an
        // offline server opens on its "Can't reach" state, with Retry.
        let optionsItem = serverMenu.addItem(withTitle: String(localized: "Server Settings…"),
                                            action: #selector(showServerSettings(_:)), keyEquivalent: ",")
        optionsItem.keyEquivalentModifierMask = [.command, .option]
        optionsItem.target = self
        let manageItem = serverMenu.addItem(withTitle: String(localized: "Manage Servers…"),
                                            action: #selector(manageServers(_:)), keyEquivalent: "")
        manageItem.target = self
        let accessItem = serverMenu.addItem(withTitle: String(localized: "Sign In to Cloudflare Access…"),
                                            action: #selector(signInToCloudflareAccess(_:)), keyEquivalent: "")
        accessItem.target = self
        accessItem.tag = Self.accessMenuItemTag
        updateAccessItem(controller)
        let refreshItem = serverMenu.addItem(withTitle: String(localized: "Refresh Now"),
                                              action: #selector(refreshNow(_:)), keyEquivalent: "r")
        refreshItem.target = self
        refreshItem.isEnabled = true
        // No ellipsis: it opens a read-only window that asks for nothing.
        let statisticsItem = serverMenu.addItem(withTitle: String(localized: "Statistics"),
                                                action: #selector(showServerStatistics(_:)), keyEquivalent: "y")
        statisticsItem.target = self
        serverMenu.addItem(.separator())
        let speedItem = serverMenu.addItem(withTitle: String(localized: "Speed Limits"), action: nil, keyEquivalent: "")
        speedItem.tag = Self.speedMenuItemTag
        refreshSpeedSubmenu(controller)
    }

    private static let speedMenuItemTag = 7001
    private static let accessMenuItemTag = 7002

    /// Server ▸ Sign In to Cloudflare Access…: enabled when the active server uses it.
    private func updateAccessItem(_ controller: MainWindowController) {
        serverMenu.items.first { $0.tag == Self.accessMenuItemTag }?.isEnabled = controller.canSignInToCloudflareAccess
    }

    @objc private func signInToCloudflareAccess(_ sender: Any?) {
        windowController?.signInToCloudflareAccess(sender)
    }

    /// Rebuild the Server ▸ Speed Limits submenu so it reflects the live session.
    private func refreshSpeedSubmenu(_ controller: MainWindowController) {
        guard let item = serverMenu.items.first(where: { $0.tag == Self.speedMenuItemTag }) else { return }
        item.submenu = controller.makeSpeedLimitsMenu()
    }

    /// View ▸ Show Title Bar: same setting as Settings ▸ General ▸ Title bar.
    @objc private func toggleTitleBar(_ sender: NSMenuItem) {
        var layout = config.toolbarLayout
        layout.titleBar = layout.showsTitle ? .hidden : .full
        setToolbarLayout(layout)
    }

    /// View ▸ Show Toolbar: `toggleToolbarShown` on the key window, but with a checkmark.
    @objc private func toggleToolbar(_ sender: NSMenuItem) {
        NSApp.keyWindow?.toggleToolbarShown(sender)
    }

    /// View ▸ Show Button Labels: same setting as Settings ▸ General ▸ Show button labels.
    @objc private func toggleToolbarLabels(_ sender: NSMenuItem) {
        var layout = config.toolbarLayout
        layout.showsLabels.toggle()
        setToolbarLayout(layout)
    }

    @objc private func toggleStatusIcons(_ sender: NSMenuItem) {
        config.showStatusIcons.toggle()
        persistConfigChange()
        settingsController?.showStatusIcons(config.showStatusIcons)
    }

    /// View ▸ Show Folder Tree, also on the sidebar's Folders heading.
    @objc func toggleFolderTree(_ sender: NSMenuItem) {
        config.showFolderTree.toggle()
        persistConfigChange()
        settingsController?.showFolderTree(config.showFolderTree)
    }

    @objc private func toggleRatioProgress(_ sender: NSMenuItem) {
        config.showSeedRatioProgress.toggle()
        persistConfigChange()
        settingsController?.showSeedRatioProgress(config.showSeedRatioProgress)
    }

    /// Persist toolbar-picker and View menu changes, and mirror them in Settings.
    private func setToolbarLayout(_ layout: ToolbarLayout) {
        config.toolbarLayout = layout
        persistConfigChange()
        settingsController?.showToolbarLayout(layout)
    }

    @objc private func showServerStatistics(_ sender: Any?) {
        guard let refresh = windowController?.refresh else { return }
        if statisticsController == nil { statisticsController = ServerStatisticsWindowController(refresh: refresh) }
        statisticsController?.showWindow(sender)
    }

    @objc private func refreshNow(_ sender: Any?) {
        windowController?.refresh.refreshNow()
    }

    @objc private func selectServer(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String else { return }
        windowController?.selectServer(name)
        rebuildServerMenu()
    }

    // MARK: - Imported servers

    /// Names in use in Settings that may not be saved yet.
    var reservedServerNames: [String] { settingsController?.serverNames ?? [] }

    /// Save imported servers, leaving any pending edits in Settings alone.
    func appendServers(_ servers: [ServerConfig]) {
        guard !servers.isEmpty else { return }
        config.servers += servers
        persistConfigChange()
        settingsController?.appendImportedProfiles(servers)
        rebuildServerMenu()
    }
}

// MARK: - Server menu refresh

extension AppDelegate: NSMenuItemValidation {
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(importServerProfiles(_:)) || item.action == #selector(exportServerProfiles(_:)) {
            return profileTransferWindow != nil
        }
        switch item {
        case titleBarItem:
            // With the toolbar hidden the title bar is always shown, so the item
            // reads checked and can't be changed.
            if NSApp.keyWindow?.toolbar?.isVisible == false {
                item.state = .on
                return false
            }
            item.state = config.toolbarLayout.showsTitle ? .on : .off
        case statusIconsItem: item.state = config.showStatusIcons ? .on : .off
        case folderTreeItem: item.state = config.showFolderTree ? .on : .off
        case ratioProgressItem: item.state = config.showSeedRatioProgress ? .on : .off
        case toolbarLabelsItem: item.state = config.toolbarLayout.showsLabels ? .on : .off
        case toolbarItem:
            let toolbar = NSApp.keyWindow?.toolbar
            item.state = toolbar?.isVisible == true ? .on : .off
            return toolbar != nil
        default: break
        }
        return true
    }
}

extension AppDelegate: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu === serverMenu { rebuildServerMenu() }
    }
}

// MARK: - AppleScript

/// Exposes app-level scriptable properties declared in `TransmissionRemote.sdef`'s
/// `application` class-extension. `NSApplication` has no scriptable properties of
/// its own for these keys, so it asks the delegate (via `delegateHandlesKey`) and,
/// when true, calls these `@objc` accessors directly on `self` for get/set.
/// Torrent access (`torrents` / `valueInTorrents(withUniqueID:)`) follows Cocoa
/// Scripting's to-many-relationship convention, keyed on `hashString` (stable
/// across daemon restarts) rather than the RPC-assigned numeric id.
extension AppDelegate {
    private static let scriptableAppKeys: Set<String> = [
        "torrents", "selection", "currentServer", "connectionState", "refreshInterval",
        "autoCheckForUpdates", "showAddOptions", "addLinksFromClipboard",
        "searchText", "searchMode",
    ]

    func application(_ sender: NSApplication, delegateHandlesKey key: String) -> Bool {
        Self.scriptableAppKeys.contains(key)
    }

    // `NSArray` (not `[ScriptableTorrent]`) return types below, built via
    // `NSArray(array:)` rather than an implicit Swift-array-literal bridge:
    // returning a genuinely empty native Swift array left Cocoa Scripting
    // trying to send `-objectSpecifier` to `Swift.__EmptyArrayStorage` itself
    // and failing to coerce the (empty) result to the `torrent` Apple Event
    // type — confirmed live via Console ("...returned nil when sent
    // -objectSpecifier (is it not overridden?)").

    @objc var torrents: NSArray {
        NSArray(array: scriptable(windowController?.torrents))
    }

    /// Scripts name torrents by hash, so they see none before the hashes arrive.
    private func scriptable(_ torrents: [Torrent]?) -> [ScriptableTorrent] {
        (torrents ?? []).filter(\.isIdentified).map(ScriptableTorrent.init)
    }

    @objc func valueInTorrents(withUniqueID uniqueID: Any) -> Any? {
        guard let hash = uniqueID as? String, !hash.isEmpty,
              let torrent = windowController?.torrents.first(where: { $0.hashString == hash }) else {
            return nil
        }
        return ScriptableTorrent(torrent)
    }

    @objc var selection: NSArray {
        get { NSArray(array: scriptable(windowController?.selectedTorrents)) }
        set {
            let ids = (newValue as? [ScriptableTorrent])?.map { $0.torrent.id } ?? []
            windowController?.selectTorrents(withIds: Set(ids))
        }
    }

    @objc var currentServer: String {
        get { windowController?.refresh.currentServerName ?? "" }
        set {
            guard windowController?.refresh.availableServerNames.contains(newValue) == true else { return }
            windowController?.selectServer(newValue)
            rebuildServerMenu()
        }
    }

    @objc var connectionState: String {
        switch windowController?.refresh.state ?? .idle {
        case .idle, .connecting: return "connecting"
        case .connected: return "connected"
        case .failed: return "failed"
        }
    }

    @objc var refreshInterval: Double {
        get { config.refreshSeconds }
        set {
            config.refreshSeconds = max(1, newValue)
            persistConfigChange()
        }
    }

    @objc var autoCheckForUpdates: Bool {
        get { config.autoCheckForUpdates }
        set {
            config.autoCheckForUpdates = newValue
            persistConfigChange()
        }
    }

    @objc var showAddOptions: Bool {
        get { config.showAddOptions }
        set {
            config.showAddOptions = newValue
            persistConfigChange()
        }
    }

    @objc var addLinksFromClipboard: Bool {
        get { config.addLinksFromClipboard }
        set {
            config.addLinksFromClipboard = newValue
            persistConfigChange()
        }
    }

    @objc var searchText: String {
        get { windowController?.currentSearchText ?? "" }
        set { windowController?.setSearchText(newValue) }
    }

    @objc var searchMode: String {
        get { windowController?.searchMode == .fuzzy ? "fuzzy" : "exact" }
        set { windowController?.setSearchMode(newValue.lowercased() == "fuzzy" ? .fuzzy : .exact) }
    }

    /// Persist a preference change made outside the Settings window (AppleScript,
    /// View menu) and apply it live — mirrors the
    /// Settings window's General tab (no reconnect for these keys) and keeps the
    /// Settings window, if open, in sync with the preferences store.
    private func persistConfigChange() {
        do {
            try PreferencesStore.save(config)
        } catch {
            NSLog("Failed to save preferences: \(error.localizedDescription)")
        }
        windowController?.applyConfig(config)
        updaterController?.updater.automaticallyChecksForUpdates = config.autoCheckForUpdates
    }
}

extension AppDelegate: UNUserNotificationCenterDelegate {
    /// While the main window is in front the list already shows it: file the
    /// notification in Notification Center without a banner or sound.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        await MainActor.run {
            guard let window = windowController?.window else { return [.banner, .list, .sound] }
            let inFront = NSApp.isActive && window.isVisible && !window.isMiniaturized
                && window.occlusionState.contains(.visible)
            return inFront ? [.list] : [.banner, .list, .sound]
        }
    }

    /// A click brings the window forward and selects the torrents it names, when
    /// they're on the server in view.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse) async {
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier else { return }
        let info = response.notification.request.content.userInfo
        let serverID = (info[DownloadNotifications.Post.serverKey] as? String).flatMap(UUID.init(uuidString:))
        let hashes = info[DownloadNotifications.Post.hashesKey] as? [String] ?? []
        await MainActor.run {
            guard let controller = windowController else { return }
            let sameServer = serverID == controller.refresh.activeServerConfig.id
            controller.reveal(hashes: sameServer ? hashes : [])
        }
    }
}
