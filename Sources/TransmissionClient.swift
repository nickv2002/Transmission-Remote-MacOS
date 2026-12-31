import Foundation

/// Lightweight verification logging, gated by the `TR_PERF_LOG=1` environment
/// variable (off by default). Used to capture cold-start resolve/paint timings
/// and first-fetch payload size for before/after comparison. Emitted via `NSLog`
/// so it shows in Console.app even when the app is launched via `open`.
let trPerfLogEnabled = ProcessInfo.processInfo.environment["TR_PERF_LOG"] == "1"
func perfLog(_ message: @autoclosure () -> String) {
    if trPerfLogEnabled { NSLog("[perf] +%.0fms %@", Date().timeIntervalSince(processStartTime) * 1000, message()) }
}

/// When the kernel started this process, so launch milestones include dyld.
private let processStartTime: Date = {
    var info = kinfo_proc()
    var size = MemoryLayout<kinfo_proc>.stride
    var mib = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
    guard sysctl(&mib, u_int(mib.count), &info, &size, nil, 0) == 0 else { return Date() }
    let start = info.kp_proc.p_starttime
    return Date(timeIntervalSince1970: Double(start.tv_sec) + Double(start.tv_usec) / 1_000_000)
}()

/// Errors surfaced by `TransmissionClient`.
enum TransmissionError: LocalizedError {
    case invalidURL
    case authenticationFailed
    case connectionFailed(String)
    case httpError(Int)
    case rpcError(String)
    case decodingFailed(String)
    /// The server answered an RPC request with a redirect (3xx), typically an
    /// access proxy sending an unauthenticated request to its sign-in page.
    case redirected(status: Int, location: URL?)
    /// Cloudflare Access needs the user to sign in again (see `AccessSignInReason`).
    case accessSignInRequired(AccessSignInReason)

    /// The host a redirect pointed to, when it named one.
    var redirectHost: String? {
        if case .redirected(_, let location) = self { return location?.host }
        return nil
    }

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return String(localized: "The server URL in the config is invalid.")
        case .authenticationFailed:
            return String(localized: "Authentication failed — check the username and password.")
        case .connectionFailed(let detail):
            return String(localized: "Connection failed — \(detail)")
        case .httpError(let code):
            return String(localized: "The server returned HTTP \(code).")
        case .rpcError(let message):
            return String(localized: "The server reported an error: \(message)")
        case .decodingFailed(let detail):
            return String(localized: "Could not read the server response: \(detail)")
        case .redirected(let status, let location):
            if let host = location?.host {
                return String(localized: "The server redirected the request to \(host) (HTTP \(status)) instead of answering it.")
            }
            return String(localized: "The server answered with a redirect (HTTP \(status)) instead of answering the request.")
        case .accessSignInRequired(.expired):
            return String(localized: "Your Cloudflare Access session has expired. Sign in again.")
        case .accessSignInRequired(.signedOut):
            return String(localized: "Cloudflare Access needs you to sign in.")
        case .accessSignInRequired(.managedOAuthOff):
            return String(localized: "This Cloudflare Access application doesn’t have Managed OAuth turned on, which signing in needs.")
        }
    }
}

/// Supplies extra HTTP headers for each RPC request. The configured custom
/// headers are one source; a source that obtains a value at runtime (a token
/// fetched and refreshed on demand, say) can be added without changing the
/// client. Asked once per request, before any 409 retries.
protocol RequestHeaderSource: Sendable {
    func headers() async throws -> [CustomHeader]
    /// The server refused this source's credential (an access proxy's Bearer
    /// challenge). Return true after renewing it, and the request is retried
    /// once with fresh headers.
    func requestRejected() async -> Bool
}

extension RequestHeaderSource {
    func requestRejected() async -> Bool { false }
}

/// A fixed list of headers, e.g. a server's configured custom headers.
struct StaticHeaderSource: RequestHeaderSource {
    let list: [CustomHeader]
    init(_ list: [CustomHeader]) { self.list = list }
    func headers() async throws -> [CustomHeader] { list }
}

/// Refuses every HTTP redirect on the task it is attached to, so the 3xx
/// response itself comes back. RPC is a POST to a fixed endpoint, and an access
/// proxy redirecting to a sign-in page would otherwise be followed silently and
/// fail later as an undecodable HTML response.
final class RedirectRefuser: NSObject, URLSessionTaskDelegate, Sendable {
    static let shared = RedirectRefuser()

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        nil
    }
}

