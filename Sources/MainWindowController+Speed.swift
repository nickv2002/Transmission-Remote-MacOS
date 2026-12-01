import AppKit

/// Speed-limit control: the toolbar pull-down beside the server switcher and the
/// matching submenu in the Server menu. Both render `SpeedMenuModel`, so they
/// can't disagree. The limits live on the daemon (`session-set`); only the preset
/// lists are per-server client settings.
extension MainWindowController {
    /// Builds the menu for the active server's current session. Items are
    /// disabled until the first handshake provides a session.
    func makeSpeedLimitsMenu() -> NSMenu {
        let menu = NSMenu(title: String(localized: "Speed Limits"))
        menu.autoenablesItems = false
        let session = refresh.session

        if let session {
            for group in SpeedMenuModel.groups(session: session, server: refresh.activeServerConfig) {
                if group.inline {
                    for entry in group.entries { menu.addItem(speedItem(for: entry)) }
                    menu.addItem(.separator())
                    continue
                }
                let parent = NSMenuItem(title: group.title, action: nil, keyEquivalent: "")
                let sub = NSMenu(title: group.title)
                sub.autoenablesItems = false
                for entry in group.entries { sub.addItem(speedItem(for: entry)) }
                parent.submenu = sub
                menu.addItem(parent)
            }
            menu.addItem(.separator())
        } else {
            let waiting = menu.addItem(withTitle: String(localized: "Connecting…"), action: nil, keyEquivalent: "")
            waiting.isEnabled = false
            menu.addItem(.separator())
        }
        let edit = menu.addItem(withTitle: String(localized: "Edit Presets…"), action: #selector(editSpeedPresets(_:)), keyEquivalent: "")
        edit.target = self
        edit.isEnabled = true
        return menu
    }

    private func speedItem(for entry: SpeedMenuEntry) -> NSMenuItem {
        let item = NSMenuItem(title: entry.title, action: #selector(speedMenuItemChosen(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = entry.action
        item.state = entry.checked ? .on : .off
        item.isEnabled = true
        return item
    }

    @objc func speedMenuItemChosen(_ sender: NSMenuItem) {
        guard let action = sender.representedObject as? SpeedMenuAction else { return }
        if action == .editPresets { editSpeedPresets(sender); return }
        Task { @MainActor in
            let error = await refresh.updateSession { client in
                switch action {
                case .setLimit(let dir, let kbps): try await client.setSpeedLimit(dir, kbps: kbps)
                case .setTurtleLimit(let dir, let kbps): try await client.setAltSpeed(dir, kbps: kbps)
                case .setTurtleEnabled(let on): try await client.setAltSpeedEnabled(on)
                case .editPresets: break
                }
            }
            if let error { showToast(String(localized: "Speed limit change failed: \(error)")) }
        }
    }

    @objc func editSpeedPresets(_ sender: Any?) {
        onEditPresets?()
    }

    /// The standalone item and the grouped one can both be in a customized toolbar.
    func updateSpeedLimitsItem() {
        ToolbarGroups.menuItems(in: window?.toolbar?.items ?? [], identifier: ToolbarID.speedLimits)
            .forEach(configureSpeedLimitsItem)
        refreshNativeServerControls()
    }

    func configureSpeedLimitsItem(_ item: NSMenuToolbarItem) {
        item.menu = makeSpeedLimitsMenu()
        let session = refresh.session
        let symbol: String
        if session?.isTurtleOn == true {
            symbol = "tortoise"
        } else if let limits = session?.normalLimits, limits.down != nil || limits.up != nil {
            symbol = "gauge.with.needle"
        } else {
            symbol = "speedometer"
        }
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: String(localized: "Speed Limits"))
            ?? NSImage(systemSymbolName: "speedometer", accessibilityDescription: String(localized: "Speed Limits"))
        if toolbarLayout.showsToolTips {
            item.toolTip = speedSummary(session)
        } else {
            item.toolTip = nil
        }
    }

    /// "Speed limits — ↓ 500 KB/s  ↑ unlimited" (turtle noted when active).
    func speedSummary(_ session: SessionInfo?) -> String {
        guard let session else { return String(localized: "Speed Limits") }
        let l = session.effectiveLimits
        func text(_ v: Int?) -> String { v.map { SpeedPresets.label(kbps: $0) } ?? String(localized: "unlimited") }
        return session.isTurtleOn
            ? String(localized: "Turtle mode — ↓ \(text(l.down))  ↑ \(text(l.up))")
            : String(localized: "Speed limits — ↓ \(text(l.down))  ↑ \(text(l.up))")
    }
}
