import AppKit

/// Stages the local folder, server, and remote destination until Save.
@MainActor
final class WatchFolderSettingsSheet: NSObject, NSTextFieldDelegate {
    typealias FolderChooser = @MainActor (NSWindow, URL?, @escaping @MainActor (URL?) -> Void) -> Void

    private let alert = NSAlert()
    private let path = NSTextField(labelWithString: "")
    private let profiles = NSPopUpButton()
    private let destination = NSTextField()
    private let validation = NSTextField(labelWithString: "")
    private let saveButton: NSButton
    private let servers: [ServerConfig]
    private let choose: FolderChooser
    private let enabled: Bool
    private var localFolder: String

    init(settings: WatchFolderSettings, servers: [ServerConfig], choose: @escaping FolderChooser) {
        self.servers = servers
        self.choose = choose
        enabled = settings.enabled
        localFolder = settings.localFolder
        alert.messageText = String(localized: "Watch Folder")
        saveButton = alert.addButton(withTitle: String(localized: "Save"))
        super.init()

        saveButton.setAccessibilityIdentifier("watch-folder-save")
        let cancel = alert.addButton(withTitle: String(localized: "Cancel"))
        cancel.setAccessibilityIdentifier("watch-folder-cancel")
        cancel.keyEquivalent = "\u{1b}"

        let chooseButton = NSButton(title: String(localized: "Choose Folder…"), target: self, action: #selector(chooseLocalFolder))
        chooseButton.bezelStyle = .push
        chooseButton.setAccessibilityIdentifier("watch-folder-choose")
        path.lineBreakMode = .byTruncatingHead
        path.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        path.setAccessibilityIdentifier("watch-folder-local")
        let localRow = NSStackView(views: [path, chooseButton])
        localRow.alignment = .centerY
        localRow.spacing = 8
        let profilePrompt = String(localized: "Choose a server profile.")
        profiles.addItem(withTitle: profilePrompt)
        profiles.menu?.autoenablesItems = false
        profiles.item(at: 0)?.isEnabled = false
        // Add items individually so the profile index still corresponds to its UUID.
        for server in servers {
            profiles.menu?.addItem(NSMenuItem(title: server.name, action: nil, keyEquivalent: ""))
        }
        let selected = servers.firstIndex { $0.id == settings.serverID }
        profiles.selectItem(at: selected.map { $0 + 1 } ?? 0)
        profiles.target = self
        profiles.action = #selector(updateValidation)
        profiles.setAccessibilityIdentifier("watch-folder-server")

        destination.stringValue = settings.downloadDir
        destination.placeholderString = "/downloads"
        destination.cell?.usesSingleLineMode = true
        destination.delegate = self
        destination.setAccessibilityIdentifier("watch-folder-destination")
        validation.setAccessibilityIdentifier("watch-folder-validation")
        validation.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        validation.textColor = .secondaryLabelColor

        let help = NSTextField(wrappingLabelWithString: String(localized: "While Transmission Remote is running, fully copied .torrent files go to the server selected here when it’s reachable. The destination stays the same when you switch servers in the main window. Original files stay in the folder."))
        help.font = validation.font
        help.textColor = .secondaryLabelColor
        let localLabel = NSTextField(labelWithString: String(localized: "Folder on This Mac"))
        let profileLabel = NSTextField(labelWithString: String(localized: "Server Profile"))
        let destinationLabel = NSTextField(labelWithString: String(localized: "Download Folder on Server"))
        for (control, label) in [(path as NSControl, localLabel), (profiles as NSControl, profileLabel),
                                 (destination as NSControl, destinationLabel)] {
            control.setAccessibilityLabel(label.stringValue)
            control.setAccessibilityTitleUIElement(label)
        }
        let form = NSStackView(views: [help, localLabel, localRow, profileLabel, profiles,
                                       destinationLabel, destination, validation])
        form.orientation = .vertical
        form.alignment = .leading
        form.spacing = 5
        form.setCustomSpacing(10, after: help)
        let width: CGFloat = 360
        help.preferredMaxLayoutWidth = width
        for item in [help as NSView, localRow, profiles, destination, validation] {
            item.widthAnchor.constraint(equalToConstant: width).isActive = true
        }
        validation.heightAnchor.constraint(equalToConstant: 16).isActive = true
        updatePath()
        form.frame = NSRect(origin: .zero, size: NSSize(width: width, height: form.fittingSize.height))
        alert.accessoryView = form
        alert.window.initialFirstResponder = localFolder.isEmpty ? chooseButton : destination
    }

    private var selection: WatchFolderSettings {
        let selectedIndex = profiles.indexOfSelectedItem - 1
        let id = servers.indices.contains(selectedIndex) ? servers[selectedIndex].id : nil
        return WatchFolderSettings(enabled: enabled, localFolder: localFolder, serverID: id,
                                   downloadDir: destination.stringValue)
    }

    func present(on parent: NSWindow, save: @escaping (WatchFolderSettings) -> Void) {
        alert.beginSheetModal(for: parent) { [self] response in
            guard response == .alertFirstButtonReturn else { return }
            destination.validateEditing()
            let value = selection
            if value.hasValidPaths, value.serverID != nil { save(value) }
        }
    }

    @objc private func chooseLocalFolder() {
        let window = alert.window
        guard window.attachedSheet == nil else { return }
        let initial = localFolder.isEmpty ? nil : URL(fileURLWithPath: localFolder, isDirectory: true)
        choose(window, initial) { [weak self] url in
            guard let self, let url, url.isFileURL else { return }
            localFolder = url.path
            updatePath()
        }
    }

    private func updatePath() {
        path.stringValue = localFolder.isEmpty ? "—" : localFolder
        path.toolTip = localFolder.isEmpty ? nil : localFolder
        path.setAccessibilityValue(path.stringValue)
        updateValidation()
    }

    @objc private func updateValidation() {
        let value = selection
        let problem: String
        if !localFolder.hasPrefix("/") {
            problem = String(localized: "Choose a folder on this Mac.")
        } else if value.serverID == nil {
            problem = String(localized: "Choose a server profile.")
        } else if !value.hasValidPaths {
            problem = String(localized: "Enter a download folder on the server.")
        } else {
            problem = ""
        }
        validation.stringValue = problem
        saveButton.isEnabled = problem.isEmpty
    }

    func controlTextDidChange(_ notification: Notification) { updateValidation() }

    static func chooseFolder(on parent: NSWindow, initial: URL?, completion: @escaping @MainActor (URL?) -> Void) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.prompt = String(localized: "Choose")
        panel.directoryURL = initial
        panel.beginSheetModal(for: parent) { response in
            completion(response == .OK ? panel.url : nil)
        }
    }
}
