import AppKit
import Testing


@Suite("Torrent status icon", .serialized)
@MainActor
struct StatusIconTests {
    @Test func mapsEveryTorrentStateToExpectedIcon() {
        #expect(TorrentFactory.make(["status": TorrentStatus.downloading.rawValue]).statusIcon == .downloading)
        #expect(TorrentFactory.make(["status": TorrentStatus.downloadWait.rawValue]).statusIcon == .queued)
        #expect(TorrentFactory.make(["status": TorrentStatus.checking.rawValue]).statusIcon == .checking)
        #expect(TorrentFactory.make(["status": TorrentStatus.checkWait.rawValue]).statusIcon == .queued)
        #expect(TorrentFactory.make(["status": TorrentStatus.seeding.rawValue]).statusIcon == .seeding)
        #expect(TorrentFactory.make(["status": TorrentStatus.seedWait.rawValue]).statusIcon == .queued)
        #expect(TorrentFactory.make(["status": TorrentStatus.stopped.rawValue]).statusIcon == .stopped)
        #expect(TorrentFactory.make(["status": TorrentStatus.stopped.rawValue, "isFinished": true]).statusIcon == .finished)
        // Finished flag is ignored while running (matches statusDisplayName).
        #expect(TorrentFactory.make(["status": TorrentStatus.seeding.rawValue, "isFinished": true]).statusIcon == .seeding)
        // Errors take precedence over every raw status.
        #expect(TorrentFactory.make(["status": TorrentStatus.downloading.rawValue, "error": 2, "errorString": "Tracker timeout"]).statusIcon == .error)
        #expect(TorrentFactory.make(["status": TorrentStatus.stopped.rawValue, "isFinished": true, "error": 3, "errorString": "No space left"]).statusIcon == .error)
    }

    @Test func seedingAndFinishedUseDistinctColorsAndSymbols() {
        #expect(TorrentStatusIcon.seeding.symbolName != TorrentStatusIcon.finished.symbolName)
        #expect(TorrentStatusIcon.seeding.color == .systemGreen)
        #expect(TorrentStatusIcon.finished.color == .secondaryLabelColor)
    }

    @Test func everyStatusIconResolvesToASystemSymbol() {
        for icon in TorrentStatusIcon.allCases {
            #expect(NSImage(systemSymbolName: icon.symbolName, accessibilityDescription: nil) != nil,
                    "Missing SF Symbol \(icon.symbolName)")
        }
    }

    @Test func iconDescriptionUsesErrorDetailOrStatusName() {
        let errored = TorrentFactory.make(["status": TorrentStatus.downloading.rawValue, "error": 3, "errorString": "Disk full"])
        #expect(errored.statusIconDescription == "[3] Disk full")

        let finished = TorrentFactory.make(["status": TorrentStatus.stopped.rawValue, "isFinished": true])
        #expect(finished.statusIconDescription == finished.statusDisplayName)

        let queued = TorrentFactory.make(["status": TorrentStatus.downloadWait.rawValue])
        #expect(queued.statusIconDescription == queued.statusDisplayName)
    }

    @Test func nameCellAdaptsIconTintForEmphasizedSelection() {
        let cell = TorrentNameCellView()
        cell.configure(name: "Linux ISO", icon: .downloading, description: "Downloading")
        #expect(cell.imageView?.image != nil)
        #expect(cell.imageView?.toolTip == "Downloading")
        #expect(cell.iconTintColor == .controlAccentColor)

        cell.backgroundStyle = .emphasized
        #expect(cell.iconTintColor == .alternateSelectedControlTextColor)

        // Reconfiguring a selected cell keeps the emphasized selection tint.
        cell.configure(name: "Broken ISO", icon: .error, description: "[2] Tracker error")
        #expect(cell.iconTintColor == .alternateSelectedControlTextColor)
        #expect(cell.imageView?.toolTip == "[2] Tracker error")

        cell.backgroundStyle = .normal
        #expect(cell.iconTintColor == .systemRed)
    }

    @Test func nameColumnRendersStatusIconBeforeName() throws {
        let controller = MainWindowController(config: .default)
        defer { controller.window?.close() }
        controller.refresh.onTorrents?([
            TorrentFactory.make(["id": 1, "name": "Debian", "status": TorrentStatus.downloading.rawValue]),
            TorrentFactory.make(["id": 2, "name": "Mint", "status": TorrentStatus.stopped.rawValue, "isFinished": true]),
            TorrentFactory.make(["id": 3, "name": "Broken", "status": TorrentStatus.seeding.rawValue, "error": 2, "errorString": "Unregistered torrent"]),
        ])

        let nameColumn = try #require(controller.tableView.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier("name")))
        let downloadingCell = try #require(controller.tableView(controller.tableView, viewFor: nameColumn, row: 0) as? TorrentNameCellView)
        #expect(downloadingCell.textField?.stringValue == "Debian")
        #expect(downloadingCell.iconTintColor == .controlAccentColor)
        #expect(downloadingCell.imageView?.toolTip == TorrentStatus.downloading.displayName)

        let finishedCell = try #require(controller.tableView(controller.tableView, viewFor: nameColumn, row: 1) as? TorrentNameCellView)
        #expect(finishedCell.textField?.stringValue == "Mint")
        #expect(finishedCell.iconTintColor == .secondaryLabelColor)

        let erroredCell = try #require(controller.tableView(controller.tableView, viewFor: nameColumn, row: 2) as? TorrentNameCellView)
        #expect(erroredCell.textField?.stringValue == "Broken")
        #expect(erroredCell.iconTintColor == .systemRed)
        #expect(erroredCell.imageView?.toolTip == "[2] Unregistered torrent")
    }
}
