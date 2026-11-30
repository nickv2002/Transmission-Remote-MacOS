import AppKit
import Testing

@Suite("Torrent list error presentation")
@MainActor
struct TorrentErrorRowTests {
    @Test func statusAndNameMakeErroredAndStoppedRowsDistinct() throws {
        let controller = MainWindowController(config: .default)
        defer { controller.window?.close() }
        let table = controller.tableView
        table.autosaveTableColumns = false
        let status = try #require(table.tableColumn(withIdentifier: .init("status")))
        let name = try #require(table.tableColumn(withIdentifier: .init("name")))
        status.isHidden = false
        controller.refresh.onTorrents?([
            TorrentFactory.make(["id": 1, "name": "Broken", "status": 0, "errorString": "Disk unavailable"]),
            TorrentFactory.make(["id": 2, "name": "Ordinary", "status": 0]),
        ])
        let brokenRow = try #require((0..<table.numberOfRows).first { controller.torrentAt(row: $0)?.id == 1 })
        let stoppedRow = try #require((0..<table.numberOfRows).first { controller.torrentAt(row: $0)?.id == 2 })
        let errorStatus = controller.tableView(table, viewFor: status, row: brokenRow) as? NSTableCellView
        let stoppedStatus = controller.tableView(table, viewFor: status, row: stoppedRow) as? NSTableCellView
        #expect(errorStatus?.textField?.stringValue == String(localized: "Error"))
        #expect(stoppedStatus?.textField?.stringValue == String(localized: "Stopped"))
        let visible = controller.tableView(table, viewFor: name, row: brokenRow) as? NSTableCellView
        #expect(visible?.imageView?.isHidden == false)

        status.isHidden = true
        let hidden = controller.tableView(table, viewFor: name, row: brokenRow) as? NSTableCellView
        let error = String(localized: "Error")
        let broken = "Broken"
        #expect(hidden?.imageView?.isHidden == false)
        #expect(hidden?.textField?.accessibilityValue() as? String == String(localized: "\(error): \(broken)"))
    }

    @Test func reusedNameCellClearsWarningAndAccessibilityStatus() {
        let cell = TorrentNameCellView()
        cell.configure(name: "Broken", hasError: true, showErrorText: true)
        #expect(cell.imageView?.isHidden == false)
        cell.configure(name: "Ordinary", hasError: false, showErrorText: true)
        #expect(cell.imageView?.isHidden == true)
        #expect(cell.textField?.stringValue == "Ordinary")
        #expect(cell.textField?.accessibilityValue() as? String == "Ordinary")
    }

    @Test func sortingStatusKeepsErrorsTogether() {
        let controller = MainWindowController(config: .default)
        defer { controller.window?.close() }
        let table = controller.tableView
        table.autosaveTableColumns = false
        table.sortDescriptors = [NSSortDescriptor(key: "status", ascending: true)]
        controller.refresh.onTorrents?([
            TorrentFactory.make(["id": 1, "status": 0, "errorString": "Disk unavailable"]),
            TorrentFactory.make(["id": 2, "status": 4]),
            TorrentFactory.make(["id": 3, "status": 6, "errorString": "Tracker offline"]),
        ])
        #expect((0..<table.numberOfRows).compactMap { controller.torrentAt(row: $0)?.id } == [2, 1, 3])
    }
}
