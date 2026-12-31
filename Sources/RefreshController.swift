import AppKit
import Synchronization

/// Owns the `TransmissionClient` and polls `torrent-get` on an interval, publishing
/// results to its delegate on the main actor. Pauses while the window is
/// minimized, except for a small check for finished downloads when download
/// notifications are on.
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
    /// The list saved from last time, at launch while the server hasn't answered yet.
    var onSavedTorrents: (([Torrent]) -> Void)?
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
    /// Torrents on the active server that just finished downloading, while
    /// `notifiesCompletions` is on.
    var onDownloadsCompleted: (([DownloadCompletionDetector.Completion], ServerConfig) -> Void)?

    /// Download notifications are on and allowed. Adds the `.completion` fields to
    /// the list poll and keeps a small poll going while the window is minimized.
    var notifiesCompletions = false {
        didSet {
            guard notifiesCompletions != oldValue else { return }
            completionDetector = DownloadCompletionDetector()
        }
    }
    private var completionDetector = DownloadCompletionDetector()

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
    private let sessionConfiguration: @Sendable () -> URLSessionConfiguration
    private let listCache: TorrentListCache?
    private var client: TransmissionClient?

    /// The active server's id, resolved from UserDefaults → config → first server.
    /// Ids (not names) so a rename keeps the selection.
    private var selectedServerID: UUID

    /// Count of fetch spans currently in flight (drives the bottom-left spinner).
    /// A count, not a Bool, because refreshNow() and the scheduled poll loop can
    /// overlap — the spinner must stay on until the *last* one finishes, not
    /// whichever finishes first.
    private var fetchSpanCount = 0 {
        didSet {
            let isFetching = fetchSpanCount > 0
            let wasFetching = oldValue > 0
            if wasFetching != isFetching { onFetchingChanged?(isFetching) }
        }
    }

    /// True while a poll (resolve+fetch) is in progress — guards refreshNow()
    /// from racing the scheduled poll loop's own poll(client:) call.
    private var isPolling = false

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
    /// When the minimized-window completion check may run next.
    private var nextCompletionCheck = Date.distantPast
    private var paused = false
    /// Set once the first handshake succeeds. Until then, connection errors keep
    /// the state at `.connecting` (the loop retries) rather than `.failed`, so the
    /// first paint never shows an offline/error message.
    private var hasConnectedOnce = false
    private(set) var state: State = .idle {
        didSet { if oldValue != state { onState?(state) } }
    }

    /// Tests route requests through a stub with `sessionConfiguration`.
    /// `listCache` keeps the last list for the next launch; without one nothing is saved.
    init(config: AppConfig, listCache: TorrentListCache? = nil,
         sessionConfiguration: @escaping @Sendable () -> URLSessionConfiguration = { .ephemeral }) {
        self.config = config
        self.listCache = listCache
        self.sessionConfiguration = sessionConfiguration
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
    var refreshSeconds: Double { config.refreshSeconds }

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
    /// Returns whether the active connection was torn down and restarted.
    @discardableResult
    func updateConfig(_ config: AppConfig) -> Bool {
        let previousActiveServer = activeServer
        if let listCache, Set(config.servers.map(\.id)) != Set(self.config.servers.map(\.id)) {
            let servers = config.servers
            Task.detached(priority: .utility) { listCache.prune(keeping: servers) }
        }
        self.config = config
        if config.server(id: selectedServerID) == nil {
            selectedServerID = Self.resolveSelectedID(config: config)
            if !TestIsolation.isActive { SelectedServerStore.save(selectedServerID, defaults: .standard) }
        }
        if activeServer.requiresReconnect(from: previousActiveServer) {
            restart()
            return true
        }
        if activeServer != previousActiveServer {
            onSessionChanged?()
        }
        return false
    }

    /// Starts the poll loop, once, taking over from `connectEarly` if it ran.
    func start() {
        guard loopTask == nil else { return }
        beginLoop()
        guard let saved = savedList else { return }
        Task {
            let torrents = await saved.value
            // On a LAN the live list is usually here already; don't draw twice.
            try? await Task.sleep(for: .milliseconds(20))
            // The server was faster, or it's another one by now.
            guard savedList == saved else { return }
            savedList = nil
            guard !torrents.isEmpty else { return }
            onSavedTorrents?(torrents)
            DispatchQueue.main.async { perfLog("saved list on screen") }
        }
    }

    /// Keep the current list for the next launch. Synchronous, for quitting.
    func saveList() {
        guard stage.isComplete else { return }
        listCache?.save(torrents, for: activeServer)
    }

    func stop() {
        loopTask?.cancel()
        loopTask = nil
        earlyAttempt?.cancel()
        earlyAttempt = nil
        firstList?.cancel()
        firstList = nil
        savedList = nil
    }

    /// Pause/resume polling without tearing down the connection — used when the
    /// window is hidden or minimized.
    func setPaused(_ paused: Bool) {
        guard self.paused != paused else { return }
        self.paused = paused
    }

    /// Force an immediate refresh (e.g. right after an action). If the poll fails,
    /// drop the client so the loop re-resolves a reachable host next tick.
    func refreshNow() {
        // Counted even when a poll is already running: its answer may predate the
        // action, so the next one has to ask for everything too.
        refreshRequests += 1
        guard let client, !isPolling else { return }
        Task {
            await self.withFetchingSpan {
                self.isPolling = true
                defer { self.isPolling = false }
                if !(await self.poll(client: client)) { self.client = nil }
            }
        }
    }

    /// Runs a `session-set` through `action`, then refetches the session straight
    /// away so menus and the status bar don't lag a poll behind. Returns an error
    /// message on failure.
    func updateSession(_ action: @Sendable (TransmissionClient) async throws -> Void) async -> String? {
        guard let client else { return String(localized: "Not connected.") }
        do {
            try await action(client)
            if let fresh = try? await client.fetchSession(), client === self.client {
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

    /// The list as last shown.
    private var torrents: [Torrent] = []

    /// How much of the list is in. It loads in three passes: what the default columns
    /// need (`Torrent.firstFetchFields`), then the other fields, then, at the first
    /// regular refresh, everything again to verify what the two put together. Later
    /// refreshes ask only for recently active torrents until the next full one.
    private enum ListStage {
        case none
        case critical(sessionID: String?)
        case unverified
        case full(FullPoll)

        var isEmpty: Bool { if case .none = self { true } else { false } }
        var isComplete: Bool {
            switch self {
            case .none, .critical: false
            case .unverified, .full: true
            }
        }
    }
    private var stage = ListStage.none

    private struct FullPoll {
        let at: ContinuousClock.Instant
        let fields: [String]
        let sessionID: String?
        /// `refreshRequests` when it was sent.
        let request: Int
        /// The last poll since, full or not.
        var lastPollAt: ContinuousClock.Instant
    }
    private var refreshRequests = 0
    private var savedThisConnection = false

    /// How long changes are merged before the whole list is fetched again, for
    /// what the daemon doesn't count as activity.
    private static let fullPollInterval: Duration = .seconds(60)
    /// "Recently active" covers a minute; with a longer gap between polls some
    /// changes would be missed.
    private static let longestGapForChanges: Duration = .seconds(30)

    /// The reachable client + its session info from a successful probe. `Sendable`
    /// so the winning concurrent probe can hand the already-connected client back.
    private struct ResolvedConnection: Sendable {
        let client: TransmissionClient
        let server: ServerConfig
        let info: SessionInfo
        /// The first list, already on its way.
        var list: Task<[Torrent], Error>?
    }

    /// One run of `connect`: the host that answered, or why Cloudflare Access turned
    /// one away.
    private enum ConnectionAttempt: Sendable {
        case connected(ResolvedConnection)
        case failed(AccessSignInReason?)
    }

    /// The attempt `connectEarly` started, until the poll loop takes it over.
    private var earlyAttempt: Task<ConnectionAttempt, Never>?

    /// The saved list, being read since `connectEarly`.
    private var savedList: Task<[Torrent], Never>?

    /// The adopted connection's first list, until the first poll takes it over.
    private var firstList: Task<[Torrent], Error>?

    /// Start connecting before there is any UI. The attempt runs off the main
    /// thread, so the handshake and the first list overlap with building the
    /// window instead of waiting for it. `start()` picks up the result.
    func connectEarly() {
        guard loopTask == nil, earlyAttempt == nil else { return }
        earlyAttempt = connect(early: true)
        if let listCache {
            let server = activeServer
            savedList = Task.detached(priority: .userInitiated) { listCache.load(for: server) }
        }
    }

    private func restart() {
        stop()
        client = nil
        resolvedServer = nil
        torrents = []
        stage = .none
        savedThisConnection = false
        session = nil
        defaultDownloadDir = nil
        freeSpace = nil
        rateHistory.removeAll()
        completionDetector = DownloadCompletionDetector()
        beginLoop()
    }

    private func beginLoop() {
        onSessionChanged?()
        state = .connecting
        loopTask = Task { [weak self] in
            await self?.runLoop()
        }
    }

    private func runLoop() async {
        while !Task.isCancelled {
            // Coalesce resolve+poll into one `isFetching` span so a reconnect
            // (both steps run back-to-back) shows one continuous spinner instead
            // of flickering off between the two.
            // Minimized, only the small completion check runs, at most every 30 s.
            let hadList = !stage.isEmpty
            let checksCompletions = paused && notifiesCompletions && Date.now >= nextCompletionCheck
            if client == nil || !paused || checksCompletions {
                await withFetchingSpan {
                    if client == nil {
                        await resolveReachableClient()
                    }
                    if let client, !paused || checksCompletions, !isPolling {
                        isPolling = true
                        defer { isPolling = false }
                        let ok: Bool
                        if paused {
                            nextCompletionCheck = .now.addingTimeInterval(max(30, config.refreshSeconds * 2))
                            ok = await pollCompletions(client: client)
                        } else {
                            ok = await poll(client: client)
                        }
                        // Lost the connection — re-resolve (the network may
                        // have changed, e.g. left the tailnet) next iteration.
                        if !ok { self.client = nil }
                    }
                    // Not taken by a poll (minimized): it would be stale later.
                    firstList = nil
                }
            }
            // The first list is only the critical fields; get the others now.
            if !hadList, !stage.isEmpty { continue }
            let seconds = config.refreshSeconds
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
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

    /// Race the active server's host candidates off the main thread and, as soon
    /// as one answers a `session-get`, ask it for the first torrent list (once per
    /// `restart`). At launch (`early`), the host most likely to win is asked for the
    /// list without waiting for its handshake, which saves a round trip.
    private func connect(early: Bool = false) -> Task<ConnectionAttempt, Never> {
        let candidates = activeServer.connectionCandidates
        // The host that worked last time gets a head start over the others, so on a
        // stable network it wins ties — but it is raced, not probed alone first, so
        // a now-unreachable last-good host (e.g. the network changed while the app
        // was closed) costs nothing instead of a full timeout before the others start.
        // The last-good host is keyed by server id (see `LastGoodHostStore`).
        let lastGoodKey: String? = TestIsolation.isActive
            ? nil : LastGoodHostStore.read(for: activeServer, defaults: .standard)
        // Reconnecting after a failed poll goes straight to a full poll instead.
        let wantsFirstList = stage.isEmpty
        // Not through Cloudflare Access: two requests could both renew its token.
        let likelyWinner = early && !activeServer.useCloudflareAccess
            ? (candidates.count == 1 ? candidates[0].connectionKey : lastGoodKey) : nil
        perfLog("connecting")
        return Task.detached(priority: .userInitiated) { [nonPreferredDelay, probeTimeout, operationalTimeout, sessionConfiguration] in
            let accessFailures = AccessFailures()
            // Race every candidate concurrently; the fastest responder wins, so a
            // dead/hanging host never blocks a reachable one behind it.
            let raced = await ConnectionResolver.firstToRespond(
                candidates, preferred: lastGoodKey, headStart: nonPreferredDelay
            ) { candidate in
                await Self.probe(candidate, asksForList: candidate.connectionKey == likelyWinner,
                                 probeTimeout: probeTimeout, operationalTimeout: operationalTimeout,
                                 configuration: sessionConfiguration(), accessFailures: accessFailures)
            }
            guard var raced, !Task.isCancelled else {
                return .failed(accessFailures.first)
            }
            perfLog("resolved via \(Self.endpoint(raced.server)) (raced \(candidates.count))")
            guard wantsFirstList else { return .connected(raced) }
            // A slim field set, for a faster cold paint; later polls ask for the rest.
            raced.list = Task.detached(priority: .userInitiated) { [client = raced.client, early = raced.list] in
                if let list = try? await early?.value { return list }
                return try await client.fetchTorrents(fields: Torrent.firstFetchFields)
            }
            return .connected(raced)
        }
    }

    /// Adopt the first host candidate that answers (see `connect`). Sets
    /// `client`/`resolvedServer`/state on success.
    private func resolveReachableClient() async {
        if Task.isCancelled { return }
        let pending = earlyAttempt ?? connect()
        earlyAttempt = nil
        let attempt = await withTaskCancellationHandler { await pending.value } onCancel: { pending.cancel() }
        // A reconnect cancels this loop; its winner belongs to the old server.
        if Task.isCancelled {
            if case .connected(let connection) = attempt { connection.list?.cancel() }
            return
        }
        let accessFailure: AccessSignInReason?
        switch attempt {
        case .connected(let connection):
            adopt(connection)
            return
        case .failed(let reason):
            accessFailure = reason
        }

        // Cloudflare Access turned a host away: say so now, even before the first
        // success, since retrying won't help until the user signs in.
        if let reason = accessFailure {
            accessSignInRequired = reason
            state = .failed(ConnectionDiagnostics.accessMessage(reason, server: activeServer))
            return
        }

        // No candidate responded. Before the first-ever success, stay `.connecting`
        // (the loop keeps retrying) so the first paint never flashes an error.
        let detail = String(localized: "Could not reach any configured host.")
        let hostCount = activeServer.connectionCandidates.count
        let message = hostCount > 1
            ? String(localized: "Could not reach any of the \(hostCount) configured hosts. \(detail)")
            : detail
        state = hasConnectedOnce ? .failed(message) : .connecting
    }

    /// Adopt a resolved connection as the live client and publish connected state.
    ///
    /// Keep the winning endpoint's verified RPC mode and session ID. Only its
    /// probe used the shorter timeout.
    private func adopt(_ resolved: ResolvedConnection) {
        client = resolved.client
        firstList = resolved.list
        if stage.isComplete { stage = .unverified }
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
    nonisolated private static func probe(_ candidate: ServerConfig, asksForList: Bool, probeTimeout: TimeInterval, operationalTimeout: TimeInterval,
                                          configuration: URLSessionConfiguration, accessFailures: AccessFailures) async -> ResolvedConnection? {
        var list: Task<[Torrent], Error>?
        do {
            let client = try TransmissionClient(server: candidate, timeout: operationalTimeout, configuration: configuration)
            if asksForList {
                list = Task.detached(priority: .userInitiated) {
                    try await client.fetchTorrentsBeforeHandshake(fields: Torrent.firstFetchFields)
                }
            }
            let info: SessionInfo
            do {
                info = try await client.fetchSession(timeout: probeTimeout)
            } catch TransmissionError.connectionFailed(let detail) {
                guard await client.hasAnswered else { throw TransmissionError.connectionFailed(detail) }
                // Alive but slow: a weak daemon answers one request at a time, so a
                // large list can hold up the handshake for longer than a probe waits.
                info = try await client.fetchSession()
            }
            return ResolvedConnection(client: client, server: candidate, info: info, list: list)
        } catch {
            list?.cancel()
            if let reason = error.accessSignInReason { accessFailures.append(reason) }
            return nil
        }
    }

    nonisolated private static func endpoint(_ s: ServerConfig) -> String {
        "\(s.useHTTPS ? "https" : "http")://\(s.host):\(s.port)"
    }

    /// Re-query only the free-space figure (path changed between polls).
    private func refreshFreeSpace() {
        guard let client, let dir = freeSpaceDir else { return }
        Task { [weak self] in
            let free = try? await client.freeSpace(path: dir)
            guard let self, client === self.client, self.freeSpaceDir == dir else { return }
            self.freeSpace = free
            self.onFreeSpaceChanged?()
        }
    }

    /// Poll torrents (+ free space). Returns false if the request failed, so the
    /// caller can re-resolve a reachable host.
    @discardableResult
    private func poll(client: TransmissionClient) async -> Bool {
        // The base fields plus the groups whose columns or tab are on screen.
        // Labels are asked for only once the session says the daemon has them.
        let wanted = session?.supportsLabels == true ? fieldGroups : fieldGroups.subtracting(.labels)
        let fields = Torrent.fields(for: notifiesCompletions ? wanted.union(.completion) : wanted)
        return await reportingFailure(of: client) {
            switch stage {
            case .none: try await firstPoll(client: client)
            case .critical: try await secondPoll(client: client, fields: fields)
            case .unverified, .full: try await regularPoll(client: client, fields: fields)
            }
        }
    }

    /// Runs one poll; false, with the failure published, when it throws.
    private func reportingFailure(of client: TransmissionClient, _ poll: () async throws -> Void) async -> Bool {
        do {
            try await poll()
            return true
        } catch {
            pollFailed(client: client, error: error)
            return false
        }
    }

    // In each poll, a reply that outlived a reconnect belongs to the old server.

    private func regularPoll(client: TransmissionClient, fields: [String]) async throws {
        // Concurrent, so free space doesn't add a serial round-trip.
        let dir = freeSpaceDir
        async let torrentsTask = fetchList(client: client, fields: fields)
        async let freeTask: Int64? = {
            guard let dir else { return nil }
            return try? await client.freeSpace(path: dir)
        }()
        // Best-effort: a daemon that can't answer this must not fail the poll.
        async let sessionTask: SessionInfo? = try? await client.fetchSession()
        let torrents = try await torrentsTask
        let free = await freeTask
        let fresh = await sessionTask
        guard client === self.client else { return }
        freeSpace = free
        if let fresh {
            session = fresh
            onSessionChanged?()
        }
        show(torrents)
    }

    /// The first poll after a fresh connect only waits for the list, which `connect`
    /// already asked for. The loop follows it with the second pass straight away.
    private func firstPoll(client: TransmissionClient) async throws {
        let pending = firstList
        firstList = nil
        let torrents = if let pending {
            try await pending.value
        } else {
            try await client.fetchTorrents(fields: Torrent.firstFetchFields)
        }
        let sessionID = await client.currentSessionID
        guard client === self.client else { return }
        stage = .critical(sessionID: sessionID)
        savedList = nil
        perfLog("first list: \(torrents.count) torrents")
        show(torrents)
        DispatchQueue.main.async { perfLog("first list on screen") }
    }

    /// The second pass asks for nothing but the list, so it gets the connection the
    /// first one warmed up. The session is moments old; free space can follow.
    private func secondPoll(client: TransmissionClient, fields: [String]) async throws {
        let torrents = try await fetchList(client: client, fields: fields)
        guard client === self.client else { return }
        show(torrents)
        refreshFreeSpace()
    }

    /// The complete list, by the cheapest request that can bring it up to date.
    private func fetchList(client: TransmissionClient, fields: [String]) async throws -> [Torrent] {
        let now = ContinuousClock.now
        let request = refreshRequests
        switch stage {
        case .critical(let sessionID):
            // Whatever happens to this pass, the next poll asks for everything.
            stage = .unverified
            do {
                let list = try await client.fetchTorrents(completing: torrents, fields: fields)
                perfLog("second pass in")
                // Otherwise the daemon restarted, and the two passes may not name the same torrents.
                if await client.currentSessionID == sessionID { return list }
            } catch TransmissionError.decodingFailed {
                // A torrent was added in between: fetch everything now.
            }
        case .full(var full) where full.fields == fields && full.request == request
            && now - full.at < Self.fullPollInterval && now - full.lastPollAt < Self.longestGapForChanges:
            full.lastPollAt = now
            stage = .full(full)
            let known = torrents
            let changes = try await client.fetchRecentlyActive(fields: fields)
            if await client.currentSessionID == full.sessionID { return Self.merge(changes, into: known) }
        case .none, .unverified, .full:
            break
        }
        let list = try await client.fetchTorrents(fields: fields)
        let sessionID = await client.currentSessionID
        guard client === self.client else { return list }
        stage = .full(FullPoll(at: now, fields: fields, sessionID: sessionID, request: request, lastPollAt: now))
        perfLog("full list in")
        if !savedThisConnection, let listCache {
            savedThisConnection = true
            let server = activeServer
            Task.detached(priority: .utility) { listCache.save(list, for: server) }
        }
        return list
    }

    nonisolated static func merge(_ changes: TorrentListArguments, into known: [Torrent]) -> [Torrent] {
        let removed = Set(changes.removed ?? [])
        var changed = Dictionary(changes.torrents.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        var list = known.compactMap { removed.contains($0.id) ? nil : changed.removeValue(forKey: $0.id) ?? $0 }
        list += changes.torrents.filter { changed[$0.id] != nil && !removed.contains($0.id) }
        return list
    }

    private func show(_ torrents: [Torrent]) {
        self.torrents = torrents
        rateHistory.append(
            down: torrents.reduce(0) { $0 + $1.rateDownload },
            up: torrents.reduce(0) { $0 + $1.rateUpload })
        onTorrents?(torrents)
        if notifiesCompletions { observeCompletions(torrents.map(\.completionSample)) }
    }

    /// The minimized-window poll: only what `observeCompletions` needs.
    private func pollCompletions(client: TransmissionClient) async -> Bool {
        await reportingFailure(of: client) {
            let samples = try await client.fetchTorrentCompletionSamples()
            guard client === self.client else { return }
            observeCompletions(samples)
        }
    }

    private func observeCompletions(_ samples: [TorrentCompletionSample]) {
        guard notifiesCompletions else { return }
        let server = activeServer
        let completed = completionDetector.observe(samples, serverID: server.id)
        if !completed.isEmpty { onDownloadsCompleted?(completed, server) }
    }

    private func pollFailed(client: TransmissionClient, error: Error) {
        guard client === self.client else { return }
        state = hasConnectedOnce
            ? .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            : .connecting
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