/// Talks to a single Transmission daemon over JSON-RPC. Handles HTTP Basic auth
/// and the CSRF `X-Transmission-Session-Id` 409 dance (see `rpc.pas`).
actor TransmissionClient: ServerOptionsService, TorrentPropertiesService {
    private let endpoint: URL
    private let authHeader: String?
    private let session: URLSession
    private var sessionId: String?
    /// The daemon has replied at least once, if only with its session id.
    var hasAnswered: Bool { sessionId != nil }
    /// Changes when the daemon restarts, after which its torrent ids mean something else.
    var currentSessionID: String? { sessionId }
    private var nextRequestID = 0
    /// Set once, by the first successful probe (or up front by a test).
    private(set) var negotiatedDialect: TransmissionRPCWire.Dialect?
    private var pendingNegotiation: PendingNegotiation?
    /// Extra headers, applied in order (a later source wins on a repeated name).
    private let headerSources: [any RequestHeaderSource]

    private static let sessionIdHeader = "X-Transmission-Session-Id"

    private struct NegotiatedSession: Sendable {
        let dialect: TransmissionRPCWire.Dialect
        let info: SessionInfo
    }

    private struct PendingNegotiation {
        let id: UUID
        let task: Task<Void, Never>
        var waiters: [UUID: CheckedContinuation<NegotiatedSession, Error>]
    }

    /// `headerSources` are added after the server's configured custom headers and,
    /// for a server using Cloudflare Access, its app token from `accessSessions`.
    /// Transport fixtures can supply a dialect to inspect an isolated request.
    init(server: ServerConfig, timeout: TimeInterval = 15,
         configuration: URLSessionConfiguration = .ephemeral,
         headerSources: [any RequestHeaderSource] = [],
         accessSessions: AccessSessions = .shared,
         negotiatedDialect: TransmissionRPCWire.Dialect? = nil) throws {
        var components = URLComponents()
        components.scheme = server.useHTTPS ? "https" : "http"
        components.host = server.host
        components.port = server.port
        components.path = server.rpcPath
        guard let url = components.url else {
            throw TransmissionError.invalidURL
        }
        self.endpoint = url
        self.negotiatedDialect = negotiatedDialect

        if let user = server.username, !user.isEmpty {
            let raw = "\(user):\(server.password ?? "")"
            let encoded = Data(raw.utf8).base64EncodedString()
            self.authHeader = "Basic \(encoded)"
        } else {
            self.authHeader = nil
        }

        var sources: [any RequestHeaderSource] =
            server.sendsCustomHeaders ? [StaticHeaderSource(server.headers)] : []
        if let access = AccessTokenHeaderSource.source(for: server, sessions: accessSessions) { sources.append(access) }
        self.headerSources = sources + headerSources

        configuration.timeoutIntervalForRequest = timeout
        // Transmission doesn't use cookies, and an access proxy's own session
        // cookie (Cloudflare Access's CF_AppSession) would outlive its session
        // and get requests refused despite a valid token header.
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        self.session = URLSession(configuration: configuration)
    }

    // MARK: - Typed wrappers

    /// `timeout` overrides the client's for this call (host failover probes).
    func fetchSession(timeout: TimeInterval? = nil) async throws -> SessionInfo {
        guard negotiatedDialect != nil else { return try await negotiateSession(timeout: timeout).info }
        let response: RPCResponse<SessionInfo> = try await send(method: "session-get", arguments: [:], timeout: timeout)
        guard let info = response.arguments else {
            throw TransmissionError.decodingFailed(String(localized: "missing session arguments"))
        }
        return info
    }

    func fetchServerOptions() async throws -> ServerOptionsSnapshot {
        let response: RPCResponse<ServerOptionsSnapshot> = try await send(method: "session-get", arguments: [:])
        guard let options = response.arguments else {
            throw TransmissionError.decodingFailed(String(localized: "missing server options"))
        }
        return options
    }

    func setServerOptions(_ changes: [ServerOption: ServerOptionValue]) async throws {
        guard !changes.isEmpty else { return }
        let arguments = Dictionary(uniqueKeysWithValues: changes.map { ($0.key.rawValue, $0.value.jsonValue) })
        try await sendIgnoringResult(method: "session-set", arguments: arguments)
    }

    func updateBlocklist() async throws -> Int {
        struct Result: Decodable {
            let size: Int
            enum CodingKeys: String, CodingKey { case size = "blocklist-size" }
        }
        // The daemon answers only after downloading and parsing the whole list.
        let response: RPCResponse<Result> = try await send(method: "blocklist-update", arguments: [:], timeout: 180)
        guard let size = response.arguments?.size, size >= 0 else {
            throw TransmissionError.decodingFailed(String(localized: "missing or invalid blocklist size"))
        }
        return size
    }

    func testPeerPort() async throws -> Bool {
        try await testPeerPort(protocol: .automatic).isOpen
    }

    func testPeerPort(protocol choice: PeerPortProtocol) async throws -> PeerPortResult {
        let arguments: [String: Any] = choice == .automatic ? [:] : ["ip_protocol": choice.rawValue]
        let response: RPCResponse<PeerPortResult> = try await send(method: "port-test", arguments: arguments)
        guard let result = response.arguments else { throw TransmissionError.decodingFailed(String(localized: "missing port-test result")) }
        if choice != .automatic, let actual = result.ipProtocol, actual != choice.rawValue {
            throw TransmissionError.decodingFailed(String(localized: "the server tested a different IP protocol"))
        }
        return result
    }



    func fetchBandwidthGroups() async throws -> [BandwidthGroup] {
        struct Result: Decodable { let group: [BandwidthGroup] }
        let response: RPCResponse<Result> = try await send(method: "group-get", arguments: [:])
        guard let groups = response.arguments?.group else { throw TransmissionError.decodingFailed(String(localized: "missing bandwidth groups")) }
        return groups
    }

    func setBandwidthGroup(name: String, changes: [BandwidthGroup.Field: ServerOptionValue]) async throws {
        guard !changes.isEmpty else { return }
        var arguments = Dictionary(uniqueKeysWithValues: changes.map { ($0.key.rawValue, $0.value.jsonValue) })
        arguments["name"] = name
        try await sendIgnoringResult(method: "group-set", arguments: arguments)
    }

    struct TorrentGroup: Decodable, Sendable, Equatable {
        let hashString: String
        let group: String
    }

    func fetchTorrentGroups(hashes: [String]) async throws -> [TorrentGroup] {
        guard !hashes.isEmpty else { return [] }
        struct Result: Decodable { let torrents: [TorrentGroup] }
        let response: RPCResponse<Result> = try await send(method: "torrent-get", arguments: ["ids": hashes, "fields": ["hashString", "group"]])
        guard let torrents = response.arguments?.torrents else { throw TransmissionError.decodingFailed(String(localized: "missing torrent groups")) }
        return torrents
    }

    /// Torrent hashes avoid reusing numeric IDs if a daemon restarts while a sheet is open.
    func assignBandwidthGroup(_ name: String, baseline: [TorrentGroup]) async throws {
        guard !baseline.isEmpty else { return }
        let hashes = baseline.map(\.hashString)
        let latest = try await fetchTorrentGroups(hashes: hashes)
        guard Set(latest.map(\.hashString)) == Set(hashes), latest.allSatisfy({ torrent in
            baseline.contains { $0.hashString == torrent.hashString && ($0.group == torrent.group || torrent.group == name) }
        }) else { throw ServerOptionsError(message: String(localized: "The selected torrents changed on the server. Reopen the group selector.")) }
        let changed = latest.filter { $0.group != name }.map(\.hashString)
        guard !changed.isEmpty else { return }
        try await sendIgnoringResult(method: "torrent-set", arguments: ["ids": changed, "group": name])
        let verified = try await fetchTorrentGroups(hashes: changed)
        guard Set(verified.map(\.hashString)) == Set(changed), verified.allSatisfy({ $0.group == name }) else {
            throw ServerOptionsError(message: String(localized: "The group assignment could not be verified. Reopen the selector to inspect the current assignments."))
        }
    }

    /// The Properties sheet's fields for the given torrents. On demand only, never in the poll.
    func fetchTorrentProperties(hashes: [String]) async throws -> [TorrentProperties] {
        guard !hashes.isEmpty else { return [] }
        struct Result: Decodable { let torrents: [TorrentProperties] }
        let response: RPCResponse<Result> = try await send(
            method: "torrent-get", arguments: ["ids": hashes, "fields": TorrentProperties.requestedFields])
        guard let torrents = response.arguments?.torrents else { throw TransmissionError.decodingFailed(String(localized: "missing torrent properties")) }
        return torrents
    }

    /// `torrent-set` with only the given keys, targeted by hash (captured when the sheet opened).
    func setTorrentProperties(hashes: [String], arguments: [TorrentProperty: ServerOptionValue]) async throws {
        guard !hashes.isEmpty, !arguments.isEmpty else { return }
        var payload = Dictionary(uniqueKeysWithValues: arguments.map { ($0.key.rawValue, $0.value.jsonValue) })
        payload["ids"] = hashes
        try await sendIgnoringResult(method: "torrent-set", arguments: payload)
    }

    /// Sets (or clears, with nil) the regular speed limit for one direction in
    /// KB/s. Like the legacy app, this also leaves turtle mode so the new limit
    /// is the one in force.
    func setSpeedLimit(_ direction: SpeedDirection, kbps: Int?) async throws {
        try await sendIgnoringResult(
            method: "session-set", arguments: Self.speedLimitArguments(direction, kbps: kbps))
    }

    /// Turns turtle ("alternative speed") mode on or off.
    func setAltSpeedEnabled(_ enabled: Bool) async throws {
        try await sendIgnoringResult(method: "session-set", arguments: ["alt-speed-enabled": enabled])
    }

    /// Sets the turtle-mode limit for one direction in KB/s.
    func setAltSpeed(_ direction: SpeedDirection, kbps: Int) async throws {
        try await sendIgnoringResult(
            method: "session-set", arguments: ["alt-speed-\(direction.rawValue)": kbps])
    }

    nonisolated static func speedLimitArguments(_ direction: SpeedDirection, kbps: Int?) -> [String: Any] {
        var args: [String: Any] = [
            "speed-limit-\(direction.rawValue)-enabled": kbps != nil,
            "alt-speed-enabled": false,
        ]
        if let kbps { args["speed-limit-\(direction.rawValue)"] = kbps }
        return args
    }

    func fetchTorrents(fields: [String] = Torrent.requestedFields) async throws -> [Torrent] {
        let args = Self.tableArguments(Torrent.inDecodeOrder(fields))
        let response: RPCResponse<TorrentListArguments> = try await send(method: "torrent-get", arguments: args)
        return response.arguments?.torrents ?? []
    }

    /// The second pass at launch: `critical` completed with the rest of `fields`.
    /// Throws when a torrent has been added since; ask for everything then.
    func fetchTorrents(completing critical: [Torrent], fields: [String]) async throws -> [Torrent] {
        let known = Dictionary(critical.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let rest = Set(fields).subtracting(Torrent.firstFetchFields).union(["id"])
        let response: RPCResponse<TorrentListArguments> = try await send(
            method: "torrent-get", arguments: Self.tableArguments(Torrent.inDecodeOrder(Array(rest))),
            userInfo: [Torrent.knownRowsKey: known])
        guard let torrents = response.arguments?.torrents else { throw TransmissionError.decodingFailed("missing torrents") }
        return torrents
    }

    /// Torrents that changed in the last minute, and the ids removed in it.
    func fetchRecentlyActive(fields: [String]) async throws -> TorrentListArguments {
        var arguments = Self.tableArguments(Torrent.inDecodeOrder(fields))
        arguments["ids"] = "recently-active"
        let response: RPCResponse<TorrentListArguments> = try await send(method: "torrent-get", arguments: arguments)
        guard let changes = response.arguments else { throw TransmissionError.decodingFailed("missing torrents") }
        return changes
    }

    /// Asks for rows as arrays under one header row, which takes the daemon about
    /// half the work and sends less. Daemons too old for it (before 3.00) ignore
    /// `format` and send objects; `TorrentRows` reads both.
    private static func tableArguments(_ fields: [String]) -> [String: Any] {
        ["fields": fields, "format": "table"]
    }

    /// The list without waiting for `fetchSession` to settle the dialect. Assumes
    /// JSON-RPC 2.0, so a daemon older than 4.1 rejects it and this throws; ask
    /// again with `fetchTorrents` once connected.
    func fetchTorrentsBeforeHandshake(fields: [String]) async throws -> [Torrent] {
        let method = "torrent-get"
        let packet = try await dispatchRequest(method: method, arguments: Self.tableArguments(Torrent.inDecodeOrder(fields)),
                                               dialect: .modern, timeout: nil)
        let response: RPCResponse<TorrentListArguments> = try TransmissionRPCWire.decode(
            TorrentListArguments.self, from: packet.data, dialect: .modern, method: method, id: packet.id)
        guard let torrents = response.arguments?.torrents else {
            throw TransmissionError.decodingFailed("missing torrents")
        }
        return torrents
    }

    /// Just what download notifications need, for the poll that runs while the
    /// main window is minimized.
    func fetchTorrentCompletionSamples() async throws -> [TorrentCompletionSample] {
        let args = Self.tableArguments(TorrentCompletionSample.fields)
        let response: RPCResponse<TorrentCompletionSample.Arguments> = try await send(method: "torrent-get", arguments: args)
        return response.arguments?.torrents ?? []
    }

    /// An RPC call that just takes a list of torrent ids and returns nothing.
    private func idsAction(_ method: String, ids: [Int]) async throws {
        try await sendIgnoringResult(method: method, arguments: ["ids": ids])
    }

    func start(ids: [Int]) async throws {
        try await idsAction("torrent-start", ids: ids)
    }

    func stop(ids: [Int]) async throws {
        try await idsAction("torrent-stop", ids: ids)
    }

    func startNow(ids: [Int]) async throws {
        try await idsAction("torrent-start-now", ids: ids)
    }

    func rename(id: Int, path: String, name: String) async throws {
        try await sendRename(id, path: path, name: name)
    }

    func rename(hash: String, path: String, name: String) async throws {
        try await sendRename(hash, path: path, name: name)
    }

    private func sendRename(_ id: any Sendable, path: String, name: String) async throws {
        try await sendIgnoringResult(
            method: "torrent-rename-path",
            arguments: ["ids": [id], "path": path, "name": name]
        )
    }

    func setLocation(ids: [Int], location: String, move: Bool) async throws {
        try await sendSetLocation(ids, location: location, move: move)
    }

    func setLocation(hashes: [String], location: String, move: Bool) async throws {
        try await sendSetLocation(hashes, location: location, move: move)
    }

    private func sendSetLocation(_ ids: [any Sendable], location: String, move: Bool) async throws {
        // As in `sendRemove`: never send an empty list.
        guard !ids.isEmpty else { return }
        try await sendIgnoringResult(
            method: "torrent-set-location",
            arguments: ["ids": ids, "location": location, "move": move]
        )
    }

    func verify(ids: [Int]) async throws {
        try await idsAction("torrent-verify", ids: ids)
    }

    func reannounce(ids: [Int]) async throws {
        try await idsAction("torrent-reannounce", ids: ids)
    }

    /// Where in the queue to move the given torrents.
    enum QueueMove: String {
        case top = "queue-move-top"
        case up = "queue-move-up"
        case down = "queue-move-down"
        case bottom = "queue-move-bottom"
    }

    func queueMove(ids: [Int], to move: QueueMove) async throws {
        try await sendIgnoringResult(method: move.rawValue, arguments: ["ids": ids])
    }

    /// Every torrent's labels by hash, or just those of `hashes`. The list poll doesn't carry
    /// labels unless something on screen shows them, so editing reads them fresh.
    func fetchLabels(hashes: [String]? = nil) async throws -> [String: [String]] {
        struct Row: Decodable { let hashString: String; let labels: [String]? }
        struct Result: Decodable { let torrents: [Row] }
        if hashes?.isEmpty == true { return [:] }
        var arguments: [String: Any] = ["fields": ["hashString", "labels"]]
        if let hashes { arguments["ids"] = hashes }
        let response: RPCResponse<Result> = try await send(method: "torrent-get", arguments: arguments)
        guard let rows = response.arguments?.torrents else {
            throw TransmissionError.decodingFailed(String(localized: "missing torrent labels"))
        }
        return Dictionary(rows.map { ($0.hashString, $0.labels ?? []) }, uniquingKeysWith: { first, _ in first })
    }

    /// Replace the labels of the torrents named by `hashes` (stable across numeric-id reuse).
    func setLabels(_ labels: [String], hashes: [String]) async throws {
        guard !hashes.isEmpty else { return }
        try await sendIgnoringResult(method: "torrent-set", arguments: ["ids": hashes, "labels": labels])
    }

    func setBandwidthPriority(ids: [Int], priority: BandwidthPriority) async throws {
        try await sendIgnoringResult(
            method: "torrent-set",
            arguments: ["ids": ids, "bandwidthPriority": priority.rawValue]
        )
    }

    /// Fetch the file list for one torrent (`files` + `fileStats`). Kept separate
    /// from the list poll because these arrays are heavy and only needed for the
    /// selected torrent.
    func fetchFiles(id: Int) async throws -> [TorrentFile] {
        let args: [String: Any] = ["ids": [id], "fields": ["id", "files", "fileStats"]]
        let response: RPCResponse<TorrentFilesArguments> = try await send(method: "torrent-get", arguments: args)
        return response.arguments?.torrents.first?.files ?? []
    }

    /// Fetch the peer list for one torrent (`peers`). Kept separate from the
    /// list poll for the same reason as `fetchFiles` — the array is heavy and
    /// only needed for the selected torrent. Asks by hash, which stays put
    /// across daemon restarts, and keeps only that torrent's row, so the
    /// answer can never be another torrent's peers.
    func fetchPeers(hash: String) async throws -> [TorrentPeer] {
        let args: [String: Any] = ["ids": [hash], "fields": ["hashString", "peers"]]
        let response: RPCResponse<TorrentPeersArguments> = try await send(method: "torrent-get", arguments: args)
        return response.arguments?.torrents.first { $0.hashString.caseInsensitiveCompare(hash) == .orderedSame }?.peers ?? []
    }

    /// The piece bitfield (`pieces` + `pieceCount` + `pieceSize`) for one
    /// torrent, feeding the Info tab's piece map. On demand, like `fetchPeers`,
    /// since the bitfield grows with the torrent and only the selected one
    /// needs it. Nil when the daemon returns no such torrent.
    func fetchPieces(id: Int) async throws -> TorrentPieces? {
        let args: [String: Any] = ["ids": [id], "fields": ["id", "pieces", "pieceCount", "pieceSize"]]
        let response: RPCResponse<TorrentPiecesArguments> = try await send(method: "torrent-get", arguments: args)
        return response.arguments?.torrents.first
    }

    /// Per-tracker announce/scrape state for one torrent. On demand, like
    /// `fetchPeers`, to keep the list poll light.
    func fetchTrackers(id: Int) async throws -> [TrackerStatsInfo] {
        let args: [String: Any] = ["ids": [id], "fields": ["id", "trackerStats"]]
        let response: RPCResponse<TorrentTrackersArguments> = try await send(method: "torrent-get", arguments: args)
        return response.arguments?.torrents.first?.trackerStats ?? []
    }

    func setFilesWanted(id: Int, fileIndices: [Int], wanted: Bool) async throws {
        guard !fileIndices.isEmpty else { return }
        let key = wanted ? "files-wanted" : "files-unwanted"
        try await sendIgnoringResult(method: "torrent-set", arguments: ["ids": [id], key: fileIndices])
    }

    func setFilePriority(id: Int, fileIndices: [Int], priority: FilePriority) async throws {
        guard !fileIndices.isEmpty else { return }
        let key: String
        switch priority {
        case .low: key = "priority-low"
        case .normal: key = "priority-normal"
        case .high: key = "priority-high"
        }
        try await sendIgnoringResult(method: "torrent-set", arguments: ["ids": [id], key: fileIndices])
    }

    func remove(ids: [Int], deleteLocalData: Bool) async throws {
        try await sendRemove(ids, deleteLocalData: deleteLocalData)
    }

    func remove(hashes: [String], deleteLocalData: Bool) async throws {
        try await sendRemove(hashes, deleteLocalData: deleteLocalData)
    }

    private func sendRemove(_ ids: [any Sendable], deleteLocalData: Bool) async throws {
        guard !ids.isEmpty else { return }
        try await sendIgnoringResult(
            method: "torrent-remove",
            arguments: ["ids": ids, "delete-local-data": deleteLocalData]
        )
    }

    /// Add a torrent from base64 `.torrent` contents (`metainfo`) or a
    /// magnet/URL (`filename`). Returns the resulting torrent name and whether the
    /// daemon reported it as a duplicate.
    func addTorrent(metainfoBase64: String?, filename: String?,
                    downloadDir: String?, paused: Bool) async throws -> AddOutcome {
        var args: [String: Any] = ["paused": paused]
        if let metainfoBase64 { args["metainfo"] = metainfoBase64 }
        if let filename { args["filename"] = filename }
        if let downloadDir, !downloadDir.isEmpty { args["download-dir"] = downloadDir }

        let response: RPCResponse<AddArguments> = try await send(method: "torrent-add", arguments: args)
        if let dup = response.arguments?.duplicate {
            return AddOutcome(name: dup.name ?? "torrent", duplicate: true)
        }
        return AddOutcome(name: response.arguments?.added?.name ?? "torrent", duplicate: false)
    }

    /// Free space (bytes) for a server path. Returns nil if the daemon can't
    /// report it. Mirrors the legacy "Free disk space" display.
    func freeSpace(path: String) async throws -> Int64? {
        let response: RPCResponse<FreeSpaceArguments> = try await send(
            method: "free-space", arguments: ["path": path])
        return response.arguments?.sizeBytes
    }

    /// Server ▸ Statistics: transfer totals for this daemon run and all time.
    func fetchServerStatistics() async throws -> ServerStatistics {
        let response: RPCResponse<ServerStatistics> = try await send(method: "session-stats", arguments: [:])
        guard let statistics = response.arguments else {
            throw TransmissionError.decodingFailed(String(localized: "missing server statistics"))
        }
        return statistics
    }

    // MARK: - Core

    /// A response whose `arguments` we don't need to inspect.
    private struct EmptyArguments: Decodable, Sendable {}

    private func sendIgnoringResult(method: String, arguments: [String: Any]) async throws {
        let _: RPCResponse<EmptyArguments> = try await send(method: method, arguments: arguments)
    }

    private func negotiateSession(timeout: TimeInterval? = nil) async throws -> NegotiatedSession {
        let waiter = UUID()
        let result = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<NegotiatedSession, Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else if pendingNegotiation != nil {
                    pendingNegotiation?.waiters[waiter] = continuation
                } else {
                    let id = UUID()
                    let task = Task { await finishNegotiatingSession(id: id, timeout: timeout) }
                    pendingNegotiation = PendingNegotiation(id: id, task: task, waiters: [waiter: continuation])
                }
            }
        } onCancel: {
            Task { await self.cancelNegotiationWaiter(waiter) }
        }
        try Task.checkCancellation()
        return result
    }

    private func cancelNegotiationWaiter(_ waiter: UUID) {
        guard let continuation = pendingNegotiation?.waiters.removeValue(forKey: waiter) else { return }
        if pendingNegotiation?.waiters.isEmpty == true {
            pendingNegotiation?.task.cancel()
            pendingNegotiation = nil
        }
        continuation.resume(throwing: CancellationError())
    }

    private func finishNegotiatingSession(id: UUID, timeout: TimeInterval?) async {
        let result: Result<NegotiatedSession, Error>
        do {
            result = .success(try await probeSession(timeout: timeout))
        } catch {
            result = .failure(error)
        }
        guard let pending = pendingNegotiation, pending.id == id else { return }
        pendingNegotiation = nil
        if case .success(let session) = result {
            negotiatedDialect = session.dialect
            perfLog("RPC negotiated \(session.dialect)")
        }
        for continuation in pending.waiters.values { continuation.resume(with: result) }
    }

    private func probeSession(timeout: TimeInterval?) async throws -> NegotiatedSession {
        let method = "session-get"
        let modern = try await dispatchRequest(method: method, arguments: [:], dialect: .modern, timeout: timeout)
        let dialect: TransmissionRPCWire.Dialect
        let packet: (data: Data, id: Int)
        if TransmissionRPCWire.isLegacyProbeRejection(modern.data) {
            dialect = .legacy
            packet = try await dispatchRequest(method: method, arguments: [:], dialect: dialect, timeout: timeout)
        } else {
            dialect = .modern
            packet = modern
        }
        let response = try TransmissionRPCWire.decode(SessionInfo.self, from: packet.data, dialect: dialect,
                                                      method: method, id: packet.id)
        guard let info = response.arguments, !info.version.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw TransmissionError.decodingFailed(String(localized: "missing session arguments"))
        }
        return NegotiatedSession(dialect: dialect, info: info)
    }

    private func send<Arguments: Decodable>(
        method: String,
        arguments: [String: Any],
        timeout: TimeInterval? = nil,
        userInfo: [CodingUserInfoKey: any Sendable] = [:]
    ) async throws -> RPCResponse<Arguments> {
        let dialect: TransmissionRPCWire.Dialect
        if let negotiatedDialect {
            dialect = negotiatedDialect
        } else {
            dialect = try await negotiateSession().dialect
        }
        let packet = try await dispatchRequest(method: method, arguments: arguments, dialect: dialect,
                                               timeout: timeout)
        return try TransmissionRPCWire.decode(Arguments.self, from: packet.data, dialect: dialect,
                                              method: method, id: packet.id, userInfo: userInfo)
    }

    private func dispatchRequest(method: String, arguments: [String: Any], dialect: TransmissionRPCWire.Dialect,
                                 timeout: TimeInterval?)
        async throws -> (data: Data, id: Int) {
        try Task.checkCancellation()
        nextRequestID &+= 1
        let id = nextRequestID
        let body = try TransmissionRPCWire.encode(method: method, arguments: arguments, dialect: dialect, id: id)
        let (data, http) = try await perform(body: body, timeout: timeout)

        if trPerfLogEnabled, method == "torrent-get" {
            perfLog("torrent-get response: \(data.count) bytes")
        }

        guard http.statusCode == 200 else {
            switch http.statusCode {
            case 401:
                // Transmission challenges with Basic; a Bearer challenge comes from
                // Cloudflare Access (Managed OAuth): no usable token for it.
                if AccessOAuth.resourceMetadataURL(fromWWWAuthenticate: http.value(forHTTPHeaderField: "WWW-Authenticate")) != nil {
                    throw TransmissionError.accessSignInRequired(.signedOut)
                }
                throw TransmissionError.authenticationFailed
            default: throw TransmissionError.httpError(http.statusCode)
            }
        }

        return (data, id)
    }

    /// Max 409 retries. Normally one round-trip fixes it (empty/stale session id
    /// → daemon hands back the current one), but under concurrent RPCs the daemon
    /// can rotate the id again between our retry being built and sent, so allow a
    /// couple more attempts rather than hard-failing on the first re-rotation.
    private static let maxSessionRetries = 3

    /// The extra headers for one request. Anything `HeaderValidation` rejects
    /// (a reserved name, a line break) is dropped here too, in case a hand-edited
    /// preferences file got past Settings.
    private func extraHeaders() async throws -> [CustomHeader] {
        var result: [CustomHeader] = []
        for source in headerSources {
            for header in try await source.headers() where HeaderValidation.issue(at: 0, in: [header]) == nil {
                result.append(CustomHeader(name: header.name.trimmingCharacters(in: .whitespaces), value: header.value))
            }
        }
        return result
    }

    private func perform(body: Data, timeout: TimeInterval?) async throws -> (Data, HTTPURLResponse) {
        var extra = try await extraHeaders()
        var attempt = 0
        var renewedCredentials = false
        while true {
            try Task.checkCancellation()
            var request = URLRequest(url: endpoint)
            request.httpShouldHandleCookies = false
            if let timeout { request.timeoutInterval = timeout }
            request.httpMethod = "POST"
            request.httpBody = body
            // Custom headers first, so the built-in ones below always win.
            for header in extra {
                request.setValue(header.value, forHTTPHeaderField: header.name)
            }
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            if let authHeader {
                request.setValue(authHeader, forHTTPHeaderField: "Authorization")
            }
            if let sessionId {
                request.setValue(sessionId, forHTTPHeaderField: Self.sessionIdHeader)
            }

            let data: Data
            let response: URLResponse
            do {
                (data, response) = try await session.data(for: request, delegate: RedirectRefuser.shared)
            } catch {
                try Task.checkCancellation()
                throw TransmissionError.connectionFailed(error.localizedDescription)
            }
            try Task.checkCancellation()

            guard let http = response as? HTTPURLResponse else {
                throw TransmissionError.connectionFailed(String(localized: "non-HTTP response"))
            }

            if (300..<400).contains(http.statusCode) {
                let location = http.value(forHTTPHeaderField: "Location")
                    .flatMap { URL(string: $0, relativeTo: request.url)?.absoluteURL }
                throw TransmissionError.redirected(status: http.statusCode, location: location)
            }

            // An access proxy refused a credential a header source sent (Cloudflare
            // Access answers with a Bearer challenge): let the sources renew it and
            // retry once. Transmission's own refusal is a Basic challenge.
            if http.statusCode == 401, !renewedCredentials,
               AccessOAuth.resourceMetadataURL(fromWWWAuthenticate: http.value(forHTTPHeaderField: "WWW-Authenticate")) != nil {
                renewedCredentials = true
                var renewed = false
                for source in headerSources where await source.requestRejected() { renewed = true }
                if renewed {
                    extra = try await extraHeaders()
                    continue
                }
            }

            // CSRF: capture the session id from the 409 and replay, using whatever
            // id the daemon reports as current at retry time (not a stale snapshot).
            if http.statusCode == 409, attempt < Self.maxSessionRetries,
               let newId = http.value(forHTTPHeaderField: Self.sessionIdHeader), !newId.isEmpty {
                sessionId = newId
                attempt += 1
                continue
            }

            return (data, http)
        }
    }
}
