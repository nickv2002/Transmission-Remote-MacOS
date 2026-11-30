import AppKit
import Synchronization

/// Owns the `TransmissionClient` and polls `torrent-get` on an interval, publishing
/// results on the main actor. A hidden window suspends automatic list refreshes.
@MainActor
final class RefreshController {
    enum State: Equatable {
        case idle
        case connecting
        case connected(version: String)
        case failed(String)
    }

    /// Called on every successful refresh with the latest torrent list.
    var onTorrents: (([Torrent]) -> Void)?
    /// Called whenever the connection state changes (connecting/connected/failed).
    var onState: ((State) -> Void)?
    /// Called when a poll starts/finishes (true = a fetch is in flight). Fires only
    /// on transitions so rapid polls don't thrash the UI.
    var onFetchingChanged: ((Bool) -> Void)?
    /// Fired when free space is re-queried outside a poll (the target path changed).
    var onFreeSpaceChanged: (() -> Void)?
    /// Fired whenever the cached `session` changes (poll, limit edit, server switch).
    var onSessionChanged: (() -> Void)?
    /// Called when the active server starts or stops needing a Cloudflare Access
    /// sign-in (nil once it connects again).
    var onAccessSignInRequired: ((AccessSignInReason?) -> Void)?
    /// Names of torrents whose selected files just finished on the active server.
    var onDownloadCompleted: (([String]) -> Void)?

    /// Set when the active server couldn't be reached because Cloudflare Access
    /// wants a sign-in; cleared when it connects.
    private(set) var accessSignInRequired: AccessSignInReason? {
        didSet { if oldValue != accessSignInRequired { onAccessSignInRequired?(accessSignInRequired) } }
    }
    nonisolated(unsafe) private var accessObserver: NSObjectProtocol?

    /// Which optional field groups the regular poll requests. The UI sets this from
    /// what is on screen; `.all` until it does, so nothing goes missing at launch.
    var fieldGroups: Torrent.FieldGroups = .all

    private var config: AppConfig
    private var client: TransmissionClient?

    /// The active server's id, resolved from UserDefaults → config → first server.
    /// Ids (not names) so a rename keeps the selection.
    private var selectedServerID: UUID

    /// Drives the spinner while fetching the visible list. A cancelled loop can
    /// still unwind while a replacement starts.
    private var fetchSpanCount = 0 {
        didSet {
            let isFetching = fetchSpanCount > 0
            let wasFetching = oldValue > 0
            if wasFetching != isFetching { onFetchingChanged?(isFetching) }
        }
    }

    /// The live client, if connected — used by one-shot actions (start/stop/etc.).
    var activeClient: TransmissionClient? { client }

    /// The daemon's default download directory (from `session-get`), used to
    /// prefill the Add-torrent destination. Updated on each session handshake.
    private(set) var defaultDownloadDir: String?

    /// Latest `session-get` for the active server (speed limits, turtle mode).
    /// Refreshed on every poll and right after a limit change; nil until the first
    /// handshake and cleared on a server switch so old limits never show.
    private(set) var session: SessionInfo?

    /// Rolling whole-server rate samples for the status-bar sparkline.
    private(set) var rateHistory = RateHistory()

    /// Free space (bytes) for `freeSpaceDir`, refreshed on each poll.
    private(set) var freeSpace: Int64?

    /// Server path whose free space is shown (issue #20): the selected torrent's /
    /// sidebar folder, or nil for `defaultDownloadDir`. Changing it refreshes just
    /// the free-space figure straight away.
    var freeSpacePath: String? {
        didSet {
            guard freeSpacePath != oldValue else { return }
            freeSpace = nil
            refreshFreeSpace()
        }
    }

    /// The path `freeSpace` describes.
    var freeSpaceDir: String? { freeSpacePath ?? defaultDownloadDir }
    private var loopTask: Task<Void, Never>?
    private var pollDelay: Task<Void, Never>?
    private var fullRefreshRequest: UUID?
    private var paused = false
    private var downloadNotificationsAuthorized = false
    private var completionDetector = DownloadCompletionDetector()
    private var downloadNotificationsEnabled: Bool {
        config.notifyOnDownloadCompletion && downloadNotificationsAuthorized
    }

