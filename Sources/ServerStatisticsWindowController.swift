import AppKit

@MainActor
final class ServerStatisticsWindowController: NSWindowController, NSWindowDelegate {
    private enum Metric: CaseIterable {
        case downloaded, uploaded, filesAdded, activeTime

        var title: String {
            switch self {
            case .downloaded: String(localized: "Downloaded")
            case .uploaded: String(localized: "Uploaded")
            case .filesAdded: String(localized: "Files Added")
            case .activeTime: String(localized: "Active Time")
            }
        }

        func display(_ totals: ServerStatistics.Totals?) -> String {
            let value: String?
            switch self {
            case .downloaded: value = totals?.downloadedBytes.map(Formatters.size)
            case .uploaded: value = totals?.uploadedBytes.map(Formatters.size)
            case .filesAdded: value = totals?.filesAdded?.formatted()
            case .activeTime: value = totals?.secondsActive.map(Formatters.duration)
            }
            return value ?? "—"
        }
    }

    private let refresh: RefreshController
    private let status = NSTextField(wrappingLabelWithString: "")
    private static let verticalInset: CGFloat = 22
    private static let statusSpacing: CGFloat = 20
    private var gridHeight: CGFloat = 0
    private var values: [(current: NSTextField, cumulative: NSTextField)] = []
    private var profileID: UUID?
    private var client: TransmissionClient?
    private var pollTask: Task<Void, Never>?

    init(refresh: RefreshController) {
        self.refresh = refresh
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 508, height: 0),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = String(localized: "Statistics")
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        window.contentView = makeContent()
        displayStatus("")
        window.center()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func showWindow(_ sender: Any?) {
        if window?.isMiniaturized == true { window?.deminiaturize(sender) }
        super.showWindow(sender)
        synchronizeConnection()
    }

    func windowWillClose(_ notification: Notification) { stopPolling() }
    func windowWillMiniaturize(_ notification: Notification) { stopPolling() }
    func windowDidDeminiaturize(_ notification: Notification) { synchronizeConnection() }

    private var canPoll: Bool {
        window?.isVisible == true && window?.isMiniaturized == false && !NSApp.isHidden
    }

    private func client(for id: UUID) -> TransmissionClient? {
        guard case .connected = refresh.state, refresh.activeServerConfig.id == id,
              refresh.resolvedServer?.id == id else { return nil }
        return refresh.activeClient
    }

    /// Called as soon as the active connection changes, including when a
    /// profile switch clears the cached session before the new handshake.
    func synchronizeConnection() {
        guard canPoll else { stopPolling(); return }
        let profile = refresh.activeServerConfig
        let activeClient = client(for: profile.id)
        window?.title = profile.name.isEmpty ? String(localized: "Statistics") : String(localized: "Statistics — \(profile.name)")
        guard profileID != profile.id || client !== activeClient else {
            if activeClient == nil { renderDisconnectedStatus() }
            return
        }
        stopPolling()
        profileID = profile.id
        client = activeClient
        render(nil)
        guard let activeClient else {
            renderDisconnectedStatus()
            return
        }
        displayStatus(String(localized: "Loading statistics…"))
        let id = profile.id
        pollTask = Task { [weak self] in
            while await self?.poll(client: activeClient, profileID: id) == true {
                do {
                    try await Task.sleep(for: .seconds(4))
                } catch {
                    return
                }
            }
        }
    }

