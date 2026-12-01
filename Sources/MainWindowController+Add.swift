import AppKit
import UniformTypeIdentifiers

/// One pending add: `.torrent` files, or a magnet/URL link.
enum AddRequest: Equatable {
    case files([URL])
    case link(String)
    /// A link picked up from the clipboard. Always confirmed with the sheet,
    /// even with "Show options" off: a 40-hex string could just as well be a
    /// copied git SHA, and that shouldn't silently add a torrent.
    case clipboardLink(String)

    var link: String? {
        switch self {
        case .files: return nil
        case .link(let link), .clipboardLink(let link): return link
        }
    }

    var requiresConfirmation: Bool {
        if case .clipboardLink = self { return true }
        return false
    }
}

private struct AddOptions {
    enum DestinationOrigin { case fallback, rule, manual }

    var downloadDir: String
    let paused: Bool
    let removal: TorrentFileRemoval
    var destinationOrigin: DestinationOrigin = .fallback
    var link: String? = nil
    var fileSelection: (wanted: [Int], unwanted: [Int])? = nil
    var wasConfirmed = false
}

private enum AddDecision {
    case add(AddOptions)
    case chooseFiles(AddOptions)
    case cancel
}

private enum AddProgress {
    case added(String, AddOptions.DestinationOrigin)
    case next
    case stop
}

private enum AddFileError: LocalizedError {
    case unreadable(URL)
    case malformed(URL)
    case replaced(URL)

    var errorDescription: String? {
        switch self {
        case .unreadable(let url): return String(localized: "Couldn’t read “\(url.lastPathComponent)”.")
        case .malformed(let url): return String(localized: "“\(url.lastPathComponent)” contains invalid torrent data.")
        case .replaced(let url): return String(localized: "“\(url.lastPathComponent)” changed after it was opened.")
        }
    }
}

/// Adding torrents: via a `.torrent` file (open panel), via a magnet/URL paste
/// box, via drag-and-drop / Dock drop, via a clicked `magnet:` link or opened
/// `.torrent` (Launch Services), and via the clipboard. All routes converge on an
/// options sheet (destination + start) — or, with "Show options" off in Settings,
/// straight to `torrent-add` — and then `torrent-add`.
///
/// Everything except the explicit "Add Magnet or URL…" box goes through a FIFO
/// (`pendingAdds`) that waits out the initial connect: a magnet click that
/// launches the app arrives before the first handshake, when neither the client
/// nor the daemon's default download folder is known yet. The queue also shows
/// one sheet at a time, so several links clicked in a row are handled in turn.
extension MainWindowController {
    // MARK: - Entry points