    /// Set once the first handshake succeeds. Until then, connection errors keep
    /// the state at `.connecting` (the loop retries) rather than `.failed`, so the
    /// first paint never shows an offline/error message.
    private var hasConnectedOnce = false
    private(set) var state: State = .idle {
        didSet { if oldValue != state { onState?(state) } }
    }

    init(config: AppConfig) {
        self.config = config
        self.selectedServerID = Self.resolveSelectedID(config: config)
        accessObserver = NotificationCenter.default.addObserver(
            forName: AccessSessions.changedNotification, object: nil, queue: .main) { [weak self] note in
            guard let id = note.userInfo?[AccessSessions.serverIDKey] as? UUID else { return }
            MainActor.assumeIsolated { self?.accessSessionChanged(for: id) }
        }
    }

    deinit {
        if let accessObserver { NotificationCenter.default.removeObserver(accessObserver) }
    }

    /// A sign-in (or sign-out) for the active server: reconnect so the new token
    /// is used right away. Ignored while the loop isn't running.
    private func accessSessionChanged(for id: UUID) {
        guard id == activeServer.id, activeServer.useCloudflareAccess, loopTask != nil else { return }
        restart()
    }

    /// Resolve which server to connect to: persisted UserDefaults selection (if it
    /// still exists) → `config.currentServer` → the first server.
    private static func resolveSelectedID(config: AppConfig) -> UUID {
        if !TestIsolation.isActive,
           let saved = SelectedServerStore.restore(in: config, defaults: .standard) {
            return saved
        }
        if let current = config.currentServer, let server = config.server(named: current) {
            return server.id
        }
        return config.servers.first?.id ?? ServerConfig.localhost.id
    }

    /// The active server, resolved from `selectedServerID` (falling back to the
    /// first server if the id somehow no longer matches).
    private var activeServer: ServerConfig {
        config.server(id: selectedServerID)
            ?? config.servers.first ?? .localhost
    }

    /// The active server's display name.
    var currentServerName: String { activeServer.name }

    /// The active server's full config — used by the torrent actions to map a
    /// remote download path to a local one (`pathMappings`).
    var activeServerConfig: ServerConfig { activeServer }

    /// All configured server names, for the Server menu.
    var availableServerNames: [String] { config.serverNames }

    /// Switch to a different server by name: persist the choice and restart.
    func selectServer(named name: String) {
        guard let target = config.server(named: name), target.id != selectedServerID else { return }
        selectedServerID = target.id
        if !TestIsolation.isActive {
            SelectedServerStore.save(target.id, defaults: .standard)
        }
        restart()
    }

    /// Swap in a new config (e.g. from Settings). Only restarts the connection
    /// (dropping the client, flashing "Connecting…") when the **active server's**
    /// connection details changed (`requiresReconnect`) — a General-only edit, a
    /// rename, or a preset/path-mapping edit just updates `config` in place. The
    /// connection itself is untouched; speed UI is refreshed so new presets show.
    /// If the previously selected server no longer exists, fall back to the resolved default.
    func updateConfig(_ config: AppConfig) {
        let previousActiveServer = activeServer
        let previouslyEnabled = downloadNotificationsEnabled
        self.config = config
        if config.server(id: selectedServerID) == nil {
            selectedServerID = Self.resolveSelectedID(config: config)
            if !TestIsolation.isActive { SelectedServerStore.save(selectedServerID, defaults: .standard) }
        }
        if activeServer.requiresReconnect(from: previousActiveServer) {
            restart()
        } else {
            notificationEligibilityChanged(previouslyEnabled: previouslyEnabled)
            if activeServer != previousActiveServer { onSessionChanged?() }
        }
    }

    func start() {
        restart()
    }

    func stop() {
        loopTask?.cancel()
        loopTask = nil
        pollDelay?.cancel()
        pollDelay = nil
        fullRefreshRequest = nil
        completionDetector = DownloadCompletionDetector()
    }

    /// Switch between visible and hidden polling without dropping the client.
    func setPaused(_ paused: Bool) {
        guard self.paused != paused else { return }
        self.paused = paused
        if loopTask != nil { startPollingLoop() }
    }

    func setDownloadNotificationsAuthorized(_ allowed: Bool) {
        let previouslyEnabled = downloadNotificationsEnabled
        downloadNotificationsAuthorized = allowed
        notificationEligibilityChanged(previouslyEnabled: previouslyEnabled)
    }

