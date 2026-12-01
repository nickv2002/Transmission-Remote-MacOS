import AppKit
import Testing

/// The unified Settings window's server tabs, driven against a stub service.
/// Ported from the standalone Server Options window tests: the accessibility
/// identifiers and controls are the same, now embedded in Settings ▸ <server>.
@Suite("Server Settings native controls", .serialized)
@MainActor
struct ServerSettingsWindowTests {
    private static let server = ServerConfig(name: "Isolated test server", host: "127.0.0.1", port: 19091,
                                             useHTTPS: false, rpcPath: "/transmission/rpc")

    private func controller(service: OptionsStub = OptionsStub(), servers: [ServerConfig] = [Self.server],
                            failing: Bool = false) async throws -> SettingsWindowController {
        _ = NSApplication.shared
        SettingsWindowController.remembersUIState = false
        let c = SettingsWindowController(config: AppConfig(servers: servers, refreshSeconds: 4, currentServer: servers[0].name))
        c.serviceProvider = { _ in
            if failing { throw ServerOptionsError(message: "Connection refused.") }
            return .init(service: service, endpoint: "http://127.0.0.1:19091")
        }
        c.route(to: .server(servers[0].id), tab: .transfers)
        try await waitUntil { failing ? c.remote[servers[0].id]?.load != .loading : c.form.session?.editor != nil }
        c.window?.contentView?.layoutSubtreeIfNeeded()
        return c
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<200 where !condition() { try await Task.sleep(for: .milliseconds(5)) }
        #expect(condition())
    }

    private func type(_ text: String, into field: NSTextField, _ c: SettingsWindowController) {
        field.stringValue = text
        c.form.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
    }

    @Test func allSettingsHaveNativeControlsAndFiveServerTabs() async throws {
        let c = try await controller()
        #expect(c.tabView.tabViewItems.map(\.label) == ["Connection", "Transfers", "Speed", "Network", "Advanced"])
        #expect(Set(c.form.controls.keys) == Set(ServerOption.allCases))
        #expect(c.form.controls[.scheduleDays]?.count == 7)
        #expect(c.form.controls[.encryption]?.first is NSPopUpButton)
        #expect(c.form.controls[.downloadDir]?.first is NSTextField)
        #expect(c.form.controls[.incompleteEnabled]?.first is NSButton)
        #expect(c.nameLabel.stringValue == "Isolated test server")
        #expect(c.window?.title == "Settings — Isolated test server")
    }

    @Test func checkboxDependenciesAndValuesStayInSync() async throws {
        let service = OptionsStub()
        let c = try await controller(service: service)
        let toggle = try #require(c.form.controls[.downEnabled]?.first as? NSButton)
        #expect(c.form.controls[.down]?.first?.isEnabled == true)
        toggle.performClick(nil)
        #expect(c.form.session?.editor?.flag(.downEnabled) == false)
        #expect(c.form.controls[.down]?.first?.isEnabled == false)
        #expect(c.form.controls[.down]?.first?.stringValue == "100")
        #expect(await service.writes.isEmpty)
        #expect(c.applyButton.isEnabled)
        toggle.performClick(nil)
        #expect(c.form.controls[.down]?.first?.isEnabled == true)
        #expect(c.form.session?.editor?.isDirty == false)
        #expect(!c.applyButton.isEnabled)
    }

    @Test func dayButtonsEncodeSundayAsBitZero() async throws {
        let c = try await controller()
        let days = try #require(c.form.controls[.scheduleDays])
        #expect(days.map(\.tag) == [1, 2, 3, 4, 5, 6, 0])
        for control in days {
            let button = try #require(control as? NSButton)
            if button.tag != 0 { button.performClick(nil) }
        }
        #expect(c.form.session?.editor?.text(.scheduleDays) == "1")
        #expect(try c.form.session?.editor?.patch()[.scheduleDays] == .int(1))
    }

    @Test func unsupportedControlsAreDisabled() async throws {
        let service = OptionsStub()
        await service.replace(ServerOptionsSnapshot(version: "old", values: [.downloadDir: .string("/data")]))
        let c = try await controller(service: service)
        #expect(c.form.controls[.downloadDir]?.first?.isEnabled == true)
        #expect(c.form.controls[.downEnabled]?.first?.isEnabled == false)
        #expect(c.form.controls[.down]?.first?.isEnabled == false)
        #expect(c.form.controls[.down]?.first?.toolTip == "Not supported by this server.")
        #expect(c.form.controls[.blocklistEnabled]?.first?.isEnabled == false)
        #expect(c.form.controls[.blocklistURL]?.first?.isEnabled == false)
        #expect(!c.form.blocklistButton.isEnabled)
        #expect(c.form.blocklistNotice.stringValue == "Blocklist updates are unavailable on this server.")
    }

    @Test func blocklistUsesSavedURLAndLeavesUnrelatedEditsPending() async throws {
        let service = OptionsStub()
        var snapshot = ServerOptionsFixtures.snapshot
        snapshot.values[.blocklistEnabled] = .bool(false)
        snapshot.values[.blocklistURL] = .string("https://example.invalid/original.txt")
        snapshot.blocklistSize = 0
        await service.replace(snapshot)
        await service.configureBlocklistUpdate(count: 1, aggregate: 2)
        let c = try await controller(service: service)
        c.selectTab(.network)
        let group = try #require(c.form.groupViews["Blocklist"])
        #expect(!group.isExpanded)
        group.disclosure.performClick(nil)
        let toggle = try #require(c.form.controls[.blocklistEnabled]?.first as? NSButton)
        let url = try #require(c.form.controls[.blocklistURL]?.first as? NSTextField)
        let destination = try #require(c.form.controls[.downloadDir]?.first as? NSTextField)
        let button = c.form.blocklistButton
        #expect(group.isExpanded)
        #expect(toggle.state == .off)
        #expect(url.isEnabled)
        #expect(button.isEnabled)
        #expect(c.form.blocklistCount.stringValue == "0 rules loaded")

        type("https://example.invalid/replacement.txt", into: url, c)
        #expect(c.applyButton.isEnabled)
        #expect(!button.isEnabled)
        #expect(c.form.blocklistNotice.stringValue == "Click Apply before updating the blocklist.")
        type("https://example.invalid/original.txt", into: url, c)
        toggle.performClick(nil)
        #expect(!button.isEnabled)
        toggle.performClick(nil)
        type("/data/pending", into: destination, c)
        #expect(button.isEnabled)
        #expect(await service.blocklistUpdates == 0)

        button.performClick(nil)
        #expect(c.working)
        #expect(!button.isEnabled)
        #expect(c.statusLabel.stringValue.hasPrefix("Updating blocklist on"))
        try await waitUntil { !c.working }
        #expect(await service.blocklistUpdates == 1)
        #expect(await service.writes.isEmpty)
        // The application bundle supplies the singular form outside the hostless test runner.
        let count = 1
        let serverName = Self.server.name
        #expect(c.statusLabel.stringValue == String(localized: "Blocklist updated on “\(serverName)”. Downloaded \(count) rules."))
        #expect(c.form.blocklistCount.stringValue == "2 rules loaded")
        #expect(c.form.session?.editor?.text(.downloadDir) == "/data/pending")
        #expect(c.applyButton.isEnabled)
        #expect(button.isEnabled)
    }