    /// Toolbar/menu: pick one or more `.torrent` files.
    @objc func addFile(_ sender: Any?) {
        guard let window = windowForManualAdd() else { return }
        isPresentingQueuedAdd = true
        let target = refresh.activeServerConfig
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.prompt = String(localized: "Add")
        panel.message = String(localized: "Choose .torrent files to add.")
        if let type = UTType(filenameExtension: "torrent") {
            panel.allowedContentTypes = [type]
        }
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self else { return }
            isPresentingQueuedAdd = false
            if response == .OK, !panel.urls.isEmpty {
                enqueueAdd(.files(panel.urls), target: target)
            }
            drainPendingAdds()
        }
    }

    /// Toolbar/menu: paste a magnet link or the URL of a `.torrent`. Always shows
    /// the sheet (it's where the link gets typed), bypassing the queue.
    @objc func addLink(_ sender: Any?) {
        guard windowForManualAdd() != nil else { return }
        runAdd(.link(""), target: refresh.activeServerConfig, showOptions: true)
    }

    private func windowForManualAdd() -> NSWindow? {
        guard let window else { return nil }
        guard window.attachedSheet == nil, !isPresentingQueuedAdd else {
            showToast(String(localized: "Finish the current operation before adding another torrent."))
            return nil
        }
        return window
    }

    /// Drag-and-drop of `.torrent` files.
    func addFiles(_ urls: [URL]) {
        let torrents = urls.filter { $0.pathExtension.lowercased() == "torrent" }
        guard !torrents.isEmpty else { return }
        window?.makeKeyAndOrderFront(nil)
        enqueueAdd(.files(torrents))
    }

    /// Dropped text — a magnet link or a `.torrent` URL.
    func addDroppedText(_ text: String) {
        guard let link = TorrentLink.acceptable(text) else { return }
        window?.makeKeyAndOrderFront(nil)
        enqueueAdd(.link(link))
    }

    /// Launch Services hand-off: a clicked `magnet:` link (browser) or a
    /// double-clicked / Dock-dropped / "Open With" `.torrent` file.
    func handleOpened(_ urls: [URL]) {
        let files = urls.filter { $0.isFileURL && $0.pathExtension.lowercased() == "torrent" }
        let links = urls.filter { !$0.isFileURL }.compactMap { TorrentLink.acceptable($0.absoluteString) }
        guard !files.isEmpty || !links.isEmpty else { return }
        bringToFront()
        if !files.isEmpty { enqueueAdd(.files(files)) }
        for link in links { enqueueAdd(.link(link)) }
    }

    /// On activation: add a torrent link newly copied to the clipboard (Settings
    /// opt-in). Only reads the pasteboard when its change count moved, and never
    /// clears it (unlike the legacy app).
    func checkClipboardForLink() {
        let pasteboard = NSPasteboard.general
        guard addLinksFromClipboard, pasteboard.changeCount != lastPasteboardChangeCount else { return }
        lastPasteboardChangeCount = pasteboard.changeCount
        guard let text = pasteboard.string(forType: .string),
              let link = TorrentLink.normalize(text) else { return }
        enqueueAdd(.clipboardLink(link))
    }

    private func bringToFront() {
        NSApp.activate(ignoringOtherApps: true)
        if window?.isMiniaturized == true { window?.deminiaturize(nil) }
        window?.makeKeyAndOrderFront(nil)
    }

    // MARK: - Queue

    /// Seconds within which the same link arriving again is treated as a repeat.
    private static let repeatLinkWindow: TimeInterval = 10

    /// Queue an add; it's shown/performed once connected and no queued sheet is up.
    private func enqueueAdd(_ request: AddRequest, target: ServerConfig? = nil) {
        let target = target ?? refresh.activeServerConfig
        guard isCurrentAddTarget(target) else { showChangedAddTarget(); return }
        if let link = request.link {
            // Keyed on the info-hash, so a copied and a clicked copy of the same
            // magnet match even if their `dn` percent-encoding differs.
            let key = TorrentLink.identity(of: link)
            let now = Date()
            recentAddLinks.removeAll { now.timeIntervalSince($0.at) > Self.repeatLinkWindow }
            guard !recentAddLinks.contains(where: { $0.serverID == target.id && $0.link == key }),
                  !pendingAdds.contains(where: {
                      $0.target.id == target.id && $0.request.link.map(TorrentLink.identity) == key
                  }) else { return }
            recentAddLinks.append((key, target.id, now))
        }
        pendingAdds.append((request, target))
        if !canDrainAdds {
            showToast(String(localized: "Will add once connected to \(refresh.currentServerName)…"))
        }
        drainPendingAdds()
    }

    /// Adds wait out the connect (so the client and default folder are known);
    /// once connected — or once the connection has definitively failed, so the
    /// user sees the failure rather than a silently stuck queue — they proceed.
    private var canDrainAdds: Bool {
        switch refresh.state {
        case .idle, .connecting: return false
        case .connected, .failed: return true
        }
    }

    /// Process queued adds in order, keeping one add flow active at a time.
    func drainPendingAdds() {
        guard !isPresentingQueuedAdd else { return }
        let pendingCount = pendingAdds.count
        pendingAdds.removeAll { !isCurrentAddTarget($0.target) }
        if pendingCount != pendingAdds.count { showChangedAddTarget() }
        guard canDrainAdds, !pendingAdds.isEmpty else { return }
        let (request, target) = pendingAdds.removeFirst()
        runAdd(request, target: target, showOptions: showAddOptions || request.requiresConfirmation)
    }

    private func runAdd(_ request: AddRequest, target: ServerConfig, showOptions: Bool) {
        isPresentingQueuedAdd = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                isPresentingQueuedAdd = false
                drainPendingAdds()
            }
            if showOptions {
                await addWithOptions(request, target: target)
            } else {
                await addWithoutOptions(request, target: target)
            }
        }
    }

    private func isCurrentAddTarget(_ target: ServerConfig) -> Bool {
        let active = refresh.activeServerConfig
        return active.id == target.id && !active.requiresReconnect(from: target)
    }

    private func showChangedAddTarget() {
        showToast(String(localized: "The selected server changed. Reopen Add Torrent to continue."))
    }

    private func addWithOptions(_ request: AddRequest, target: ServerConfig) async {
        switch request {
        case .files(let files):
            if files.count == 1, let url = files.first {
                await addWithFilePreview(url, target: target)
                return
            }
            switch await presentAddOptions(files: files, link: nil, target: target) {
            case .add(let options):
                await addFromFiles(files, options: options, target: target)
            case .chooseFiles(var defaults):
                for (index, url) in files.enumerated() {
                    guard isCurrentAddTarget(target) else { showChangedAddTarget(); break }
                    switch await addWithFilePreview(url, target: target, defaults: defaults,
                                                    progress: (index + 1, files.count)) {
                    case .added(let destination, let origin):
                        if origin != .rule { defaults.downloadDir = destination }
                    case .next:
                        continue
                    case .stop:
                        return
                    }
                }
            case .cancel:
                return
            }
        case .link(let link), .clipboardLink(let link):
            guard case .add(let options) = await presentAddOptions(files: [], link: link, target: target) else { return }
            await performAdd(options: options, target: target)
        }
    }

    @discardableResult
    private func addWithFilePreview(_ url: URL, target: ServerConfig, defaults: AddOptions? = nil,
                                    progress: (index: Int, count: Int)? = nil) async -> AddProgress {
        let data: Data
        let inspection: TorrentMetainfo.Inspection
        do {
            (data, inspection) = try await Task.detached {
                let data = try Self.readTorrentFile(url)
                do {
                    return (data, try TorrentMetainfo.inspect(data))
                } catch {
                    throw AddFileError.malformed(url)
                }
            }.value
        } catch {
            guard isCurrentAddTarget(target) else { showChangedAddTarget(); return .stop }
            await showAddMessage(String(localized: "Couldn’t Add Torrent"), detail: error.localizedDescription, style: .warning)
            return .next
        }
        let suggestion = DownloadFolderRule.firstMatch(in: target.downloadFolderRules,
                                                       filenames: inspection.payloadFilenames)?.folder
        let decision = await presentAddOptions(files: [url], link: nil, target: target,
                                               preview: inspection.preview, defaults: defaults,
                                               suggestedFolder: suggestion, progress: progress)
        guard case .add(let options) = decision else { return .stop }
        return await performAdd(data: data, sourceFileURL: url, options: options, target: target)
    }

    /// Without options, use each file's rule or the daemon's default folder.
    private func addWithoutOptions(_ request: AddRequest, target: ServerConfig) async {
        let dest = daemonAddDestination(for: target) ?? ""
        switch request {
        case .files(let urls):
            await addFromFiles(urls, options: AddOptions(downloadDir: dest, paused: false,
                               removal: removeTorrentFileMethod), target: target, useFolderRules: true)
        case .link(let link), .clipboardLink(let link):
            await performAdd(options: AddOptions(downloadDir: dest, paused: false, removal: .none, link: link),
                             target: target)
        }
    }

    private func daemonAddDestination(for target: ServerConfig) -> String? {
        guard refresh.resolvedServer?.id == target.id else { return nil }
        return refresh.defaultDownloadDir
    }

    // MARK: - Options sheet

    /// One sheet shared by both routes: editable link field (link route only), a
    /// destination prefilled from the last confirmed add or the daemon default, and a "Start when
    /// added" checkbox. `link == nil` means the file route.
    private func presentAddOptions(files: [URL], link: String?, target: ServerConfig,
                                   preview: TorrentMetainfo.Preview? = nil,
                                   defaults: AddOptions? = nil,
                                   suggestedFolder: String? = nil,
                                   progress: (index: Int, count: Int)? = nil) async -> AddDecision {
        guard isCurrentAddTarget(target) else { showChangedAddTarget(); return .cancel }

        let alert = NSAlert()
        if link != nil {
            alert.messageText = String(localized: "Add Torrent Link")
        } else if let progress {
            alert.messageText = String(localized: "Add Torrent (\(progress.index) of \(progress.count))")
        } else {
            alert.messageText = files.count == 1 ? String(localized: "Add Torrent") : String(localized: "Add \(files.count) Torrents")
        }

        // Accessory: vertical stack of labelled rows.
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false

        var linkField: NSTextField?
        if let link {
            stack.addArrangedSubview(makeLabel(String(localized: "Magnet link or URL of a .torrent file:")))
            let field = NSTextField(string: link)
            field.placeholderString = String(localized: "magnet:?xt=… or https://…/file.torrent")
            field.widthAnchor.constraint(equalToConstant: 460).isActive = true
            stack.addArrangedSubview(field)
            linkField = field
        } else {
            let names = files.map(\.lastPathComponent).joined(separator: "\n")
            let label = makeLabel(names)
            label.textColor = .secondaryLabelColor
            label.maximumNumberOfLines = 3
            label.widthAnchor.constraint(equalToConstant: 460).isActive = true
            stack.addArrangedSubview(label)
        }

        stack.addArrangedSubview(makeLabel(String(localized: "Destination folder on the server:")))
        // Same folder history the Move dialog reads/writes (`RecentFolders`),
        // plus every folder a current torrent already lives in — so the list is
        // useful the first time, not just after using Add once.
        let remembered = addDestinationPreferences.folder(for: target.id)
        let daemonDefault = daemonAddDestination(for: target)
        let usesManualDefault = defaults?.destinationOrigin == .manual
        let suggestion = usesManualDefault ? nil : suggestedFolder
        let serverDirs = activeTorrentListClient == nil ? [] : torrents.map(\.normalizedDownloadDir)
        let recent = RecentFolders.mostRecent(among: serverDirs + [daemonDefault].compactMap { $0 })
        let initialDestination = suggestion ?? defaults?.downloadDir ?? remembered ?? recent ?? daemonDefault ?? ""
        let candidates = RecentFolders.candidates(
            extra: serverDirs + [daemonDefault, remembered, suggestedFolder].compactMap { $0 }
        )
        let destField = NSComboBox()
        destField.stringValue = initialDestination
        destField.placeholderString = String(localized: "Server download directory")
        destField.setAccessibilityIdentifier("add-download-directory")
        destField.setAccessibilityLabel(String(localized: "Destination folder on the server"))
        destField.lineBreakMode = .byTruncatingHead
        destField.addItems(withObjectValues: candidates)
        destField.completes = true
        destField.numberOfVisibleItems = 10
        destField.widthAnchor.constraint(equalToConstant: 460).isActive = true
        stack.addArrangedSubview(destField)

        // Free space follows the typed destination (issue #20): it may be on a
        // different filesystem than the daemon's default dir.
        let freeLabel = makeLabel("")
        freeLabel.textColor = .secondaryLabelColor
        let defaultFreeText: String? = {
            guard let free = refresh.freeSpace, free >= 0, refresh.freeSpaceDir == destField.stringValue
            else { return nil }
            return String(localized: "Free space on server: \(Formatters.size(free))")
        }()
        freeLabel.stringValue = defaultFreeText ?? ""
        freeLabel.isHidden = defaultFreeText == nil
        stack.addArrangedSubview(freeLabel)
        let freeSpaceUpdater = FreeSpaceLabelUpdater(field: destField, label: freeLabel,
                                                     client: refresh.activeClient)
        freeSpaceUpdater.refresh()

        let startCheck = NSButton(checkboxWithTitle: String(localized: "Start when added"), target: nil, action: nil)
        startCheck.state = defaults?.paused == true ? .off : .on
        stack.addArrangedSubview(startCheck)

        // Per-add override of the Settings default — only meaningful on the file
        // route (there's no local file to remove for a magnet/URL). Seeded from
        // the current Settings default.
        var removeMethodPopup: NSPopUpButton?
        if link == nil {
            stack.addArrangedSubview(makeLabel(String(localized: "Torrent file after adding:")))
            let popup = NSPopUpButton()
            popup.configure(for: TorrentFileRemoval.self)
            popup.select(defaults?.removal ?? removeTorrentFileMethod)
            stack.addArrangedSubview(popup)
            removeMethodPopup = popup
        }

        var filePicker: AddTorrentFilesView?
        switch preview {
        case .available(let files):
            let view = AddTorrentFilesView(files: files)
            view.translatesAutoresizingMaskIntoConstraints = false
            view.widthAnchor.constraint(equalToConstant: 460).isActive = true
            stack.addArrangedSubview(view)
            filePicker = view
        case .unsupported:
            stack.addArrangedSubview(makeLabel(String(localized: "File preview is unavailable. You can still add this torrent.")))
        case nil:
            break
        }

        // Wrap in a sized container so the alert lays the accessory out correctly.
        let container = NSView()
        container.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            stack.topAnchor.constraint(equalTo: container.topAnchor),
            stack.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        container.translatesAutoresizingMaskIntoConstraints = false
        container.widthAnchor.constraint(equalToConstant: 460).isActive = true
        container.layoutSubtreeIfNeeded()
        container.frame = NSRect(x: 0, y: 0, width: 460, height: stack.fittingSize.height)
        alert.accessoryView = container

        let addButton = alert.addButton(withTitle: String(localized: "Add"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        if files.count > 1 { alert.addButton(withTitle: String(localized: "Choose Files One Torrent at a Time…")) }
        addButton.isEnabled = filePicker?.selectedIndices.isEmpty != true
        filePicker?.onSelectionChange = { [weak addButton] hasSelection in addButton?.isEnabled = hasSelection }
        alert.window.initialFirstResponder = linkField ?? destField

        let response = await respondToAddAlert(alert)
        withExtendedLifetime(freeSpaceUpdater) {}
        guard response == .alertFirstButtonReturn || response == .alertThirdButtonReturn else { return .cancel }
        guard isCurrentAddTarget(target) else { showChangedAddTarget(); return .cancel }
        guard filePicker?.selectedIndices.isEmpty != true else { return .cancel }

        destField.validateEditing()
        let typed = destField.stringValue
        let valueChanged = !typed.utf8.elementsEqual(initialDestination.utf8)
        let dest = valueChanged ? typed.trimmingCharacters(in: .whitespacesAndNewlines) : initialDestination
        var options = AddOptions(downloadDir: dest, paused: startCheck.state != .on,
                                 removal: removeMethodPopup?.selectedCase(default: TorrentFileRemoval.none) ?? .none)
        if valueChanged || freeSpaceUpdater.fieldWasEdited || usesManualDefault { options.destinationOrigin = .manual }
        else if suggestion != nil { options.destinationOrigin = .rule }
        if response == .alertThirdButtonReturn { return .chooseFiles(options) }
        if let linkField {
            let text = linkField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return .cancel }
            options.link = text
        }
        options.fileSelection = filePicker?.selectionForRPC
        options.wasConfirmed = true
        return .add(options)
    }

    private func makeLabel(_ text: String) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        label.isSelectable = false
        return label
    }

    // MARK: - Performing the add

    private nonisolated static func readTorrentFile(_ url: URL) throws -> Data {
        do { return try Data(contentsOf: url) }
        catch { throw AddFileError.unreadable(url) }
    }

    private func addFromFiles(_ files: [URL], options: AddOptions, target: ServerConfig,
                              useFolderRules: Bool = false) async {
        let rules = useFolderRules ? target.downloadFolderRules : []
        for url in files {
            guard isCurrentAddTarget(target) else { showChangedAddTarget(); return }
            do {
                let (data, suggestedFolder) = try await Task.detached {
                    let data = try Self.readTorrentFile(url)
                    let inspection = rules.isEmpty ? nil : try? TorrentMetainfo.inspect(data)
                    let folder = inspection.flatMap {
                        DownloadFolderRule.firstMatch(in: rules, filenames: $0.payloadFilenames)?.folder
                    }
                    return (data, folder)
                }.value
                var fileOptions = options
                if let suggestedFolder {
                    fileOptions.downloadDir = suggestedFolder
                    fileOptions.destinationOrigin = .rule
                }
                if case .stop = await performAdd(data: data, sourceFileURL: url, options: fileOptions,
                                                 target: target) { return }
            } catch {
                guard isCurrentAddTarget(target) else { showChangedAddTarget(); return }
                await showAddMessage(String(localized: "Couldn’t Add Torrent"), detail: error.localizedDescription, style: .warning)
            }
        }
    }

    @discardableResult
    private func performAdd(data: Data? = nil, sourceFileURL: URL? = nil, options: AddOptions,
                            target: ServerConfig) async -> AddProgress {
        let metainfo = await Task.detached { data?.base64EncodedString() }.value
        guard isCurrentAddTarget(target) else { showChangedAddTarget(); return .stop }
        guard case .connected = refresh.state, let client = refresh.activeClient, refresh.resolvedServer?.id == target.id else {
            await showAddMessage(String(localized: "Couldn’t Add Torrent"),
                                 detail: String(localized: "Not connected to \(refresh.currentServerName), so the torrent wasn't added."),
                                 style: .warning)
            return .stop
        }
        let destination = options.downloadDir.isEmpty ? daemonAddDestination(for: target) ?? "" : options.downloadDir
        do {
            let outcome = try await client.addTorrent(
                metainfoBase64: metainfo, filename: options.link,
                downloadDir: options.downloadDir, paused: options.paused,
                wantedFileIndices: options.fileSelection?.wanted,
                unwantedFileIndices: options.fileSelection?.unwanted)
            RecentFolders.record(options.downloadDir)
            if isCurrentAddTarget(target) { refresh.refreshNow() }
            if outcome.duplicate {
                await showAddMessage(String(localized: "Already Added"), detail: String(localized: "“\(outcome.name)” is already in Transmission."),
                                     style: .informational)
            } else if options.wasConfirmed {
                if options.destinationOrigin != .rule { addDestinationPreferences.record(destination, for: target.id) }
            } else {
                showToast(String(localized: "Added “\(outcome.name)”"))
            }
            // The daemon accepted the torrent. Check that the local path still
            // contains the file the user confirmed before applying removal.
            if options.removal != .none, let sourceFileURL, let data {
                let method = options.removal
                do {
                    _ = try await Task.detached {
                        guard try Self.readTorrentFile(sourceFileURL) == data else { throw AddFileError.replaced(sourceFileURL) }
                        return try removeTorrentFile(at: sourceFileURL, method: method)
                    }.value
                } catch {
                    await showAddMessage(String(localized: "Torrent added, but couldn't remove file"),
                                         detail: error.localizedDescription, style: .warning)
                }
            }
            return outcome.duplicate ? .next : .added(destination, options.destinationOrigin)
        } catch {
            await showAddMessage(String(localized: "Couldn’t Add Torrent"), detail: error.localizedDescription, style: .warning)
            return .next
        }
    }

    private func showAddMessage(_ title: String, detail: String, style: NSAlert.Style) async {
        let alert = NSAlert()
        alert.alertStyle = style
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: String(localized: "OK"))
        _ = await respondToAddAlert(alert)
    }

    private func respondToAddAlert(_ alert: NSAlert) async -> NSApplication.ModalResponse {
        guard let window else { return .cancel }
        return await withCheckedContinuation { continuation in
            alert.beginSheetModal(for: window) { continuation.resume(returning: $0) }
        }
    }
}

