import AppKit
import UniformTypeIdentifiers

@MainActor
struct ProfileTransferPanels {
    var open: (NSWindow) async -> URL?
    var save: (NSWindow) async -> URL?

    static var system: Self {
        Self(open: { parent in
            let panel = NSOpenPanel()
            panel.canChooseDirectories = false
            panel.allowsMultipleSelection = false
            panel.allowedContentTypes = [.json] + [UTType(filenameExtension: "ini")].compactMap { $0 }
            let response = await panel.beginSheetModal(for: parent)
            return response == .OK ? panel.url : nil
        }, save: { parent in
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.json]
            panel.nameFieldStringValue = String(localized: "Transmission Remote Profiles.json")
            panel.prompt = String(localized: "Export")
            let response = await panel.beginSheetModal(for: parent)
            return response == .OK ? panel.url : nil
        })
    }
}

/// The exact plan the user confirms, including skips and conflict renames.
@MainActor
final class ProfileTransferPreviewSheet: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    private let alert = NSAlert()
    private let rows: [ProfileTransfer.Row]

    init(preview: ProfileTransfer.Preview, legacy: Bool) {
        rows = preview.rows
        super.init()
        alert.messageText = String(localized: "Import Server Profiles")
        let detail = preview.additions.isEmpty ? String(localized: "No new server profiles to import.")
            : String(localized: "Enter any required credentials and sign in again if needed after importing.")
        alert.informativeText = legacy ? String(localized: "Transmission Remote GUI settings (.ini)\n\(detail)") : detail
        let confirm = alert.addButton(withTitle: String(localized: "Import"))
        confirm.setAccessibilityIdentifier("profile-import-confirm")
        confirm.isEnabled = !preview.additions.isEmpty
        let cancel = alert.addButton(withTitle: String(localized: "Cancel"))
        cancel.keyEquivalent = "\u{1b}"
        cancel.setAccessibilityIdentifier("profile-import-cancel")

        let table = NSTableView()
        for (id, title, width) in [
            ("Server", String(localized: "Server"), 145.0),
            ("Address", String(localized: "Address"), 175.0),
            ("Notes", String(localized: "Notes"), 287.0),
        ] {
            let column = NSTableColumn(identifier: .init(id))
            column.title = title
            column.width = width
            table.addTableColumn(column)
        }
        table.rowHeight = 22
        table.usesAlternatingRowBackgroundColors = true
        table.dataSource = self
        table.delegate = self
        table.setAccessibilityIdentifier("profile-import-table")
        table.setAccessibilityLabel(String(localized: "Server Profiles"))
        let height = CGFloat(max(3, min(rows.count, 8)) * 24 + 25)
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 626, height: height))
        scroll.borderType = .bezelBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = table
        alert.accessoryView = scroll
    }

    func present(on window: NSWindow) async -> Bool {
        await withCheckedContinuation { continuation in
            alert.beginSheetModal(for: window) { [self] response in
                continuation.resume(returning: response == .alertFirstButtonReturn && alert.buttons.first?.isEnabled == true)
            }
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard rows.indices.contains(row), let column = tableColumn?.identifier.rawValue else { return nil }
        let item = rows[row]
        let text: String
        switch column {
        case "Server": text = item.sourceName
        case "Address": text = item.address ?? "—"
        default:
            switch item.status {
            case .add: text = ""
            case .rename: text = String(localized: "Will import as “\(item.destinationName ?? item.sourceName)”")
            case .duplicate: text = String(localized: "Already saved. This profile will be skipped.")
            case .invalid: text = String(localized: "Couldn’t import this profile.")
            }
        }
        let cell = NSTextField(labelWithString: text)
        cell.lineBreakMode = .byTruncatingTail
        cell.toolTip = text.isEmpty ? nil : text
        return cell
    }
}
