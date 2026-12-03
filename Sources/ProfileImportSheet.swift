import AppKit

/// What an import is about to do, listed in full before anything is saved:
/// every profile's address, user name and path mappings, since those decide
/// where the app connects and what it opens.
@MainActor
final class ProfileImportSheet: NSWindowController {
    private let rows: [ProfileTransfer.Row]

    init(rows: [ProfileTransfer.Row]) {
        self.rows = rows
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 360),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: true)
        window.contentMinSize = NSSize(width: 420, height: 260)
        super.init(window: window)
        build(in: window)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Show the sheet; `confirmed` runs only if the user chooses Import.
    func begin(on parent: NSWindow, confirmed: @escaping () -> Void) {
        guard let window else { return }
        // The closure keeps this controller alive while the sheet is up.
        parent.beginSheet(window) { response in
            withExtendedLifetime(self) {
                if response == .OK { confirmed() }
            }
        }
    }

    static func summary(of rows: [ProfileTransfer.Row]) -> String {
        rows.map { row in
            switch row.outcome {
            case .invalid:
                return "\(row.name)\n    " + String(localized: "Can’t be imported")
            case .duplicate:
                return "\(row.name)\n    " + String(localized: "Already saved, will be skipped")
            case .add(let server):
                var lines = [server.name == row.name ? String(localized: "Will be added")
                    : String(localized: "Will be added as “\(server.name)”")]
                // The endpoints the app will actually connect to.
                lines += server.connectionCandidates.map { String(localized: "Address: \($0.connectionKey)") }
                if let username = server.username { lines.append(String(localized: "User name: \(username)")) }
                lines += server.pathMappings.map { String(localized: "Path mapping: \($0.remote) → \($0.local)") }
                return ([row.name] + lines.map { "    " + $0 }).joined(separator: "\n")
            }
        }.joined(separator: "\n\n")
    }

    private func build(in window: NSWindow) {
        let canImport = rows.contains { $0.addition != nil }

        let title = NSTextField(labelWithString: String(localized: "Import Server Profiles"))
        title.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        let detail = NSTextField(wrappingLabelWithString: canImport
            ? String(localized: "Passwords and proxy headers aren’t included. Enter them in Settings after importing.")
            : String(localized: "No new server profiles to import."))

        let scroll = NSTextView.scrollableTextView()
        scroll.borderType = .bezelBorder
        if let text = scroll.documentView as? NSTextView {
            text.string = Self.summary(of: rows)
            text.isEditable = false
            text.font = .systemFont(ofSize: NSFont.systemFontSize)
            text.textColor = .labelColor
            text.textContainerInset = NSSize(width: 4, height: 6)
            text.setAccessibilityLabel(String(localized: "Import Server Profiles"))
        }
        scroll.setContentHuggingPriority(.defaultLow, for: .vertical)

        let confirm = NSButton(title: String(localized: "Import"), target: self, action: #selector(confirm(_:)))
        confirm.keyEquivalent = "\r"
        confirm.isEnabled = canImport
        let cancel = NSButton(title: String(localized: "Cancel"), target: self, action: #selector(cancel(_:)))
        cancel.keyEquivalent = "\u{1b}"
        let buttons = NSStackView()
        buttons.setViews([cancel, confirm], in: .trailing)

        let stack = NSStackView(views: [title, detail, scroll, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(stack)
        window.contentView = content
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            detail.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40),
            scroll.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40),
            buttons.widthAnchor.constraint(equalTo: scroll.widthAnchor),
        ])
    }

    @objc private func confirm(_ sender: Any?) { end(.OK) }
    @objc private func cancel(_ sender: Any?) { end(.cancel) }

    private func end(_ response: NSApplication.ModalResponse) {
        guard let window else { return }
        window.sheetParent?.endSheet(window, returnCode: response)
    }
}
