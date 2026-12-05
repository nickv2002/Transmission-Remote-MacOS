import AppKit

/// Server ▸ Statistics (⌘Y): the active daemon's transfer totals for this run
/// and all time, from `session-stats`. A read-only window that follows the
/// active server and refreshes at the app's refresh interval, fetching only
/// while it's actually on screen (not closed, minimized, hidden or covered).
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
    private var values: [(current: NSTextField, cumulative: NSTextField)] = []
    private var pollTask: Task<Void, Never>?
    /// What's on screen, so an unchanged tick doesn't relayout the window.
    private var shown: (statistics: ServerStatistics?, message: String)?

    init(refresh: RefreshController) {
        self.refresh = refresh
        let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable, .miniaturizable],
                              backing: .buffered, defer: true)
        window.title = String(localized: "Statistics")
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        window.contentView = makeContent()
        window.center()
        // Restores the last position; the size always comes from the content.
        window.setFrameAutosaveName("ServerStatistics")
        window.setContentSize(window.contentView?.fittingSize ?? .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        startPolling()
    }

    func windowWillClose(_ notification: Notification) { stopPolling() }

    /// Polls only while on screen: minimized, hidden or covered stops it, and
    /// coming back fetches at once rather than at the next tick.
    func windowDidChangeOcclusionState(_ notification: Notification) {
        if isOnScreen { startPolling() } else { stopPolling() }
    }

    private var isOnScreen: Bool { window?.occlusionState.contains(.visible) == true }

    private func startPolling() {
        guard pollTask == nil else { return }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let seconds = await self?.update() else { return }
                try? await Task.sleep(for: .seconds(seconds))
            }
        }
    }

    private func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
    }

    /// One tick; returns the delay before the next.
    private func update() async -> Double {
        let interval = refresh.refreshSeconds
        let server = refresh.activeServerConfig
        let title = String(localized: "Statistics — \(server.name)")
        if window?.title != title { window?.title = title }
        guard case .connected = refresh.state, let client = refresh.activeClient else {
            if case .failed(let message) = refresh.state {
                present(nil, message: Self.failure(message))
            } else {
                present(nil, message: String(localized: "Connect to the server to see its statistics."))
            }
            return interval
        }
        let result: Result<ServerStatistics, Error>
        do { result = .success(try await client.fetchServerStatistics()) } catch { result = .failure(error) }
        // A switch or failover replaces the client: drop the old one's reply.
        guard !Task.isCancelled, refresh.activeClient === client else { return 0 }
        switch result {
        case .success(let statistics):
            present(statistics, message: "")
        case .failure(let error):
            present(nil, message: Self.failure(ConnectionDiagnostics.message(for: error, server: server)))
        }
        return interval
    }

    private static func failure(_ detail: String) -> String {
        String(localized: "Couldn’t load statistics.\n\(detail)")
    }

    /// Fills the grid and the status line under it (hidden when empty; the
    /// window grows and shrinks with it).
    private func present(_ statistics: ServerStatistics?, message: String) {
        if let shown, shown.statistics == statistics, shown.message == message { return }
        shown = (statistics, message)
        for (metric, labels) in zip(Metric.allCases, values) {
            labels.current.stringValue = metric.display(statistics?.current)
            labels.cumulative.stringValue = metric.display(statistics?.cumulative)
        }
        status.stringValue = message
        status.isHidden = message.isEmpty
    }

    private func makeContent() -> NSView {
        let headings = [String(localized: "Current Session"), String(localized: "All Time")]
        var rows: [[NSView]] = [[NSGridCell.emptyContentView] + headings.map { title in
            let label = NSTextField(labelWithString: title)
            label.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
            return label
        }]
        let valueFont = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        for metric in Metric.allCases {
            let pair = headings.map { heading in
                let value = NSTextField(labelWithString: "—")
                value.font = valueFont
                value.isSelectable = true
                value.setAccessibilityLabel("\(metric.title), \(heading)")
                return value
            }
            values.append((pair[0], pair[1]))
            rows.append([NSTextField(labelWithString: metric.title)] + pair)
        }
        let grid = NSGridView(views: rows)
        grid.columnSpacing = 24
        grid.rowSpacing = 8
        grid.column(at: 0).xPlacement = .leading
        for index in 1...2 {
            grid.column(at: index).xPlacement = .trailing
            grid.column(at: index).width = 130
        }
        status.textColor = .secondaryLabelColor
        status.isHidden = true   // until the first tick

        let stack = NSStackView(views: [grid, status])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 16
        stack.detachesHiddenViews = true
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 24, bottom: 20, right: 24)
        stack.translatesAutoresizingMaskIntoConstraints = false
        status.widthAnchor.constraint(equalTo: grid.widthAnchor).isActive = true
        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
        ])
        return content
    }
}
