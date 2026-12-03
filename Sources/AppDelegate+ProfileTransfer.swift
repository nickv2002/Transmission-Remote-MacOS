import AppKit
import UniformTypeIdentifiers

/// File ▸ Import / Export Server Profiles…
extension AppDelegate {
    /// Where the panels and sheets attach; nil while one is already showing.
    var profileTransferWindow: NSWindow? {
        guard let window = windowController?.window, window.attachedSheet == nil else { return nil }
        return window
    }

    @objc func importServerProfiles(_ sender: Any?) {
        guard let window = profileTransferWindow else { return }
        windowController?.bringToFront()
        let panel = NSOpenPanel()
        startBesideTestPreferences(panel)
        panel.allowedContentTypes = [.json] + [UTType(filenameExtension: "ini")].compactMap { $0 }
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            Task {
                do {
                    let entries = try await Task.detached { try ProfileTransfer.read(from: url) }.value
                    self?.confirmImport(entries, on: window)
                } catch {
                    self?.windowController?.showError(error, title: String(localized: "Couldn’t import server profiles"))
                }
            }
        }
    }

    /// Isolated test runs (`-PreferencesPath`) open the panels in that file's folder.
    private func startBesideTestPreferences(_ panel: NSSavePanel) {
        if let url = PreferencesStore.overrideStoreURL { panel.directoryURL = url.deletingLastPathComponent() }
    }

    private func confirmImport(_ entries: [ProfileTransfer.Entry], on window: NSWindow) {
        ProfileImportSheet(rows: planImport(entries)).begin(on: window) { [weak self] in
            guard let self else { return }
            // Planned again: the server list may have changed while the sheet was up.
            appendServers(planImport(entries).compactMap(\.addition))
        }
    }

    private func planImport(_ entries: [ProfileTransfer.Entry]) -> [ProfileTransfer.Row] {
        ProfileTransfer.plan(entries, existing: config.servers, reservedNames: reservedServerNames)
    }

    @objc func exportServerProfiles(_ sender: Any?) {
        guard let window = profileTransferWindow else { return }
        windowController?.bringToFront()
        let panel = NSSavePanel()
        startBesideTestPreferences(panel)
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "Transmission Remote Profiles.json"
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK, let url = panel.url else { return }
            // Replacing the preferences file would lose every server and password.
            let preferences = [PreferencesStore.storeURL, PreferencesStore.overrideStoreURL]
                .compactMap { $0?.resolvingSymlinksInPath().path.lowercased() }
            guard !preferences.contains(url.resolvingSymlinksInPath().path.lowercased()) else {
                // The panel's sheet must finish closing before another can attach.
                Task {
                    self.windowController?.showError(ProfileTransfer.Failure.preferencesFile,
                                                     title: String(localized: "Couldn’t export server profiles"))
                }
                return
            }
            let servers = config.servers
            Task {
                do {
                    try await Task.detached { try ProfileTransfer.export(servers).write(to: url, options: .atomic) }.value
                } catch {
                    windowController?.showError(error, title: String(localized: "Couldn’t export server profiles"))
                }
            }
        }
    }
}