    @Test func blocklistUpdateKeepsItsOriginalServerWhenSettingsSelectionChanges() async throws {
        let first = OptionsStub()
        let second = OptionsStub()
        await first.configureBlocklistUpdate(count: 2, aggregate: 3)
        let other = ServerConfig(name: "Other server", host: "127.0.0.2", port: 19091,
                                 useHTTPS: false, rpcPath: "/transmission/rpc")
        let c = try await controller(service: first, servers: [Self.server, other])
        await first.configure(delay: .milliseconds(40))
        c.serviceProvider = { server in
            #expect(server.id == other.id)
            return .init(service: second, endpoint: "http://127.0.0.2:19091")
        }
        c.selectTab(.network)
        c.form.groupViews["Blocklist"]?.setExpanded(true)
        try #require(c.form.blocklistButton.isEnabled)
        c.form.blocklistButton.performClick(nil)
        c.route(to: .server(other.id), tab: .network)
        #expect(c.selectedServerID == other.id)
        #expect(!c.form.blocklistButton.isEnabled)
        try await waitUntil { !c.working && c.form.session?.editor != nil }

        #expect(await first.blocklistUpdates == 1)
        #expect(await second.blocklistUpdates == 0)
        #expect(c.form.blocklistCount.stringValue != "3 rules loaded")
        #expect(!c.statusLabel.stringValue.contains("Blocklist updated on “\(other.name)”"))
    }

    @Test func invalidBlocklistURLShowsValidationAfterFocusingField() async throws {
        let service = OptionsStub()
        let c = try await controller(service: service)
        let url = try #require(c.form.controls[.blocklistURL]?.first as? NSTextField)
        let group = try #require(c.form.groupViews["Blocklist"])
        let savedURL = url.stringValue
        type("ftp://blocklist.invalid/list", into: url, c)
        #expect(c.applyButton.isEnabled)
        #expect(!group.isExpanded)
        c.applySettings(nil)
        try await waitUntil { !c.working }

        #expect(c.selectedTab == .network)
        #expect(group.isExpanded)
        #expect(c.statusLabel.stringValue == "Enter an HTTP or HTTPS URL.")
        #expect(c.statusLabel.textColor == .systemRed)
        #expect(!c.form.blocklistButton.isEnabled)
        #expect(c.revertButton.isEnabled)
        #expect(await service.writes.isEmpty)
        #expect(await service.blocklistUpdates == 0)

        c.revertSettings(nil)
        try await waitUntil { !c.working }
        #expect(url.stringValue == savedURL)
        #expect(c.form.blocklistButton.isEnabled)
    }

    @Test func unverifiedBlocklistUpdateOffersRevertAndPreservesDraftUntilRevert() async throws {
        let service = OptionsStub()
        await service.configureBlocklistUpdate(count: -1, aggregate: 8)
        let c = try await controller(service: service)
        let destination = try #require(c.form.controls[.downloadDir]?.first as? NSTextField)
        let savedPath = destination.stringValue
        type("/data/pending", into: destination, c)
        c.selectTab(.network)
        c.form.groupViews["Blocklist"]?.setExpanded(true)
        c.form.blocklistButton.performClick(nil)
        try await waitUntil { !c.working }

        #expect(c.statusLabel.stringValue == "Couldn’t verify whether the blocklist on “\(Self.server.name)” was updated. Click Revert to load the server’s current values.")
        #expect(!c.form.blocklistNotice.isHidden)
        #expect(c.revertButton.isEnabled)
        #expect(!c.form.blocklistButton.isEnabled)
        #expect(c.form.session?.editor?.text(.downloadDir) == "/data/pending")

        c.revertSettings(nil)
        try await waitUntil { !c.working }
        #expect(c.form.blocklistCount.stringValue == "8 rules loaded")
        #expect(c.form.blocklistButton.isEnabled)
        #expect(c.form.session?.editor?.text(.downloadDir) == savedPath)
        #expect(await service.writes.isEmpty)
    }

    @Test func newlyAvailableFieldsLoseUnavailablePlaceholderAfterReload() async throws {
        let service = OptionsStub()
        await service.replace(ServerOptionsSnapshot(version: "old", values: [.downloadDir: .string("/data")]))
        let c = try await controller(service: service)
        let path = try #require(c.form.controls[.addedScript]?.first as? NSTextField)
        #expect(path.placeholderString == "Unavailable")
        var available = ServerOptionsFixtures.snapshot
        available.values[.addedScript] = .string("")
        await service.replace(available)
        try await c.form.session?.load()
        c.form.render()
        #expect(path.isEnabled)
        #expect(path.stringValue.isEmpty)
        #expect(path.placeholderString == "/path/on/server")
        #expect(path.toolTip == nil)
    }

    @Test func typingAndSwitchingTabsDoNotSaveOrDiscard() async throws {
        let service = OptionsStub()
        let c = try await controller(service: service)
        let field = try #require(c.form.controls[.downloadDir]?.first as? NSTextField)
        type("/data/new destination", into: field, c)
        c.selectTab(.network)
        c.selectTab(.connection)
        c.selectTab(.transfers)
        #expect(c.form.session?.editor?.text(.downloadDir) == "/data/new destination")
        #expect(field.stringValue == "/data/new destination")
        #expect(c.window?.isDocumentEdited == true)
        #expect(c.isDirty(Self.server.id))
        #expect(await service.writes.isEmpty)
    }

