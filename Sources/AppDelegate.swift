import AppKit
#if !DEBUG
import Sparkle
#endif
import UserNotifications

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private(set) var windowController: MainWindowController?
    private(set) var menuBarStatusItem: NSStatusItem?
    /// The Server menu's submenu, rebuilt on demand from the configured servers.
    private let serverMenu = NSMenu(title: String(localized: "Server"))
    private let startAllTorrentsItem = NSMenuItem(title: String(localized: "Start All Torrents…"),
                                                  action: #selector(startAllTorrents(_:)), keyEquivalent: "")
    private let stopAllTorrentsItem = NSMenuItem(title: String(localized: "Stop All Torrents…"),
                                                 action: #selector(stopAllTorrents(_:)), keyEquivalent: "")
    private let titleBarItem = NSMenuItem(title: String(localized: "Show Title Bar"),
                                           action: #selector(toggleTitleBar(_:)), keyEquivalent: "")
    private let toolbarItem = NSMenuItem(title: String(localized: "Show Toolbar"),
                                         action: #selector(toggleToolbar(_:)), keyEquivalent: "")
    private let toolbarLabelsItem = NSMenuItem(title: String(localized: "Show Button Labels"),
                                               action: #selector(toggleToolbarLabels(_:)), keyEquivalent: "")
    private let sidebarLabelsItem = NSMenuItem(title: String(localized: "Show Labels in Sidebar"),
                                               action: #selector(toggleSidebarLabels(_:)), keyEquivalent: "")
    /// The one Settings window (General + per-server settings), created lazily on first open.
    private var settingsController: SettingsWindowController?
    private var statisticsController: ServerStatisticsWindowController?
    private var downloadNotifications: DownloadNotifications?
    private var watchFolderProcessor: WatchFolderProcessor?
    private var watchFolderRevision: UInt64 = 0
    private var isStoppingWatchFolder = false
    private var watchFolderReceiptAvailable = true
    /// The live app config (servers + poll interval), kept in sync with the
    /// preferences store and the Settings window.
    private var config = AppConfig.default
    #if !DEBUG
    private var updaterController: SPUStandardUpdaterController?
    #endif
    /// URLs delivered via `application(_:open:)` before the window controller
    /// exists (cold launch by opening a `.torrent` or clicking a magnet link). Held here and flushed once
    /// `applicationDidFinishLaunching` has built the controller.
    private var pendingURLs: [URL] = []
    var profileTransferPanels = ProfileTransferPanels.system
    private var profileTransferInProgress = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        var isFirstRun = false
        // Single-window app: keeps AppKit from adding Show Tab Bar / Show All Tabs
        // to the View menu.
        NSWindow.allowsAutomaticWindowTabbing = false
        #if !DEBUG
        // Release updates can replace a locally built Debug bundle.
        // Sparkle must be initialized before setupMainMenu() so the
        // "Check for Update…" item can target the controller. Its automatic
        // background checking is deliberately NOT started yet — the app decides
        // (via the first-run prompt / saved preference below) before any check
        // can fire, so it never races Sparkle's own built-in permission prompt.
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
        applyFinderIconIfNeeded()
        setupMainMenu()

        do {
            (config, isFirstRun) = try PreferencesStore.loadReportingFirstRun()
        } catch {
            presentStartupError(error)
            return
        }

        // Bring the first-run UI forward without stealing focus in isolated tests.
        if !TestIsolation.isActive {
            NSApp.activate(ignoringOtherApps: true)
        }

        #if !DEBUG
        let hasPromptedKey = "HasPromptedAutoUpdateCheck"
        if !TestIsolation.isActive, !UserDefaults.standard.bool(forKey: hasPromptedKey) {
            config.autoCheckForUpdates = presentAutoUpdatePrompt()
            try? PreferencesStore.save(config)
            UserDefaults.standard.set(true, forKey: hasPromptedKey)
        }
        updaterController?.updater.automaticallyChecksForUpdates = config.autoCheckForUpdates
        updaterController?.startUpdater()
        #endif

        let controller = MainWindowController(config: config)
        windowController = controller
        controller.onToolbarLayoutChange = { [weak self] in self?.setToolbarLayout($0) }
        controller.onServerSettings = { [weak self] in self?.showServerSettings(nil) }
        controller.onEditPresets = { [weak self] in self?.openSettings(.activeServer(.speed), focusPresets: true) }
        controller.onSessionObserved = { [weak self] info in
            guard let self else { return }
            statisticsController?.synchronizeConnection()
            guard let settings = settingsController, settings.window?.isVisible == true else { return }
            settings.sessionObserved(info, serverID: windowController?.refresh.activeServerConfig.id)
        }
        controller.onConnectionStateChanged = { [weak self] in
            self?.statisticsController?.synchronizeConnection()
        }
        configureDownloadNotifications(for: controller.refresh)
        updateWatchFolder()
        updateMenuBarStatusItem()
        controller.showWindow(nil)
        rebuildServerMenu()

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
        !hasUsableMenuBarStatusItem
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard menuBarStatusItem != nil, mainWindowNeedsReopening else { return true }
        showMainWindowFromMenuBar(nil)
        return false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let properties = windowController?.propertiesPane
        guard properties?.hasUnsavedEdits == true || properties?.applying == true
                || settingsController?.hasPendingEdits == true else {
            guard watchFolderProcessor != nil else { return .terminateNow }
            DispatchQueue.main.async { self.finishTermination(true) }
            return .terminateLater
        }
        // Apply / Discard / Cancel; Apply is a server round trip, so answer later.
        // The Properties tab is asked first, then Settings.
        DispatchQueue.main.async { [self] in
            if hasUsableMenuBarStatusItem {
                if NSApp.isHidden { NSApp.unhide(nil) }
                if !TestIsolation.isActive { NSApp.activate() }
            }
            let afterProperties: @MainActor (Bool) -> Void = { ok in
                guard ok else { self.finishTermination(false); return }
                guard let settings = self.settingsController, settings.hasPendingEdits else {
                    self.finishTermination(true)
                    return
                }
                settings.confirmQuit { self.finishTermination($0) }
            }
            if let properties {
                properties.confirmQuit(host: windowController?.window, afterProperties)
            } else {
                afterProperties(true)
            }
        }
        return .terminateLater
    }

    private func finishTermination(_ approved: Bool) {
        guard approved, let processor = watchFolderProcessor else {
            NSApp.reply(toApplicationShouldTerminate: approved)
            return
        }
        guard !isStoppingWatchFolder else { return }
        isStoppingWatchFolder = true
        watchFolderRevision += 1
        let revision = watchFolderRevision
        Task {
            await processor.stop(revision: revision)
            NSApp.reply(toApplicationShouldTerminate: true)
        }
    }

    private var hasUsableMenuBarStatusItem: Bool {
        menuBarStatusItem?.isVisible == true && menuBarStatusItem?.menu != nil
    }

    private var mainWindowNeedsReopening: Bool {
        guard let window = windowController?.window else { return false }
        return NSApp.isHidden || !window.isVisible || window.isMiniaturized
    }

    private func updateMenuBarStatusItem() {
        if config.keepInMenuBarOnClose, menuBarStatusItem == nil {
            let appName = "Transmission Remote"
            if let icon = NSImage(systemSymbolName: "arrow.up.arrow.down.circle", accessibilityDescription: appName) {
                let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
                if let button = item.button {
                    icon.isTemplate = true
                    button.image = icon
                    button.toolTip = appName
                    button.setAccessibilityLabel(appName)
                    button.setAccessibilityIdentifier("menu-bar-transmission-remote")

                    let menu = NSMenu()
                    menu.addItem(withTitle: String(localized: "Open Transmission Remote"),
                                 action: #selector(showMainWindowFromMenuBar(_:)), keyEquivalent: "").target = self
                    menu.addItem(withTitle: String(localized: "Settings…"),
                                 action: #selector(showSettingsFromMenuBar(_:)), keyEquivalent: "").target = self
                    menu.addItem(.separator())
                    menu.addItem(withTitle: String(localized: "Quit \(appName)"),
                                 action: #selector(NSApplication.terminate(_:)), keyEquivalent: "").target = NSApp
                    item.menu = menu
                    item.isVisible = true
                    menuBarStatusItem = item
                } else {
                    NSStatusBar.system.removeStatusItem(item)
                }
            }
        }

        let hideDock = config.keepInMenuBarOnClose && config.hideDockIcon && hasUsableMenuBarStatusItem
        let policy: NSApplication.ActivationPolicy = hideDock ? .accessory : .regular
        // Keep the status item if AppKit cannot yet restore the Dock icon.
        guard NSApp.activationPolicy() == policy || NSApp.setActivationPolicy(policy) else { return }
        if !config.keepInMenuBarOnClose, let item = menuBarStatusItem {
            NSStatusBar.system.removeStatusItem(item)
            menuBarStatusItem = nil
        }
    }

    @objc private func showMainWindowFromMenuBar(_ sender: Any?) {
        guard let controller = windowController else { return }
        if NSApp.isHidden { NSApp.unhide(sender) }
        if controller.window?.isMiniaturized == true { controller.window?.deminiaturize(sender) }
        controller.showWindow(sender)
        if !TestIsolation.isActive { NSApp.activate() }
    }

    @objc private func showSettingsFromMenuBar(_ sender: Any?) {
        if NSApp.isHidden { NSApp.unhide(sender) }
        showSettings(sender)
    }

    private func updateWatchFolder() {
        guard !isStoppingWatchFolder else { return }
        if watchFolderProcessor == nil, config.watchFolder.enabled {
            watchFolderProcessor = WatchFolderProcessor(onReceiptAvailabilityChanged: { [weak self] available in
                DispatchQueue.main.async { [weak self] in
                    guard let self, !isStoppingWatchFolder else { return }
                    watchFolderReceiptAvailable = available
                    settingsController?.generalPane.watchFolderReceiptAvailable = available
                }
            })
        }
        guard let processor = watchFolderProcessor else { return }
        watchFolderRevision += 1
        let revision = watchFolderRevision
        let snapshot = config
        Task { await processor.update(config: snapshot, revision: revision) }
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
    }

    func applicationDidHide(_ notification: Notification) {
        windowController?.updatePollingVisibility()
        statisticsController?.synchronizeConnection()
    }

    func applicationDidUnhide(_ notification: Notification) {
        windowController?.updatePollingVisibility()
        statisticsController?.synchronizeConnection()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        downloadNotifications?.refreshAuthorization()
    }

    private func configureDownloadNotifications(for refresh: RefreshController) {
        guard !TestIsolation.isActive else { return }
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        let notifications = DownloadNotifications(environment: .system(center))
        notifications.onChange = { [weak self, weak notifications, weak refresh] in
            refresh?.setDownloadNotificationsAuthorized(notifications?.canDeliver == true)
            self?.settingsController?.generalPane.reloadDownloadNotificationStatus()
        }
        refresh.onDownloadCompleted = { [weak notifications] names in
            let count = names.count
            Task { await notifications?.deliver(completedCount: count) }
        }
        downloadNotifications = notifications
        notifications.setEnabled(config.notifyOnDownloadCompletion)
    }

    /// Clicked `magnet:` links, and Dock drop / "Open With" of `.torrent` files.
    func application(_ application: NSApplication, open urls: [URL]) {
        if let windowController {
            if menuBarStatusItem != nil, mainWindowNeedsReopening { showMainWindowFromMenuBar(nil) }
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
            controller.downloadNotifications = downloadNotifications
            controller.generalPane.watchFolderReceiptAvailable = watchFolderReceiptAvailable
            controller.onChange = { [weak self] updated in
                guard let self else { return }
                self.config = updated
                do {
                    try PreferencesStore.save(updated)
                } catch {
                    NSLog("Failed to save preferences: \(error.localizedDescription)")
                }
                self.windowController?.applyConfig(updated)
                self.downloadNotifications?.setEnabled(updated.notifyOnDownloadCompletion)
                self.updateWatchFolder()
                self.updateMenuBarStatusItem()
                self.rebuildServerMenu()
                #if !DEBUG
                self.updaterController?.updater.automaticallyChecksForUpdates = updated.autoCheckForUpdates
                #endif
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
        NSWorkspace.shared.activateFileViewerSelecting([PreferencesStore.overrideStoreURL ?? PreferencesStore.storeURL])
    }

    private var profileTransferWindow: NSWindow? {
        guard !profileTransferInProgress, let window = NSApp.keyWindow ?? windowController?.window,
              window.isVisible, window.sheetParent == nil, window.attachedSheet == nil else { return nil }
        return window
    }

    @objc private func importServerProfiles(_ sender: Any?) {
        guard let parent = profileTransferWindow else { return }
        profileTransferInProgress = true
        Task { [self] in
            defer { profileTransferInProgress = false }
            guard let url = await profileTransferPanels.open(parent) else { return }
            do {
                let document = try await Task.detached { try ProfileTransfer.read(from: url) }.value
                guard parent.isVisible, parent.attachedSheet == nil else { return }
                let preview = planImport(document)
                let sheet = ProfileTransferPreviewSheet(preview: preview, legacy: document.format == .legacyINI)
                guard await sheet.present(on: parent), parent.isVisible else { return }
                let currentPlan = planImport(document)
                guard currentPlan.rows == preview.rows else {
                    await showProfileTransferError(String(localized: "Couldn’t import server profiles"),
                                                   detail: String(localized: "Saved server profiles changed. Open Import Server Profiles again to review the updated list."),
                                                   on: parent)
                    return
                }
                guard !currentPlan.additions.isEmpty else { return }
                var updated = config
                updated.servers.append(contentsOf: currentPlan.additions)
                // Imported profiles contain no secrets. Write the local file
                // atomically without changing existing Keychain entries.
                try PreferencesStore.save(updated, to: PreferencesStore.overrideStoreURL ?? PreferencesStore.storeURL)
                config = updated
                settingsController?.appendImportedProfiles(currentPlan.additions)
                windowController?.applyConfig(updated)
                rebuildServerMenu()
            } catch {
                await showProfileTransferError(String(localized: "Couldn’t import server profiles"), detail: error.localizedDescription, on: parent)
            }
        }
    }

    private func planImport(_ document: ProfileTransfer.Document) -> ProfileTransfer.Preview {
        document.preview(against: config.servers, reservedNames: settingsController?.profileImportReservedNames ?? [])
    }

    @objc private func exportServerProfiles(_ sender: Any?) {
        guard let parent = profileTransferWindow else { return }
        profileTransferInProgress = true
        Task { [self] in
            defer { profileTransferInProgress = false }
            guard let url = await profileTransferPanels.save(parent) else { return }
            guard !Self.isProtectedProfileExportDestination(url) else {
                await showProfileTransferError(String(localized: "Couldn’t export server profiles"),
                                               detail: String(localized: "Choose a file that doesn’t replace Transmission Remote’s preferences or import history."),
                                               on: parent)
                return
            }
            let profiles = config.servers
            do {
                try await Task.detached {
                    try ProfileTransfer.export(profiles).write(to: url, options: .atomic)
                }.value
            } catch {
                await showProfileTransferError(String(localized: "Couldn’t export server profiles"), detail: error.localizedDescription, on: parent)
            }
        }
    }

    private static func isProtectedProfileExportDestination(_ url: URL) -> Bool {
        let protected = [PreferencesStore.storeURL, PreferencesStore.overrideStoreURL, PreferencesStore.legacyConfigURL,
                         WatchFolderProcessor.defaultReceiptURL,
                         PreferencesStore.supportDirectory.appendingPathComponent("watch-folder-receipts.json")].compactMap { $0 }
        let path = url.resolvingSymlinksInPath().standardizedFileURL.path
        let attributes: Set<URLResourceKey> = [.fileResourceIdentifierKey]
        let fileID = (try? url.resourceValues(forKeys: attributes))?.fileResourceIdentifier as? NSObject
        return protected.contains { candidate in
            if candidate.resolvingSymlinksInPath().standardizedFileURL.path == path { return true }
            guard let fileID, let other = (try? candidate.resourceValues(forKeys: attributes))?.fileResourceIdentifier else {
                return false
            }
            return fileID.isEqual(other)
        }
    }

    private func showProfileTransferError(_ title: String, detail: String, on parent: NSWindow) async {
        guard parent.isVisible, parent.attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: String(localized: "OK"))
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            alert.beginSheetModal(for: parent) { _ in continuation.resume() }
        }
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

    #if !DEBUG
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
    #endif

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
        #if !DEBUG
        let checkUpdate = appMenu.addItem(
            withTitle: String(localized: "Check for Update…"),
            action: #selector(SPUStandardUpdaterController.checkForUpdates(_:)),
            keyEquivalent: ""
        )
        checkUpdate.target = updaterController
        #endif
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
        fileMenu.addItem(withTitle: String(localized: "Import Server Profiles…"), action: #selector(importServerProfiles(_:)), keyEquivalent: "").target = self
        fileMenu.addItem(withTitle: String(localized: "Export Server Profiles…"), action: #selector(exportServerProfiles(_:)), keyEquivalent: "").target = self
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
        // Keep the window layout controls grouped together.
        titleBarItem.target = self
        viewMenu.addItem(titleBarItem)
        toolbarLabelsItem.target = self
        viewMenu.addItem(toolbarLabelsItem)
        toolbarItem.target = self
        viewMenu.addItem(toolbarItem)
        viewMenu.addItem(withTitle: String(localized: "Customize Toolbar…"),
                         action: #selector(NSWindow.runToolbarCustomizationPalette(_:)), keyEquivalent: "")
        viewMenu.addItem(.separator())
        sidebarLabelsItem.target = self
        viewMenu.addItem(sidebarLabelsItem)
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
        let prioritySub = NSMenu(title: String(localized: "Priority"))
        for p in [BandwidthPriority.high, .normal, .low] {
            prioritySub.addItem(withTitle: p.localizedName,
                                action: #selector(MainWindowController.setPrioritySelected(_:)),
                                keyEquivalent: "").tag = p.rawValue
        }
        torrentMenu.addItem(withTitle: String(localized: "Priority"), action: nil, keyEquivalent: "")
            .submenu = prioritySub
        MainWindowController.addLabelMenuItems(to: torrentMenu)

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
        defer {
            let enabled = controller.canChangeAllTorrents
            startAllTorrentsItem.isEnabled = enabled
            stopAllTorrentsItem.isEnabled = enabled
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
        let statisticsItem = serverMenu.addItem(withTitle: String(localized: "Statistics…"),
                                                action: #selector(showServerStatistics(_:)), keyEquivalent: "")
        statisticsItem.target = self
        statisticsItem.isEnabled = true
        serverMenu.addItem(.separator())
        startAllTorrentsItem.target = self
        stopAllTorrentsItem.target = self
        serverMenu.addItem(startAllTorrentsItem)
        serverMenu.addItem(stopAllTorrentsItem)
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
    @objc private func toggleSidebarLabels(_ sender: NSMenuItem) {
        windowController?.toggleSidebarLabels()
    }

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

    /// Persist toolbar-picker and View menu changes, and mirror them in Settings.
    private func setToolbarLayout(_ layout: ToolbarLayout) {
        config.toolbarLayout = layout
        persistConfigChange()
        settingsController?.showToolbarLayout(layout)
    }

    @objc private func refreshNow(_ sender: Any?) {
        windowController?.refresh.refreshNow()
    }

    @objc private func startAllTorrents(_ sender: Any?) {
        windowController?.confirmChangingAllTorrents(.start)
    }

    @objc private func stopAllTorrents(_ sender: Any?) {
        windowController?.confirmChangingAllTorrents(.stop)
    }

    @objc private func showServerStatistics(_ sender: Any?) {
        guard let refresh = windowController?.refresh else { return }
        if statisticsController == nil {
            statisticsController = ServerStatisticsWindowController(refresh: refresh)
        }
        statisticsController?.showWindow(sender)
    }

    @objc private func selectServer(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String else { return }
        windowController?.selectServer(name)
        rebuildServerMenu()
    }
}

extension AppDelegate: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        await MainActor.run {
            let window = windowController?.window
            let mainWindowIsVisible = NSApp.isActive && !NSApp.isHidden
                && window?.isVisible == true && window?.isMiniaturized == false
            return mainWindowIsVisible ? [.list] : [.list, .banner]
        }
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
        case toolbarLabelsItem: item.state = config.toolbarLayout.showsLabels ? .on : .off
        case toolbarItem:
            let toolbar = NSApp.keyWindow?.toolbar
            item.state = toolbar?.isVisible == true ? .on : .off
            return toolbar != nil
        case sidebarLabelsItem:
            item.state = windowController?.sidebar.showsLabels == true ? .on : .off
            return windowController != nil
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
        NSArray(array: (windowController?.torrents ?? []).map(ScriptableTorrent.init))
    }

    @objc func valueInTorrents(withUniqueID uniqueID: Any) -> Any? {
        guard let hash = uniqueID as? String,
              let torrent = windowController?.torrents.first(where: { $0.hashString == hash }) else {
            return nil
        }
        return ScriptableTorrent(torrent)
    }

    @objc var selection: NSArray {
        get { NSArray(array: (windowController?.selectedTorrents ?? []).map(ScriptableTorrent.init)) }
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
        #if !DEBUG
        updaterController?.updater.automaticallyChecksForUpdates = config.autoCheckForUpdates
        #endif
    }
}