    private func notificationEligibilityChanged(previouslyEnabled: Bool) {
        guard previouslyEnabled != downloadNotificationsEnabled else { return }
        completionDetector = DownloadCompletionDetector()
        if loopTask != nil { startPollingLoop() }
    }

    /// Request one list refresh, including while the window is hidden.
    func refreshNow() {
        guard client != nil, loopTask != nil else { return }
        fullRefreshRequest = UUID()
        pollDelay?.cancel()
    }

    /// Runs a `session-set` through `action`, then refetches the session straight
    /// away so menus and the status bar don't lag a poll behind. Returns an error
    /// message on failure.
    func updateSession(_ action: @Sendable (TransmissionClient) async throws -> Void) async -> String? {
        guard let client else { return String(localized: "Not connected.") }
        do {
            try await action(client)
            if let fresh = try? await client.fetchSession(), self.client === client {
                session = fresh
                onSessionChanged?()
            }
            return nil
        } catch {
            return (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    /// The host candidate currently in use (after failover resolution), for status.
    private(set) var resolvedServer: ServerConfig?

    /// Per-candidate probe timeout. Short so a dead host (e.g. an off-LAN IP)
    /// fails over quickly; a reachable host answers in well under this.
    private let probeTimeout: TimeInterval = 5

    /// Head start given to the last-good host before the other candidates start
    /// probing, so it wins ties on a stable network without gating the race.
    private let nonPreferredDelay: TimeInterval = 0.15

    /// Timeout for the adopted operational client (polling + one-shot actions),
    /// as distinct from the short probe timeouts above. `timeoutIntervalForRequest`
    /// is an inactivity timeout, not a total deadline, but some RPCs (e.g.
    /// `torrent-remove` with delete-local-data on large torrents, or `torrent-verify`)
    /// can leave the daemon silent for a while doing synchronous disk I/O —
    /// especially on underpowered hardware — so this needs real headroom.
    private let operationalTimeout: TimeInterval = 30

    /// Set once the first torrent list has been fetched. The very first poll after
    /// a fresh connect requests a slim field set (`Torrent.firstFetchFields`) for a
    /// faster cold paint; subsequent polls request the full set.
    private var hasFetchedTorrentsOnce = false

    /// The reachable client + its session info from a successful probe. `Sendable`
    /// so the winning concurrent probe can hand the already-connected client back.
    private struct ResolvedConnection: Sendable {
        let client: TransmissionClient
        let server: ServerConfig
        let info: SessionInfo
    }

    private func restart() {
        stop()
        client = nil
        resolvedServer = nil
        hasFetchedTorrentsOnce = false
        session = nil
        rateHistory.removeAll()
        state = .connecting
        onSessionChanged?()
        startPollingLoop()
    }

    private func startPollingLoop() {
        loopTask?.cancel()
        pollDelay?.cancel()
        pollDelay = nil
        loopTask = Task { [weak self] in
            guard let self else { return }
            await self.runLoop()
        }
    }

    private func runLoop() async {
        while !Task.isCancelled {
            let background = paused && downloadNotificationsEnabled
            if !paused || fullRefreshRequest != nil {
                let request = fullRefreshRequest
                await withFetchingSpan { await poll(background: false) }
                // Keep newer requests and requests interrupted by a polling-mode change.
                if !Task.isCancelled, fullRefreshRequest == request { fullRefreshRequest = nil }
            } else if background {
                await poll(background: true)
            } else if client == nil {
                // Actions and profile switching still need a live connection.
                await withFetchingSpan { await resolveReachableClient() }
            }
            guard !Task.isCancelled else { return }
            if fullRefreshRequest != nil { continue }
            let normalInterval = config.refreshSeconds
            let seconds = background ? max(30, normalInterval * 2) : normalInterval
            let delay = Task<Void, Never> { _ = try? await Task.sleep(for: .seconds(seconds)) }
            pollDelay = delay
            await delay.value
            guard !Task.isCancelled else { return }
            pollDelay = nil
        }
    }

    /// Runs `body` with `isFetching` true for its duration — a single transition
    /// in, a single transition out, even if `body` performs multiple sequential
    /// network steps (e.g. resolve then poll).
    private func withFetchingSpan(_ body: () async -> Void) async {
        fetchSpanCount += 1
        await body()
        fetchSpanCount -= 1
    }

    /// Probe the active server's host candidates in order and adopt the first that
    /// answers a `session-get`. Sets `client`/`resolvedServer`/state on success.
    private func resolveReachableClient() async {
        let started = Date()
        let candidates = activeServer.connectionCandidates

        // The host that worked last time gets a head start over the others, so on a
        // stable network it wins ties — but it is raced, not probed alone first, so
        // a now-unreachable last-good host (e.g. the network changed while the app
        // was closed) costs nothing instead of a full timeout before the others start.
        // The last-good host is keyed by server id (see `LastGoodHostStore`).
        let accessFailures = AccessFailures()
        let lastGoodKey: String? = TestIsolation.isActive
            ? nil : LastGoodHostStore.read(for: activeServer, defaults: .standard)

        if Task.isCancelled { return }

        // Race every candidate concurrently; the fastest responder wins, so a
        // dead/hanging host never blocks a reachable one behind it.
        let raced = await ConnectionResolver.firstToRespond(
            candidates, preferred: lastGoodKey, headStart: nonPreferredDelay
        ) { [probeTimeout] candidate in
            await Self.probe(candidate, timeout: probeTimeout, accessFailures: accessFailures)
        }
        guard !Task.isCancelled else { return }
        if let raced {
            adopt(raced)
            perfLog("resolved in \(ms(since: started)) via \(endpoint(raced.server)) (raced \(candidates.count))")
            return
        }

        // Cloudflare Access turned a host away: say so now, even before the first
        // success, since retrying won't help until the user signs in.
        if let reason = accessFailures.first {
            accessSignInRequired = reason
            state = .failed(ConnectionDiagnostics.accessMessage(reason, server: activeServer))
            return
        }

        // No candidate responded. Before the first-ever success, stay `.connecting`
        // (the loop keeps retrying) so the first paint never flashes an error.
        let detail = String(localized: "Could not reach any configured host.")
        let message = candidates.count > 1
            ? String(localized: "Could not reach any of the \(candidates.count) configured hosts. \(detail)")
            : detail
        state = hasConnectedOnce ? .failed(message) : .connecting
    }

    /// Adopt a resolved connection as the live client and publish connected state.
    ///
    /// `resolved.client` was built with a short probe timeout purely for fast host
    /// failover — it must not become the client polling and one-shot actions run
    /// on for the rest of the connection's life, or a slow RPC (large delete,
    /// verify, a laggy poll on weak hardware) trips that short timeout and looks
    /// like a dropped connection even though the daemon is still working. Rebuild
    /// at the operational timeout instead; the one extra 409/session-id round trip
    /// this costs on the first request is a fine trade.
    private func adopt(_ resolved: ResolvedConnection) {
        client = (try? TransmissionClient(server: resolved.server, timeout: operationalTimeout)) ?? resolved.client
        resolvedServer = resolved.server
        defaultDownloadDir = resolved.info.downloadDir
        session = resolved.info
        onSessionChanged?()
        hasConnectedOnce = true
        accessSignInRequired = nil
        if !TestIsolation.isActive {
            LastGoodHostStore.write(resolved.server.connectionKey, for: resolved.server, defaults: .standard)
        }
        state = .connected(version: resolved.info.version)
    }

    /// Build a client for `candidate`, run `session-get`, and return the connected
    /// client on success or nil on any failure. `nonisolated static` so it is
    /// `Sendable`-safe to call from concurrent probe tasks.
    nonisolated private static func probe(_ candidate: ServerConfig, timeout: TimeInterval,
                                          accessFailures: AccessFailures? = nil) async -> ResolvedConnection? {
        do {
            let client = try TransmissionClient(server: candidate, timeout: timeout)
            let info = try await client.fetchSession()
            return ResolvedConnection(client: client, server: candidate, info: info)
        } catch {
            if let reason = error.accessSignInReason { accessFailures?.append(reason) }
            return nil
        }
    }

    private func ms(since start: Date) -> String {
        "\(Int(Date().timeIntervalSince(start) * 1000))ms"
    }

    private func endpoint(_ s: ServerConfig) -> String {
        "\(s.useHTTPS ? "https" : "http")://\(s.host):\(s.port)"
    }

    /// Re-query only the free-space figure (path changed between polls).
    private func refreshFreeSpace() {
        guard let client, let dir = freeSpaceDir else { return }
        Task { [weak self] in
            let free = try? await client.freeSpace(path: dir)
            guard let self, self.freeSpaceDir == dir else { return }
            self.freeSpace = free
            self.onFreeSpaceChanged?()
        }
    }

    private func poll(background: Bool) async {
        if client == nil { await resolveReachableClient() }
        guard !Task.isCancelled, let client else { return }
        let profileID = activeServer.id

        do {
            if background {
                let samples = try await client.fetchTorrentCompletionSamples()
                if isCurrentPoll(client: client, profileID: profileID) {
                    observeDownloadCompletion(samples, profileID: profileID)
                }
            } else {
                try await pollVisibleTorrents(client: client, profileID: profileID)
            }
        } catch {
            guard isCurrentPoll(client: client, profileID: profileID) else { return }
            completionDetector = DownloadCompletionDetector()
            // Resolve a reachable host at the next poll after a connection loss.
            self.client = nil
            state = hasConnectedOnce
                ? .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
                : .connecting
        }
    }

    private func isCurrentPoll(client: TransmissionClient, profileID: UUID) -> Bool {
        !Task.isCancelled && self.client === client && activeServer.id == profileID
    }

    private func observeDownloadCompletion(_ samples: [TorrentCompletionSample], profileID: UUID) {
        guard downloadNotificationsEnabled else { return }
        let completed = completionDetector.observe(samples, profileID: profileID)
        if !completed.isEmpty { onDownloadCompleted?(completed) }
    }

    private func pollVisibleTorrents(client: TransmissionClient, profileID: UUID) async throws {
        // The first poll after a fresh connect uses a slim field set for a faster
        // cold paint; later polls request the base fields plus the groups whose
        // columns or tab are on screen.
        let firstFetch = !hasFetchedTorrentsOnce
        let checkCompletion = downloadNotificationsEnabled
        let groups = session?.supportsLabels == true ? fieldGroups : fieldGroups.subtracting(.labels)
        let baseFields = Torrent.fields(for: groups, firstFetch: firstFetch)
        let fields = checkCompletion
            ? baseFields + TorrentCompletionSample.fields.filter { !baseFields.contains($0) }
            : baseFields
        let started = Date()

        // Fetch in parallel; the auxiliary requests are best-effort.
        let dir = freeSpaceDir
        async let torrentsTask = client.fetchTorrents(fields: fields)
        async let freeTask: Int64? = {
            guard let dir else { return nil }
            return try? await client.freeSpace(path: dir)
        }()
        async let sessionTask: SessionInfo? = try? await client.fetchSession()
        let (torrents, free, fresh) = try await (torrentsTask, freeTask, sessionTask)

        guard isCurrentPoll(client: client, profileID: profileID) else { return }
        if dir == freeSpaceDir { freeSpace = free }
        if let fresh {
            session = fresh
            onSessionChanged?()
        }
        guard isCurrentPoll(client: client, profileID: profileID) else { return }
        rateHistory.append(
            down: torrents.reduce(0) { $0 + $1.rateDownload },
            up: torrents.reduce(0) { $0 + $1.rateUpload })
        if firstFetch {
            perfLog("first list: \(torrents.count) torrents, fetch \(ms(since: started)) (slim)")
            hasFetchedTorrentsOnce = true
        }
        onTorrents?(torrents)
        if checkCompletion, isCurrentPoll(client: client, profileID: profileID) {
            observeDownloadCompletion(torrents.map(\.completionSample), profileID: profileID)
        }
    }
}

/// Access sign-in failures seen by concurrent host probes during one resolve.
final class AccessFailures: Sendable {
    private let reasons = Mutex<[AccessSignInReason]>([])
    func append(_ reason: AccessSignInReason) { reasons.withLock { $0.append(reason) } }
    /// The most actionable failure: Managed OAuth off, then an ended session,
    /// then a plain sign-in request.
    var first: AccessSignInReason? {
        reasons.withLock { all in
            [.managedOAuthOff, .expired, .signedOut].first { all.contains($0) }
        }
    }
}