    private func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
        profileID = nil
        client = nil
    }

    private func renderDisconnectedStatus() {
        if case .failed(let message) = refresh.state {
            displayStatus(String(localized: "Couldn’t load statistics.\n\(message)"))
        } else {
            displayStatus(String(localized: "Connect to the server to see its statistics."))
        }
    }

    private func poll(client: TransmissionClient, profileID: UUID) async -> Bool {
        guard requestIsCurrent(client: client, profileID: profileID) else { return false }
        let result: Result<ServerStatistics, Error>
        do {
            result = .success(try await client.fetchServerStatistics())
        } catch {
            result = .failure(error)
        }
        guard requestIsCurrent(client: client, profileID: profileID) else { return false }
        switch result {
        case .success(let statistics):
            render(statistics)
            displayStatus("")
        case .failure(let error):
            render(nil)
            let detail: String
            switch error as? TransmissionError {
            case .rpcError: detail = String(localized: "The server returned an RPC error.")
            case .decodingFailed: detail = String(localized: "The server returned an unreadable response.")
            default: detail = error.localizedDescription
            }
            displayStatus(String(localized: "Couldn’t load statistics.\n\(detail)"))
        }
        return true
    }

    private func requestIsCurrent(client: TransmissionClient, profileID: UUID) -> Bool {
        guard !Task.isCancelled else { return false }
        guard canPoll, self.client(for: profileID) === client else {
            synchronizeConnection()
            return false
        }
        return true
    }

    private func render(_ statistics: ServerStatistics?) {
        for (metric, labels) in zip(Metric.allCases, values) {
            labels.current.stringValue = metric.display(statistics?.current)
            labels.cumulative.stringValue = metric.display(statistics?.cumulative)
        }
    }

    private func displayStatus(_ message: String) {
        status.stringValue = message
        status.isHidden = message.isEmpty

        guard let window else { return }
        let messageHeight = message.isEmpty ? 0 : Self.statusSpacing + status.intrinsicContentSize.height
        let contentHeight = ceil(gridHeight + 2 * Self.verticalInset + messageHeight)
        var frame = window.frame
        let height = window.frameRect(forContentRect: NSRect(x: 0, y: 0, width: frame.width, height: contentHeight)).height
        guard frame.height != height else { return }

        // Keep the title and statistics grid in place as the status appears or clears.
        frame.origin.y = frame.maxY - height
        frame.size.height = height
        if let visibleFrame = window.screen?.visibleFrame {
            frame.origin.y = min(max(frame.minY, visibleFrame.minY), visibleFrame.maxY - height)
        }
        window.setFrame(frame, display: true)
    }

    private func makeContent() -> NSView {
        let content = NSView()
        let currentHeading = String(localized: "Current Session")
        let cumulativeHeading = String(localized: "All Time")
        var rows: [[NSView]] = [[String(localized: "Statistic"), currentHeading, cumulativeHeading].map { title in
            let label = NSTextField(labelWithString: title)
            label.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
            return label
        }]
        for metric in Metric.allCases {
            let current = NSTextField(labelWithString: "—")
            let cumulative = NSTextField(labelWithString: "—")
            current.setAccessibilityLabel(String(localized: "\(currentHeading), \(metric.title)"))
            cumulative.setAccessibilityLabel(String(localized: "\(cumulativeHeading), \(metric.title)"))
            values.append((current, cumulative))
            rows.append([NSTextField(labelWithString: metric.title), current, cumulative])
        }
        let grid = NSGridView(views: rows)
        grid.columnSpacing = 16
        grid.rowSpacing = 10
        for index in 0..<3 {
            let column = grid.column(at: index)
            column.width = index == 0 ? 128 : 150
            column.xPlacement = index == 0 ? .leading : .trailing
        }
        let gridSize = grid.fittingSize
        gridHeight = gridSize.height
        grid.translatesAutoresizingMaskIntoConstraints = false
        status.translatesAutoresizingMaskIntoConstraints = false
        status.textColor = .secondaryLabelColor
        status.maximumNumberOfLines = 3
        status.preferredMaxLayoutWidth = gridSize.width
        content.addSubview(grid)
        content.addSubview(status)
        NSLayoutConstraint.activate([
            grid.topAnchor.constraint(equalTo: content.topAnchor, constant: Self.verticalInset),
            grid.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            status.topAnchor.constraint(equalTo: grid.bottomAnchor, constant: Self.statusSpacing),
            status.leadingAnchor.constraint(equalTo: grid.leadingAnchor),
            status.trailingAnchor.constraint(equalTo: grid.trailingAnchor)
        ])
        return content
    }
}