/// A top-level content view that accepts dropped `.torrent` files and magnet/URL
/// text and hands them to the window controller.
final class DropView: NSView {
    /// Called with dropped file URLs (`.torrent`).
    var onDropFiles: (([URL]) -> Void)?
    /// Called with dropped text (a magnet link or URL).
    var onDropText: ((String) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([.fileURL, .string])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func torrentURLs(in sender: NSDraggingInfo) -> [URL] {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [
            .urlReadingFileURLsOnly: true,
            .urlReadingContentsConformToTypes: [UTType(filenameExtension: "torrent")?.identifier ?? "org.bittorrent.torrent"],
        ]
        let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL] ?? []
        return urls
    }

    private func droppedText(in sender: NSDraggingInfo) -> String? {
        sender.draggingPasteboard.string(forType: .string).flatMap(TorrentLink.acceptable)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        (!torrentURLs(in: sender).isEmpty || droppedText(in: sender) != nil) ? .copy : []
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = torrentURLs(in: sender)
        if !urls.isEmpty {
            onDropFiles?(urls)
            return true
        }
        if let text = droppedText(in: sender) {
            onDropText?(text)
            return true
        }
        return false
    }
}

/// Keeps the Add sheet's "Free space" label in step with the destination combo
/// box: re-queries `free-space` (debounced) whenever the path is typed or picked.
@MainActor
private final class FreeSpaceLabelUpdater: NSObject {
    private let field: NSComboBox
    private let label: NSTextField
    private let client: TransmissionClient?
    private let initialPath: String
    private(set) var fieldWasEdited = false
    private var task: Task<Void, Never>?
    nonisolated(unsafe) private var observers: [NSObjectProtocol] = []

    init(field: NSComboBox, label: NSTextField, client: TransmissionClient?) {
        self.field = field
        self.label = label
        self.client = client
        initialPath = field.stringValue
        super.init()
        let center = NotificationCenter.default
        for name in [NSControl.textDidChangeNotification, NSComboBox.selectionDidChangeNotification] {
            observers.append(center.addObserver(forName: name, object: field, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.fieldWasEdited = true
                    self?.refresh()
                }
            })
        }
    }

    deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
        task?.cancel()
    }

    func refresh() {
        task?.cancel()
        guard let client else { return }
        // A picked combo item isn't in `stringValue` until the selection settles.
        let index = field.indexOfSelectedItem
        let typed = index >= 0 ? (field.itemObjectValue(at: index) as? String ?? field.stringValue) : field.stringValue
        let path = typed.utf8.elementsEqual(initialPath.utf8) ? initialPath : typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty else { label.isHidden = true; return }
        task = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled else { return }
            let free = try? await client.freeSpace(path: path)
            guard !Task.isCancelled, let self else { return }
            if let free, free >= 0 {
                self.label.stringValue = String(localized: "Free space on server: \(Formatters.size(free))")
                self.label.isHidden = false
            } else {
                self.label.isHidden = true
            }
        }
    }
}