    @Test func routingIntoTheOpenWindowKeepsEdits() async throws {
        let service = OptionsStub()
        let c = try await controller(service: service)
        type("/data/kept", into: try #require(c.form.controls[.downloadDir]?.first as? NSTextField), c)
        c.route(to: .server(Self.server.id), tab: .speed)
        c.route(to: nil)
        #expect(c.selectedTab == .speed)
        #expect(c.form.session?.editor?.text(.downloadDir) == "/data/kept")
        #expect(await service.writes.isEmpty)
    }

    @Test func reopeningAHiddenWindowKeepsUnsavedEdits() async throws {
        let service = OptionsStub()
        let c = try await controller(service: service)
        let config = AppConfig(servers: [Self.server], refreshSeconds: 4, currentServer: Self.server.name)
        type("/data/still here", into: try #require(c.form.controls[.downloadDir]?.first as? NSTextField), c)
        c.window?.orderOut(nil)   // closed-looking: minimized and hidden windows aren't visible either
        c.reopen(with: config)
        #expect(c.form.session?.editor?.text(.downloadDir) == "/data/still here")
        #expect(c.isDirty(Self.server.id))
        // With nothing pending, reopening re-seeds from the saved config.
        c.revertSettings(nil)
        try await waitUntil { !c.working }   // Revert refetches the server's values
        var renamed = Self.server
        renamed.name = "Renamed elsewhere"
        c.reopen(with: AppConfig(servers: [renamed], refreshSeconds: 4, currentServer: renamed.name))
        #expect(c.editor.servers.first?.name == "Renamed elsewhere")
        #expect(await service.writes.isEmpty)
    }

    @Test func revertDiscardsEditsAndLoadsTheServersCurrentValues() async throws {
        let service = OptionsStub()
        let c = try await controller(service: service)
        #expect(!c.revertButton.isEnabled)
        type("/data/discard me", into: try #require(c.form.controls[.downloadDir]?.first as? NSTextField), c)
        c.connectionPane.downPresetsField.stringValue = "1, 2"
        c.connectionPane.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification,
                                                           object: c.connectionPane.downPresetsField))
        #expect(c.revertButton.isEnabled)
        var changed = ServerOptionsFixtures.snapshot
        changed.values[.down] = .int(777)   // changed by another client meanwhile
        await service.replace(changed)
        let reads = await service.reads
        c.revertSettings(nil)
        try await waitUntil { !c.working && c.form.session?.editor?.text(.down) == "777" }
        #expect(await service.reads > reads, "Revert refetches, covering what Reload did")
        #expect(c.form.session?.editor?.text(.downloadDir) != "/data/discard me")
        #expect(c.connectionPane.downPresetsField.stringValue == SpeedPresets.format(Self.server.downSpeedPresets))
        #expect(!c.isDirty(Self.server.id))
        #expect(await service.writes.isEmpty)
        #expect(!c.revertButton.isEnabled)
    }

    @Test func revertClearsAFailedWriteSoApplyWorksAgain() async throws {
        let service = OptionsStub()
        let c = try await controller(service: service)
        type("250", into: try #require(c.form.controls[.down]?.first as? NSTextField), c)
        await service.configure(rejectWrite: true)
        c.applySettings(nil)
        try await waitUntil { !c.working }
        #expect(c.form.session?.needsReload == true)
        #expect(c.statusLabel.stringValue.contains("Revert"))
        await service.configure()
        c.revertSettings(nil)
        try await waitUntil { !c.working && c.form.session?.needsReload == false }
        #expect(c.revertButton.isEnabled == false)
        type("260", into: try #require(c.form.controls[.down]?.first as? NSTextField), c)
        #expect(c.applyButton.isEnabled)
    }

    @Test func makeDefaultFooterButtonAppliesImmediately() async throws {
        let other = ServerConfig(name: "Other", host: "127.0.0.2", port: 1, useHTTPS: false, rpcPath: "/r")
        let c = try await controller(servers: [Self.server, other])
        var saved: [AppConfig] = []
        c.onChange = { saved.append($0) }
        #expect(c.defaultButton.title == "Default")
        c.window?.contentView?.layoutSubtreeIfNeeded()
        let footer = [c.addButtonForTesting, c.removeButton, c.defaultButton]
        // Constraints act on the alignment rect (the frame adds the bezel's inset).
        #expect(Set(footer.map { $0.alignmentRect(forFrame: $0.frame).height }) == [SettingsWindowController.footerButtonHeight])
        #expect(Set(footer.map(\.frame.height)).count == 1)
        #expect(c.defaultButton.frame.minX > c.removeButton.frame.maxX + 20, "Default is right-justified")
        #expect(c.defaultButton.accessibilityLabel() == "Make this the default server")
        #expect(c.defaultButton.toolTip == "Make this the default server")
        #expect(!c.defaultButton.isEnabled, "the selected server is already the default")
        c.route(to: .server(other.id))
        #expect(c.defaultButton.isEnabled)
        c.defaultButton.performClick(nil)
        #expect(saved.last?.currentServer == "Other")
        #expect(!c.defaultButton.isEnabled)
        c.route(to: .general)
        #expect(!c.defaultButton.isEnabled)
        // An unsaved new server can't be the default yet.
        let index = c.editor.addServer()
        c.sidebar.reloadData()
        c.route(to: .server(c.editor.servers[index].id), tab: .connection)
        #expect(!c.defaultButton.isEnabled)
    }

    @Test func testConnectionLivesInTheConnectionFormAndWorksWhenBlocked() async throws {
        let c = try await controller(failing: true)
        let button = c.connectionPane.testButton
        #expect(button.isDescendant(of: c.connectionPane.view))
        #expect(button.accessibilityIdentifier() == "server-settings-test-connection")
        #expect(button.isEnabled, "offline server")
        let index = c.editor.addServer()
        c.sidebar.reloadData()
        c.route(to: .server(c.editor.servers[index].id), tab: .connection)
        #expect(button.isEnabled, "unsaved new server")
        #expect(!button.isHiddenOrHasHiddenAncestor)
    }

    @Test func applyButtonCommitsAndRefreshesControls() async throws {
        let service = OptionsStub()
        let c = try await controller(service: service)
        var applied = 0
        c.onApplied = { _ in applied += 1 }
        let field = try #require(c.form.controls[.downloadDir]?.first as? NSTextField)
        type("/data/new destination", into: field, c)
        c.applySettings(nil)
        try await waitUntil { c.form.session?.editor?.isDirty == false && !c.working }
        #expect(await service.writes == [[.downloadDir: .string("/data/new destination")]])
        #expect(field.stringValue == "/data/new destination")
        #expect(c.window?.isDocumentEdited == false)
        #expect(applied == 1)
    }

    @Test func anInvalidPortBlocksApplyWithItsMessage() async throws {
        let c = try await controller()
        var saved: [AppConfig] = []
        c.onChange = { saved.append($0) }
        c.selectTab(.connection)
        let host = c.connectionPane.hostField
        host.stringValue = "127.0.0.9"
        c.connectionPane.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: host))
        #expect(c.applyButton.isEnabled)
        let port = c.connectionPane.portField
        for bad in ["0", "65536", "90a1", ""] {
            port.stringValue = bad
            c.connectionPane.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: port))
            #expect(!c.applyButton.isEnabled, "\(bad)")
            #expect(c.statusLabel.stringValue == "Enter a port number from 1 to 65535.")
            c.applySettings(nil)   // e.g. from the close prompt
            #expect(saved.isEmpty)
        }
        port.stringValue = "9092"
        c.connectionPane.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: port))
        #expect(c.applyButton.isEnabled)
        c.applySettings(nil)
        try await waitUntil { !saved.isEmpty }
        #expect(saved.last?.servers.first?.port == 9092)
    }

    @Test func removeFollowsTheEditorsRuleAndReorderIsNotGated() async throws {
        let other = ServerConfig(name: "Other", host: "127.0.0.2", port: 1, useHTTPS: false, rpcPath: "/r")
        let c = try await controller(servers: [Self.server, other])
        #expect(c.removeButton.isEnabled)
        // Another server with pending edits (possible via Undo of Remove): removing this one waits.
        var edited = c.editor.servers[1]; edited.host = "127.0.0.3"
        c.editor.updateServer(at: 1, to: edited, normalizeName: true)
        c.updateFooter()
        #expect(!c.removeButton.isEnabled)
        #expect(c.tableView(c.sidebar, pasteboardWriterForRow: 3) != nil, "reorder never persists the other server's edits")
    }

    @Test func returnAndEscapeNeverApplyOrRevert() async throws {
        let service = OptionsStub()
        let c = try await controller(service: service)
        #expect(c.applyButton.keyEquivalent.isEmpty)
        #expect(c.revertButton.keyEquivalent.isEmpty)
        type("/data/typed", into: try #require(c.form.controls[.downloadDir]?.first as? NSTextField), c)
        let window = try #require(c.window)
        for key in ["\r", "\u{1b}"] {
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: key, charactersIgnoringModifiers: key,
                isARepeat: false, keyCode: key == "\r" ? 36 : 53))
            #expect(!window.performKeyEquivalent(with: event))
        }
        #expect(await service.writes.isEmpty)
        #expect(c.form.session?.editor?.text(.downloadDir) == "/data/typed")
    }

    @Test func applyWritesTheServerBeforeSavingPresetsAndAFailureKeepsBoth() async throws {
        let service = OptionsStub()
        let c = try await controller(service: service)
        var saved: [AppConfig] = []
        c.onChange = { saved.append($0) }
        c.selectTab(.speed)
        c.connectionPane.downPresetsField.stringValue = "11, 22"
        c.connectionPane.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification,
                                                           object: c.connectionPane.downPresetsField))
        type("250", into: try #require(c.form.controls[.down]?.first as? NSTextField), c)

        await service.configure(rejectWrite: true)
        c.applySettings(nil)
        try await waitUntil { !c.working }
        #expect(saved.isEmpty, "nothing is saved on this Mac when the server write fails")
        #expect(c.editor.isServerDirty(Self.server.id))
        #expect(c.form.session?.editor?.text(.down) == "250")
        #expect(c.statusLabel.textColor == .systemRed)

        await service.configure()
        try await c.form.session?.load()   // the failed write requires a reload
        type("250", into: try #require(c.form.controls[.down]?.first as? NSTextField), c)
        c.applySettings(nil)
        try await waitUntil { !c.working && !saved.isEmpty }
        #expect(await service.writes.last == [.down: .int(250)])
        #expect(saved.last?.servers.first?.downSpeedPresets == [11, 22])
        #expect(!c.isDirty(Self.server.id))
    }

    @Test func layoutAllTabsInLightAndDarkAtMinimumSize() async throws {
        let c = try await controller()
        let window = try #require(c.window)
        window.setContentSize(NSSize(width: 760, height: 560))
        for group in c.form.groupViews.values { group.setExpanded(true) }
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            window.appearance = NSAppearance(named: appearance)
            for pane in ServerOption.Pane.allCases {
                c.selectTab(.init(pane))
                let content = try #require(window.contentView)
                content.layoutSubtreeIfNeeded()
                for field in ServerOption.definitions where field.pane == pane {
                    for control in c.form.controls[field.key] ?? [] where !control.isHiddenOrHasHiddenAncestor {
                        #expect(control.bounds.width > 10)
                        #expect(control.bounds.height > 10)
                        #expect(!control.hasAmbiguousLayout)
                    }
                }
            }
        }
    }

    // MARK: - Custom headers

    /// The text field inside the header table's cell at (`row`, `column`).
    private func headerField(_ c: SettingsWindowController, row: Int, column: Int, make: Bool = false) -> NSTextField? {
        (c.connectionPane.headersTable.tableView.view(atColumn: column, row: row, makeIfNecessary: make)
            as? NSTableCellView)?.textField
    }

    /// Types `text` into the header table's cell at (`row`, `column`) as a keystroke would.
    private func typeHeader(_ text: String, row: Int, column: Int, _ c: SettingsWindowController) throws {
        let table = c.connectionPane.headersTable
        table.tableView.layoutSubtreeIfNeeded()
        let field = try #require(headerField(c, row: row, column: column, make: true))
        field.stringValue = text
        table.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
    }

    @Test func headersTableShowsTheServersHeadersWithSecureValues() async throws {
        var server = Self.server
        server.headers = [CustomHeader(name: "X-Client-Id", value: "id.access"),
                          CustomHeader(name: "X-Client-Secret", value: "s3cr3t")]
        let c = try await controller(servers: [server])
        c.selectTab(.connection)
        c.window?.contentView?.layoutSubtreeIfNeeded()
        let table = c.connectionPane.headersTable
        #expect(table.view.isDescendant(of: c.connectionPane.view))
        #expect(table.tableView.numberOfRows == 2)
        #expect(headerField(c, row: 1, column: 0, make: true)?.stringValue == "X-Client-Secret")
        let value = headerField(c, row: 1, column: 1, make: true)
        #expect(value is NSSecureTextField)
        #expect(value?.stringValue == "s3cr3t")
        #expect(table.addButton.isEnabled)
        #expect(!table.removeButton.isEnabled, "nothing selected")
        #expect(!c.applyButton.isEnabled)
    }

    @Test func addingAHeaderBlocksApplyUntilNamedThenSavesNameAndValue() async throws {
        let c = try await controller()
        var saved: [AppConfig] = []
        c.onChange = { saved.append($0) }
        c.selectTab(.connection)
        c.connectionPane.headersCheckbox.performClick(nil)   // headers are off until turned on
        c.window?.contentView?.layoutSubtreeIfNeeded()
        let table = c.connectionPane.headersTable

        table.addHeader()
        #expect(table.tableView.numberOfRows == 1)
        #expect(!c.applyButton.isEnabled)
        #expect(c.statusLabel.stringValue == "Enter a name for each custom header.")
        c.applySettings(nil)
        #expect(saved.isEmpty)

        try typeHeader("X-Client-Id", row: 0, column: 0, c)
        try typeHeader("id.access", row: 0, column: 1, c)
        #expect(c.applyButton.isEnabled)
        #expect(c.statusLabel.textColor != .systemRed)
        c.applySettings(nil)
        try await waitUntil { !saved.isEmpty }
        #expect(saved.last?.servers.first?.headers == [CustomHeader(name: "X-Client-Id", value: "id.access")])
    }

    @Test func aReservedHeaderNameBlocksApplyWithItsMessage() async throws {
        let c = try await controller()
        var saved: [AppConfig] = []
        c.onChange = { saved.append($0) }
        c.selectTab(.connection)
        c.connectionPane.headersCheckbox.performClick(nil)   // headers are off until turned on
        c.window?.contentView?.layoutSubtreeIfNeeded()
        c.connectionPane.headersTable.addHeader()
        try typeHeader("Host", row: 0, column: 0, c)
        try typeHeader("elsewhere", row: 0, column: 1, c)

        #expect(!c.applyButton.isEnabled)
        #expect(c.statusLabel.stringValue == "“Host” is set by macOS and can’t be overridden.")
        #expect(c.statusLabel.textColor == .systemRed)
        let name = try #require(headerField(c, row: 0, column: 0))
        #expect(name.textColor == .systemRed)
        #expect(name.toolTip == "“Host” is set by macOS and can’t be overridden.")
        c.applySettings(nil)
        #expect(saved.isEmpty)

        try typeHeader("X-Host-Hint", row: 0, column: 0, c)
        #expect(name.textColor == .controlTextColor)
        #expect(c.applyButton.isEnabled)
    }

    /// Red is unreadable on the accent-colored selection, so a flagged name
    /// follows the selected-text color there and turns red again elsewhere.
    @Test func aFlaggedNameStaysReadableOnTheEmphasizedSelection() async throws {
        let c = try await controller()
        c.selectTab(.connection)
        c.window?.contentView?.layoutSubtreeIfNeeded()
        c.connectionPane.headersTable.addHeader()
        try typeHeader("Host", row: 0, column: 0, c)
        let cell = try #require(c.connectionPane.headersTable.tableView.view(atColumn: 0, row: 0, makeIfNecessary: false)
            as? NSTableCellView)
        cell.backgroundStyle = .emphasized
        #expect(cell.textField?.textColor == .controlTextColor)
        cell.backgroundStyle = .normal
        #expect(cell.textField?.textColor == .systemRed)
        try typeHeader("X-Fine", row: 0, column: 0, c)
        #expect(cell.textField?.textColor == .controlTextColor)
    }

    @Test func removingAHeaderMarksTheServerDirtyAndSavesWithoutIt() async throws {
        var server = Self.server
        server.headers = [CustomHeader(name: "X-A", value: "1"), CustomHeader(name: "X-B", value: "2")]
        let c = try await controller(servers: [server])
        var saved: [AppConfig] = []
        c.onChange = { saved.append($0) }
        c.selectTab(.connection)
        c.window?.contentView?.layoutSubtreeIfNeeded()
        let table = c.connectionPane.headersTable
        table.tableView.selectRowIndexes([0], byExtendingSelection: false)
        #expect(table.removeButton.isEnabled)
        table.removeHeaders()
        #expect(table.tableView.numberOfRows == 1)
        #expect(c.applyButton.isEnabled)
        c.applySettings(nil)
        try await waitUntil { !saved.isEmpty }
        #expect(saved.last?.servers.first?.headers == [CustomHeader(name: "X-B", value: "2")])
    }

    @Test func revertRestoresTheSavedHeaders() async throws {
        var server = Self.server
        server.headers = [CustomHeader(name: "X-A", value: "1")]
        let c = try await controller(servers: [server])
        c.selectTab(.connection)
        c.window?.contentView?.layoutSubtreeIfNeeded()
        try typeHeader("rotated", row: 0, column: 1, c)
        #expect(c.applyButton.isEnabled)
        c.revertSettings(nil)
        try await waitUntil { !c.revertButton.isEnabled }
        #expect(c.connectionPane.headersTable.headers == server.headers)
        #expect(!c.applyButton.isEnabled)
    }

    /// The form rebuilds the server from its fields; the Access flag (no control
    /// of its own yet) must ride along with an edit to another field.
    @Test func editingAnotherFieldKeepsTheCloudflareAccessFlag() async throws {
        var server = Self.server
        server.useCloudflareAccess = true
        let c = try await controller(servers: [server])
        var saved: [AppConfig] = []
        c.onChange = { saved.append($0) }
        c.selectTab(.connection)
        let host = c.connectionPane.hostField
        host.stringValue = "127.0.0.7"
        c.connectionPane.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: host))
        c.applySettings(nil)
        try await waitUntil { !saved.isEmpty }
        #expect(saved.last?.servers.first?.useCloudflareAccess == true)
        #expect(saved.last?.servers.first?.host == "127.0.0.7")
    }

    /// Each switchable section shows its details only while its checkbox is on,
    /// and the Access section comes before the custom headers.
    @Test func sectionsShowTheirDetailsOnlyWhenTurnedOn() async throws {
        let c = try await controller()
        c.selectTab(.connection)
        c.window?.contentView?.layoutSubtreeIfNeeded()
        let pane = c.connectionPane
        pane.setProxyExpanded(true, remember: false)
        #expect(!pane.showsAccessDetails && !pane.showsHeaderDetails)
        pane.accessCheckbox.performClick(nil)
        #expect(pane.showsAccessDetails && !pane.showsHeaderDetails)
        pane.headersCheckbox.performClick(nil)
        #expect(pane.showsHeaderDetails)
        c.window?.contentView?.layoutSubtreeIfNeeded()
        let access = pane.accessCheckbox.convert(pane.accessCheckbox.bounds, to: nil)
        let headers = pane.headersCheckbox.convert(pane.headersCheckbox.bounds, to: nil)
        #expect(access.minY > headers.minY, "Cloudflare Access sits above Custom Headers")
        pane.accessCheckbox.performClick(nil)
        #expect(!pane.showsAccessDetails)
    }

    /// The Access Proxy group is closed by default, with both features off, and
    /// opens by itself when one is on or a header needs fixing.
    @Test func accessProxyGroupIsCollapsedByDefault() async throws {
        let c = try await controller()
        c.selectTab(.connection)
        let pane = c.connectionPane
        #expect(!pane.proxyExpanded)
        #expect(!pane.useCloudflareAccess && !pane.useCustomHeaders)
        #expect(!pane.showsAccessDetails && !pane.showsHeaderDetails)
        #expect(pane.accessCheckbox.isHidden || pane.accessCheckbox.superview != nil)
        var server = pane.currentServer()
        server.useCustomHeaders = true
        server.headers = [CustomHeader(name: "X-Token", value: "t")]
        pane.load(server)
        #expect(pane.proxyExpanded && pane.showsHeaderDetails, "an enabled feature is never hidden")
        pane.load(ServerConfig(name: "Plain", host: "h", port: 9091, useHTTPS: false, rpcPath: "/transmission/rpc"))
        #expect(!pane.proxyExpanded, "a server that doesn't use it starts closed again")
        pane.headersTable.addHeader()
        pane.headersTable.load([CustomHeader(name: "Bad Name", value: "x")])
        pane.useCustomHeadersForTesting(true)
        _ = pane.firstInvalidControl
        #expect(pane.proxyExpanded, "an invalid header opens the group")
    }

    /// Headers that won't be sent are kept but don't block Apply, and the
    /// checkbox is saved with the server.
    @Test func turnedOffHeadersAreKeptButNotValidated() async throws {
        var server = Self.server
        server.headers = [CustomHeader(name: "Host", value: "bad")]
        server.useCustomHeaders = false
        let c = try await controller(servers: [server])
        var saved: [AppConfig] = []
        c.onChange = { saved.append($0) }
        c.selectTab(.connection)
        let pane = c.connectionPane
        #expect(pane.headersCheckbox.state == .off && !pane.showsHeaderDetails)
        pane.headersCheckbox.performClick(nil)
        #expect(!c.applyButton.isEnabled, "turned on, the reserved name blocks Apply")
        pane.headersCheckbox.performClick(nil)
        #expect(!c.applyButton.isEnabled, "back to the saved state")
        let host = pane.hostField
        host.stringValue = "127.0.0.8"
        pane.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: host))
        #expect(c.applyButton.isEnabled)
        c.applySettings(nil)
        try await waitUntil { !saved.isEmpty }
        #expect(saved.last?.servers.first?.headers == server.headers)
        #expect(saved.last?.servers.first?.useCustomHeaders == false)
    }

    // MARK: - Cloudflare Access

    /// A controller whose stub browser never finishes, over in-memory sessions.
    private func accessController() -> AccessSignInController {
        AccessSignInController(sessions: AccessSessions(store: InMemoryAccessSessionStore()), environment: {
            AccessSignIn.Environment(session: URLSession(configuration: StubURLProtocol.configuration()),
                                     openBrowser: { _ in true })
        })
    }

    @Test func turningOnAccessWaitsForApplyBeforeSignIn() async throws {
        let c = try await controller()
        c.accessSignIn = accessController()
        var saved: [AppConfig] = []
        c.onChange = { saved.append($0) }
        c.selectTab(.connection)
        let pane = c.connectionPane
        #expect(pane.accessCheckbox.state == .off)
        #expect(!pane.accessSignInButton.isEnabled)

        pane.accessCheckbox.performClick(nil)
        #expect(c.applyButton.isEnabled)
        #expect(pane.accessStatus.stringValue.hasPrefix("Click Apply"))
        #expect(!pane.accessSignInButton.isEnabled)

        c.applySettings(nil)
        try await waitUntil { !saved.isEmpty }
        #expect(saved.last?.servers.first?.useCloudflareAccess == true)
        #expect(pane.accessSignInButton.isEnabled)
        #expect(pane.accessStatus.stringValue == "Not signed in.")
        #expect(!pane.accessSignOutButton.isEnabled)
        #expect(pane.accessCancelButton.isHidden)
    }

    @Test func aSignedInServerShowsItAndCanSignOut() async throws {
        var server = Self.server
        server.useCloudflareAccess = true
        let c = try await controller(servers: [server])
        let access = accessController()
        try access.sessions.setSession(AccessStub.Deployment().session(expiresAt: Date().addingTimeInterval(600),
                                                                      signedInAt: Date()), for: server.id)
        c.accessSignIn = access
        c.selectTab(.connection)
        let pane = c.connectionPane
        #expect(pane.accessStatus.stringValue.hasPrefix("Signed in · "))
        #expect(pane.accessSignInButton.title == "Sign In Again…")
        #expect(pane.accessSignOutButton.isEnabled)
        pane.accessSignOutButton.performClick(nil)
        #expect(access.sessions.session(for: server.id)?.isSignedIn == false)
        #expect(pane.accessStatus.stringValue == "Not signed in.")
        #expect(pane.accessSignInButton.title == "Sign In…")
    }

    @Test func signingInShowsWaitingWithCancel() async throws {
        var server = Self.server
        server.useCloudflareAccess = true
        let c = try await controller(servers: [server])
        c.accessSignIn = accessController()
        c.selectTab(.connection)
        let pane = c.connectionPane
        pane.accessSignInButton.performClick(nil)
        // The server is plain HTTP: the sign-in explains that it needs HTTPS.
        #expect(pane.accessStatus.stringValue.contains("HTTPS"))
        #expect(pane.accessStatus.textColor == .systemRed)

        var https = server
        https.host = StubURLProtocol.uniqueHost()
        https.useHTTPS = true
        c.accessSignIn.signIn(server: https)
        c.selectTab(.connection)
        // Not the selected server's id, so render the waiting phase directly.
        pane.renderAccess(session: nil, phase: .waiting(URL(string: "https://x.cloudflareaccess.com/cdn-cgi/access/oauth/authorization")), saved: true)
        #expect(!pane.accessCancelButton.isHidden)
        #expect(!pane.accessCopyLinkButton.isHidden && pane.accessCopyLinkButton.isEnabled)
        #expect(!pane.accessSignInButton.isEnabled)
        c.accessSignIn.cancel(server: https.id)

        pane.renderAccess(session: nil, phase: .failed("Other."), saved: true)
        #expect(pane.accessStatus.stringValue == "Other.")
        #expect(pane.accessCancelButton.isHidden && pane.accessCopyLinkButton.isHidden)
    }

    /// Test Connection must probe as the selected server, or the Access token
    /// (looked up by server id) isn't sent and Access turns the probe away.
    @Test func testConnectionProbesUnderTheSelectedServersID() async throws {
        var server = Self.server
        server.useCloudflareAccess = true
        let c = try await controller(servers: [server])
        c.selectTab(.connection)
        let host = c.connectionPane.hostField
        host.stringValue = "edited.example.com"
        c.connectionPane.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: host))
        let probed = c.formServer()
        #expect(probed.id == server.id)
        #expect(probed.host == "edited.example.com")
        #expect(probed.useCloudflareAccess)
    }

    /// The Connection form is taller than the minimum window, so it scrolls
    /// rather than forcing the window taller.
    @Test func connectionTabScrollsAtMinimumSize() async throws {
        let c = try await controller()
        let window = try #require(c.window)
        window.setContentSize(NSSize(width: 760, height: 560))
        c.selectTab(.connection)
        window.contentView?.layoutSubtreeIfNeeded()
        #expect(window.contentView?.frame.height == 560)
        let scroll = try #require(c.connectionPane.view as? NSScrollView)
        let document = try #require(scroll.documentView)
        #expect(document.frame.height > scroll.contentView.bounds.height)
        #expect(c.connectionPane.accessCheckbox.isDescendant(of: document))
    }

    @Test func plainHTTPToAnyNetworkHostShowsAWarningUnderHost() async throws {
        let c = try await controller()
        c.selectTab(.connection)
        let pane = c.connectionPane
        #expect(pane.plainHTTPWarning.isHiddenOrHasHiddenAncestor, "plain HTTP to this Mac is fine")
        pane.hostField.stringValue = "127.0.0.1, 10.0.1.2, nas.example.com"
        pane.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: pane.hostField))
        #expect(!pane.plainHTTPWarning.isHiddenOrHasHiddenAncestor)
        let text = pane.plainHTTPWarning.stringValue
        #expect(text.contains("10.0.1.2") && text.contains("nas.example.com"), "a LAN address warns too")
        #expect(!text.contains("127.0.0.1"))
        #expect(text.contains("crosses a network unencrypted"))
        pane.httpsCheckbox.performClick(nil)
        #expect(pane.plainHTTPWarning.isHiddenOrHasHiddenAncestor, "HTTPS clears it")
    }

    @Test func headersTableFitsAtMinimumSize() async throws {
        let c = try await controller()
        let window = try #require(c.window)
        window.setContentSize(NSSize(width: 760, height: 560))
        c.selectTab(.connection)
        c.connectionPane.setProxyExpanded(true, remember: false)   // the group is collapsed until opened
        c.connectionPane.headersCheckbox.performClick(nil)   // headers are off until turned on
        window.contentView?.layoutSubtreeIfNeeded()
        let table = c.connectionPane.headersTable
        #expect(table.view.bounds.width >= 300)
        #expect(table.view.bounds.height > 100)
        #expect(!table.view.hasAmbiguousLayout)
        #expect(!table.addButton.hasAmbiguousLayout)
    }

    @Test func trackerEditorExposesNativeTextAccessibilityAndKeepsMultilineDraft() async throws {
        let c = try await controller()
        let area = try #require(c.form.controls[.defaultTrackers]?.first as? ServerOptionsTextArea)
        #expect(area.accessibilityRole() == .group)
        #expect(area.accessibilityChildren()?.first as? NSTextView === area.textView)
        area.textView.string = "https://tracker.invalid/one\n\nudp://tracker.invalid:80/two"
        area.textDidChange(Notification(name: NSText.didChangeNotification, object: area.textView))
        #expect(c.form.session?.editor?.text(.defaultTrackers) == area.textView.string)
        #expect(c.form.session?.editor?.isDirty == true)
    }

    /// Replaces `enteringAdvancedDoesNotAutomaticallyFocusTrackers`: that test
    /// expected the next key view after the section picker to be the tracker
    /// editor, but the key loop reached a button first (it failed before this
    /// change). Default trackers now starts collapsed, so the premise changed.
    @Test func advancedTabStartsWithTrackersCollapsedAndFocusesNothing() async throws {
        let c = try await controller()
        let window = try #require(c.window)
        let area = try #require(c.form.controls[.defaultTrackers]?.first as? ServerOptionsTextArea)
        c.showWindow(nil)
        defer { window.orderOut(nil) }
        c.selectTab(.advanced)
        #expect(!(window.firstResponder is NSTextView))
        #expect(c.form.groupViews["Default trackers"]?.isExpanded == false)
        #expect(c.form.groupViews["Server scripts"]?.isExpanded == false)
        #expect(c.form.groupViews["Performance"]?.isExpanded == true)
        #expect(area.isHiddenOrHasHiddenAncestor)
        c.form.reveal(.defaultTrackers)
        #expect(!area.isHiddenOrHasHiddenAncestor)
        // Explicitly focusing the editor permits ordinary keyboard editing.
        #expect(window.makeFirstResponder(area.textView))
        c.selectTab(.transfers)
        c.selectTab(.advanced)
        #expect(window.firstResponder !== area.textView)
    }

    @Test func invalidTrackersExpandTheirGroupAndReceiveFocusWithoutWriting() async throws {
        let service = OptionsStub()
        let c = try await controller(service: service)
        let window = try #require(c.window)
        let area = try #require(c.form.controls[.defaultTrackers]?.first as? ServerOptionsTextArea)
        c.showWindow(nil)
        defer { window.orderOut(nil) }
        c.form.session?.set(.defaultTrackers, text: "not a tracker URL")
        c.applySettings(nil)
        try await waitUntil { window.firstResponder === area.textView }
        #expect(c.selectedTab == .advanced)
        #expect(c.form.groupViews["Default trackers"]?.isExpanded == true)
        #expect(c.form.session?.editor?.isDirty == true)
        #expect(await service.writes.isEmpty)
    }

    @Test func tabPickerPreservesDraftsAndTracksSelection() async throws {
        let service = OptionsStub()
        let c = try await controller(service: service)
        #expect(c.tabView.tabViewType == .noTabsNoBorder)
        #expect(c.tabPicker.segmentCount == 5)
        c.form.session?.set(.downloadDir, text: "/data/unsaved")
        c.tabPicker.selectedSegment = 4
        #expect(c.tabPicker.sendAction(c.tabPicker.action!, to: c.tabPicker.target))
        #expect(c.tabView.selectedTabViewItem?.label == "Advanced")
        #expect(c.window?.firstResponder !== c.tabPicker)
        c.selectTab(.network)
        #expect(c.tabPicker.selectedSegment == 3)
        #expect(c.form.session?.editor?.text(.downloadDir) == "/data/unsaved")
        #expect(await service.writes.isEmpty)
    }

    @Test func eachServerRemembersItsTab() async throws {
        let other = ServerConfig(name: "Other", host: "127.0.0.2", port: 1, useHTTPS: false, rpcPath: "/r")
        let c = try await controller(servers: [Self.server, other])
        c.selectTab(.network)
        c.route(to: .server(other.id), tab: .speed)
        #expect(c.selectedTab == .speed)
        #expect(!c.notActiveLabel.isHidden || c.activeServerID() == nil)
        c.route(to: .server(Self.server.id))
        #expect(c.selectedTab == .network)
        c.route(to: .general)
        #expect(c.window?.title == "Settings")
    }

    @Test func offlineServerBlocksServerTabsButKeepsPresetsEditable() async throws {
        let c = try await controller(failing: true)
        let id = Self.server.id
        #expect(c.remote[id]?.load == .failed("Connection refused."))
        c.selectTab(.speed)
        let blocker = try #require(c.form.paneViews[.speed].flatMap { find(SettingsBlockerView.self, in: $0) })
        #expect(!blocker.isHidden)
        #expect(blocker.message.stringValue.contains("Can’t reach Isolated test server"))
        #expect(!blocker.retryButton.isHidden)
        #expect(c.form.groupViews["Speed limits"]?.isHidden == true)
        #expect(c.form.groupViews["Menu presets"]?.isHidden == false)
        #expect(c.connectionPane.downPresetsField.isEnabled)

        // Retry with a working server unblocks the tab.
        let service = OptionsStub()
        c.serviceProvider = { _ in .init(service: service, endpoint: "http://127.0.0.1:19091") }
        blocker.retryButton.performClick(nil)
        try await waitUntil { c.remote[id]?.load == .loaded }
        #expect(blocker.isHidden)
        #expect(c.form.groupViews["Speed limits"]?.isHidden == false)
        #expect(c.stateLabel.stringValue.contains("Connected"))
    }

    @Test func unsavedNewServerAsksToApplyTheConnectionFirst() async throws {
        let c = try await controller()
        let index = c.editor.addServer()
        let id = c.editor.servers[index].id
        c.sidebar.reloadData()
        c.route(to: .server(id), tab: .transfers)
        let blocker = try #require(c.form.paneViews[.transfers].flatMap { find(SettingsBlockerView.self, in: $0) })
        #expect(!blocker.isHidden)
        #expect(blocker.message.stringValue.hasPrefix("Apply the connection first"))
        #expect(c.applyButton.isEnabled)   // a new server is itself an unsaved edit
        #expect(c.remote[id] == nil)       // nothing to connect to yet
    }

    @Test func speedLimitsChangedFromTheMenuFollowUneditedFields() async throws {
        let c = try await controller()
        let field = try #require(c.form.controls[.down]?.first as? NSTextField)
        c.sessionObserved(SessionInfo(version: "4", speedLimitDown: 4321), serverID: Self.server.id)
        #expect(field.stringValue == "4321")
        #expect(!c.isDirty(Self.server.id))
        type("5", into: try #require(c.form.controls[.up]?.first as? NSTextField), c)
        c.sessionObserved(SessionInfo(version: "4", speedLimitDown: 1, speedLimitUp: 9), serverID: Self.server.id)
        #expect(field.stringValue == "4321")
        #expect(c.statusLabel.stringValue.contains("changed on the server"))
    }

    @Test func clickingFormBackgroundEndsEditingWithoutSavingOrLosingDraft() async throws {
        let service = OptionsStub()
        let c = try await controller(service: service)
        let window = try #require(c.window)
        c.showWindow(nil)
        defer { window.orderOut(nil) }
        let field = try #require(c.form.controls[.downloadDir]?.first as? NSTextField)
        #expect(window.makeFirstResponder(field))
        let editor = try #require(field.currentEditor())
        editor.string = "/data/unsaved edit"
        c.form.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
        // A genuine mouse event over blank header space, not a direct focus call.
        let blank = c.serverView.convert(NSPoint(x: c.serverView.bounds.maxX - 3, y: c.serverView.bounds.maxY - 4), to: nil)
        let click = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: blank,
            modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
            eventNumber: 0, clickCount: 1, pressure: 1))
        window.sendEvent(click)
        #expect(window.firstResponder !== editor)
        #expect(field.stringValue == "/data/unsaved edit")
        #expect(c.form.session?.editor?.text(.downloadDir) == "/data/unsaved edit")
        #expect(await service.writes.isEmpty)
    }

    // xctest is a background-only tool and cannot become the key application.
    // Exercise real native key handling in the standalone AppKit test runner;
    // scripts/test-server-options.sh runs this same test with an active window.
    @Test(.enabled(if: ProcessInfo.processInfo.processName != "xctest",
                   "Requires a foreground AppKit host; run scripts/test-server-options.sh"))
    func keyboardSelectionKeepsNativeKeyboardFocus() async throws {
        let c = try await controller()
        let window = try #require(c.window)
        let policy = NSApp.activationPolicy()
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        c.showWindow(nil)
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil); NSApp.setActivationPolicy(policy) }
        for _ in 0..<50 where !NSApp.isActive { try await Task.sleep(for: .milliseconds(10)) }
        #expect(NSApp.isActive)
        #expect(window.isKeyWindow)
        c.selectTab(.advanced)
        #expect(window.makeFirstResponder(c.tabPicker))
        let left = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil,
            characters: "\u{f702}", charactersIgnoringModifiers: "\u{f702}", isARepeat: false, keyCode: 123))
        c.tabPicker.keyDown(with: left)
        // Native segmented controls move focus with arrows and activate with Space.
        let space = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil,
            characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49))
        c.tabPicker.keyDown(with: space)
        #expect(c.tabPicker.selectedSegment == 3)
        #expect(c.tabView.selectedTabViewItem?.label == "Network")
        #expect(window.firstResponder === c.tabPicker)
        #expect(!c.tabPicker.isKeyboardSelection)
    }

    private func find<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
        if let match = view as? T { return match }
        for sub in view.subviews { if let match = find(type, in: sub) { return match } }
        if let scroll = view as? NSScrollView, let doc = scroll.documentView { return find(type, in: doc) }
        return nil
    }
}
