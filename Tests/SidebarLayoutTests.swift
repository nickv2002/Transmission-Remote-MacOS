import AppKit
import Foundation
import Testing


@Suite("Full-height sidebar and connection footer", .serialized)
@MainActor
struct SidebarLayoutTests {
    @Test func mainWindowUsesFullHeightSidebarSplitViewController() throws {
        let controller = MainWindowController(config: .default)
        let window = try #require(controller.window)
        defer { window.close() }

        #expect(window.styleMask.contains(.fullSizeContentView))
        #expect(window.contentViewController === controller.splitViewController)
        #expect(controller.splitViewController.splitView.autosaveName == "MainSplit")
        #expect(controller.splitViewController.splitViewItems.count == 2)

        let sidebarItem = controller.splitViewController.splitViewItems[0]
        #expect(sidebarItem.behavior == .sidebar)
        #expect(!sidebarItem.canCollapse)
        #expect(sidebarItem.allowsFullHeightLayout)

        let toolbar = try #require(window.toolbar)
        let defaultIDs = controller.toolbarDefaultItemIdentifiers(toolbar)
        #expect(defaultIDs.first == .sidebarTrackingSeparator)
        #expect(!defaultIDs.contains(.toggleSidebar))
    }

    @Test func sidebarCanBeResizedAndPreservesWidthAcrossWindowResize() throws {
        let controller = MainWindowController(config: .default)
        let window = try #require(controller.window)
        defer { window.close() }

        window.setContentSize(NSSize(width: 1000, height: 640))
        window.layoutIfNeeded()

        let splitView = controller.splitViewController.splitView
        splitView.setPosition(260, ofDividerAt: 0)
        window.layoutIfNeeded()
        #expect(abs(splitView.arrangedSubviews[0].frame.width - 260) < 1)

        // Widening the window keeps the sidebar at the user's chosen width.
        window.setContentSize(NSSize(width: 1200, height: 640))
        window.layoutIfNeeded()
        #expect(abs(splitView.arrangedSubviews[0].frame.width - 260) < 1)

        splitView.setPosition(180, ofDividerAt: 0)
        window.layoutIfNeeded()
        #expect(abs(splitView.arrangedSubviews[0].frame.width - 180) < 1)
    }

    @Test func sidebarFooterOwnsConnectionStateWhileStatusBarShowsTransferStats() {
        let controller = MainWindowController(config: .default)
        defer { controller.window?.close() }

        controller.refresh.onTorrents?([
            TorrentFactory.make(["id": 1, "name": "Debian", "status": TorrentStatus.downloading.rawValue]),
        ])

        controller.updateStatusBar(state: .connecting)
        #expect(controller.connectionLabel.stringValue == "Connecting…")

        controller.updateStatusBar(state: .connected(version: "4.1.3"))
        #expect(controller.connectionLabel.stringValue == "Transmission 4.1.3")
        #expect(controller.connectionLabel.toolTip == "Connected — Transmission 4.1.3")
        #expect(controller.statusLabel.stringValue.contains("1"))
        #expect(!controller.statusLabel.stringValue.contains("4.1.3"))

        controller.updateStatusBar(state: .failed("Connection timed out"))
        #expect(controller.connectionLabel.stringValue == "⚠︎ Connection timed out")
        #expect(controller.connectionLabel.toolTip == "Connection timed out")
    }

    @Test func toastAttachesInsideContentPaneWithoutAlteringSplitView() {
        let controller = MainWindowController(config: .default)
        defer { controller.window?.close() }

        let before = controller.splitViewController.splitView.arrangedSubviews.count
        controller.showToast("Copied: hash")
        #expect(controller.splitViewController.splitView.arrangedSubviews.count == before)
        #expect(controller.contentPane.subviews.contains { $0 is NSVisualEffectView })
    }

    @Test func toolbarMigrationFromGroupedPreservesStandaloneButtonsWhileClassicStillGroups() throws {
        let currentKey = "NSToolbar Configuration " + ToolbarGroups.autosaveIdentifier
        let standalone = ["add", "start", "stop", "forceStart", "search"]

        // Version 5 (already grouped once): intentional standalone buttons stay standalone.
        let v5Suite = "SidebarToolbarMigrationV5Tests." + UUID().uuidString
        let v5Defaults = try #require(UserDefaults(suiteName: v5Suite))
        defer { v5Defaults.removePersistentDomain(forName: v5Suite) }
        v5Defaults.set([
            "TB Item Identifiers": standalone,
            "TB Display Mode": 2,
        ], forKey: "NSToolbar Configuration MainToolbar5Grouped")

        ToolbarGroups.migrateConfiguration(defaults: v5Defaults)
        let migratedV5 = try #require(v5Defaults.dictionary(forKey: currentKey))
        #expect(migratedV5["TB Item Identifiers"] as? [String] == [
            NSToolbarItem.Identifier.sidebarTrackingSeparator.rawValue,
            "add", "start", "stop", "forceStart", "search",
        ])
        #expect(migratedV5["TB Display Mode"] as? Int == 2)

        // Version 4 (pre-grouping): the same adjacent standalone buttons fold into transferControls.
        let v4Suite = "SidebarToolbarMigrationV4Tests." + UUID().uuidString
        let v4Defaults = try #require(UserDefaults(suiteName: v4Suite))
        defer { v4Defaults.removePersistentDomain(forName: v4Suite) }
        v4Defaults.set([
            "TB Item Identifiers": standalone,
        ], forKey: "NSToolbar Configuration MainToolbar4")

        ToolbarGroups.migrateConfiguration(defaults: v4Defaults)
        let migratedV4 = try #require(v4Defaults.dictionary(forKey: currentKey))
        #expect(migratedV4["TB Item Identifiers"] as? [String] == [
            NSToolbarItem.Identifier.sidebarTrackingSeparator.rawValue,
            "add", "transferControls", "search",
        ])
    }
}
