import AppKit
import Foundation

/// Transmission torrent status codes (RPC spec). Mirrors the legacy app's `tsXxx`
/// constants in `rpc.pas`.
enum TorrentStatus: Int, Sendable {
    case stopped = 0
    case checkWait = 1
    case checking = 2
    case downloadWait = 3
    case downloading = 4
    case seedWait = 5
    case seeding = 6

    /// Stable English, for AppleScript.
    var scriptingName: String {
        switch self {
        case .stopped: return "Stopped"
        case .checkWait: return "Queued (check)"
        case .checking: return "Checking"
        case .downloadWait: return "Queued (down)"
        case .downloading: return "Downloading"
        case .seedWait: return "Queued (seed)"
        case .seeding: return "Seeding"
        }
    }

    var displayName: String {
        switch self {
        case .stopped: return String(localized: "Stopped")
        case .checkWait: return String(localized: "Queued (check)")
        case .checking: return String(localized: "Checking")
        case .downloadWait: return String(localized: "Queued (down)")
        case .downloading: return String(localized: "Downloading")
        case .seedWait: return String(localized: "Queued (seed)")
        case .seeding: return String(localized: "torrent.status.seeding", defaultValue: "Seeding")
        }
    }

    /// True while the daemon is actively running this torrent (not stopped).
    var isActive: Bool { self != .stopped }
}

/// Status icon before each torrent's name in the main list. States the sidebar's
/// Status section also has use its symbol and color.
enum TorrentStatusIcon: CaseIterable, Sendable {
    case error
    case downloading
    case checking
    case seeding
    case finished
    case queued
    case stopped

    private var sidebarStatus: StatusFilter? {
        switch self {
        case .error: return .error
        case .downloading: return .downloading
        case .finished: return .completed
        case .queued: return .waiting
        case .stopped: return .stopped
        case .checking, .seeding: return nil
        }
    }

    var symbolName: String {
        sidebarStatus?.symbol ?? (self == .seeding ? "arrow.up.circle" : "arrow.trianglehead.2.clockwise")
    }

    var color: NSColor {
        sidebarStatus?.color ?? (self == .seeding ? .systemGreen : .systemOrange)
    }
}

/// Transmission `bandwidthPriority` values (RPC spec): -1 low, 0 normal, 1 high.
enum BandwidthPriority: Int, Sendable, CaseIterable {
    case low = -1
    case normal = 0
    case high = 1

    /// Stable English, for AppleScript.
    var scriptingName: String {
        switch self {
        case .low: return "Low"
        case .normal: return "Normal"
        case .high: return "High"
        }
    }

    var displayName: String { FilePriority(rawValue: rawValue)!.displayName }
}

/// Transmission `seedRatioMode` values (RPC spec): 0 use the global limit, 1 use
/// this torrent's own `seedRatioLimit`, 2 seed regardless of ratio.
/// Per-torrent `seedIdleMode` uses the same values.
enum SeedRatioMode: Int, Sendable, CaseIterable {
    case global = 0
    case single = 1
    case unlimited = 2
}

/// Per-file priority (`torrent-set` `priority-low/normal/high`). Same raw values
/// as `BandwidthPriority` but a distinct type because the RPC methods differ.
enum FilePriority: Int, Sendable, CaseIterable {
    case low = -1
    case normal = 0
    case high = 1

    var displayName: String {
        switch self {
        case .low: return String(localized: "Low")
        case .normal: return String(localized: "Normal")
        case .high: return String(localized: "High")
        }
    }
}

/// One file inside a torrent, merged from the `files` and `fileStats` arrays of a
/// single-torrent `torrent-get`. `index` is the file's position in those arrays —
/// the id used by `files-wanted` / `priority-*`.
struct TorrentFile: Sendable, Equatable, Identifiable {
    let index: Int
    let name: String
    let length: Int64
    let bytesCompleted: Int64
    let wanted: Bool
    let priorityRaw: Int

    var id: Int { index }
    var percentDone: Double { length > 0 ? Double(bytesCompleted) / Double(length) : 1 }
    var priority: FilePriority { FilePriority(rawValue: priorityRaw) ?? .normal }
}

/// A single torrent as returned by `torrent-get`. Only the MVP fields are decoded.
struct Torrent: Codable, Sendable, Identifiable, Equatable {
    let id: Int
    let name: String
    let statusRaw: Int
    /// RPC `isFinished`: the daemon stopped this torrent because it reached its seed
    /// ratio / idle limit. Only meaningful together with `status == .stopped`.
    let isFinished: Bool
    let percentDone: Double
    let totalSize: Int64
    let sizeWhenDone: Int64
    let leftUntilDone: Int64
    var rateDownload: Int64
    var rateUpload: Int64
    var eta: Int
    let uploadRatio: Double
    let downloadDir: String
    let errorString: String
    let peersConnected: Int
    let peersSendingToUs: Int
    let peersGettingFromUs: Int
    let addedDate: Double
    var hashString: String
    let queuePosition: Int
    let bandwidthPriorityRaw: Int
    var trackers: [TrackerInfo]
    var trackerStats: [TrackerStatsInfo]
    var comment: String
    let errorCode: Int
    let doneDate: Double
    let activityDate: Double
    let secondsSeeding: Int
    let downloadedEver: Int64
    /// How much of a magnet's metadata has arrived (1 once it has the torrent
    /// info); only in the `.completion` group.
    let metadataPercentComplete: Double?
    let uploadedEver: Int64
    let seedRatioLimit: Double
    /// Nil when omitted from a slim first poll (`firstFetchFields`).
    let seedRatioModeRaw: Int?
    let recheckProgress: Double
    /// Only in the `.labels` group; empty when not requested or the daemon has none.
    let labels: [String]

    enum CodingKeys: String, CodingKey, CaseIterable {
        case id
        case name
        case statusRaw = "status"
        case isFinished
        case percentDone
        case totalSize
        case sizeWhenDone
        case leftUntilDone
        case rateDownload
        case rateUpload
        case eta
        case uploadRatio
        case downloadDir
        case errorString
        case peersConnected
        case peersSendingToUs
        case peersGettingFromUs
        case addedDate
        case hashString
        case queuePosition
        case bandwidthPriorityRaw = "bandwidthPriority"
        case trackers
        case trackerStats
        case comment
        case errorCode = "error"
        case doneDate
        case activityDate
        case secondsSeeding
        case downloadedEver
        case metadataPercentComplete
        case uploadedEver
        case seedRatioLimit
        case seedRatioModeRaw = "seedRatioMode"
        case recheckProgress
        case labels
    }

    /// Tolerant decode: identity/display fields are required, but the heavier or
    /// secondary fields (`trackers`, `comment`, peers, ever-totals, dates, seed
    /// ratio) `decodeIfPresent` with defaults. This lets a slim first poll
    /// (`firstFetchFields`) omit them for a faster cold paint while a later full
    /// poll fills them in — and makes decoding robust to protocol variance.
    init(from decoder: Decoder) throws {
        let c = try decoder.rowContainer(keyedBy: CodingKeys.self)
        // In `CodingKeys` order, which `inDecodeOrder` relies on.
        id = try c.decode(Int.self, forKey: .id)
        // The second pass leaves out what the first list brought.
        let known = (decoder.userInfo[Self.knownRowsKey] as? [Int: Torrent])?[id]
        name = try c.decode(String.self, forKey: .name, or: known?.name)
        statusRaw = try c.decode(Int.self, forKey: .statusRaw, or: known?.statusRaw)
        isFinished = try c.decodeIfPresent(Bool.self, forKey: .isFinished) ?? known?.isFinished ?? false
        percentDone = try c.decode(Double.self, forKey: .percentDone, or: known?.percentDone)
        totalSize = try c.decode(Int64.self, forKey: .totalSize, or: known?.totalSize)
        sizeWhenDone = try c.decode(Int64.self, forKey: .sizeWhenDone, or: known?.sizeWhenDone)
        leftUntilDone = try c.decode(Int64.self, forKey: .leftUntilDone, or: known?.leftUntilDone)
        rateDownload = try c.decode(Int64.self, forKey: .rateDownload, or: known?.rateDownload)
        rateUpload = try c.decode(Int64.self, forKey: .rateUpload, or: known?.rateUpload)
        eta = try c.decode(Int.self, forKey: .eta, or: known?.eta)
        uploadRatio = try c.decode(Double.self, forKey: .uploadRatio, or: known?.uploadRatio)
        downloadDir = try c.decode(String.self, forKey: .downloadDir, or: known?.downloadDir)
        errorString = try c.decodeIfPresent(String.self, forKey: .errorString) ?? known?.errorString ?? ""
        peersConnected = try c.decodeIfPresent(Int.self, forKey: .peersConnected) ?? 0
        peersSendingToUs = try c.decodeIfPresent(Int.self, forKey: .peersSendingToUs) ?? 0
        peersGettingFromUs = try c.decodeIfPresent(Int.self, forKey: .peersGettingFromUs) ?? 0
        addedDate = try c.decodeIfPresent(Double.self, forKey: .addedDate) ?? known?.addedDate ?? 0
        hashString = try c.decodeIfPresent(String.self, forKey: .hashString) ?? ""
        queuePosition = try c.decodeIfPresent(Int.self, forKey: .queuePosition) ?? known?.queuePosition ?? 0
        bandwidthPriorityRaw = try c.decodeIfPresent(Int.self, forKey: .bandwidthPriorityRaw) ?? known?.bandwidthPriorityRaw ?? 0
        trackers = try c.decodeIfPresent([TrackerInfo].self, forKey: .trackers) ?? []
        trackerStats = try c.decodeIfPresent([TrackerStatsInfo].self, forKey: .trackerStats) ?? []
        comment = try c.decodeIfPresent(String.self, forKey: .comment) ?? ""
        errorCode = try c.decodeIfPresent(Int.self, forKey: .errorCode) ?? known?.errorCode ?? 0
        doneDate = try c.decodeIfPresent(Double.self, forKey: .doneDate) ?? 0
        activityDate = try c.decodeIfPresent(Double.self, forKey: .activityDate) ?? 0
        secondsSeeding = try c.decodeIfPresent(Int.self, forKey: .secondsSeeding) ?? 0
        downloadedEver = try c.decodeIfPresent(Int64.self, forKey: .downloadedEver) ?? 0
        metadataPercentComplete = try c.decodeIfPresent(Double.self, forKey: .metadataPercentComplete)
        uploadedEver = try c.decodeIfPresent(Int64.self, forKey: .uploadedEver) ?? 0
        seedRatioLimit = try c.decodeIfPresent(Double.self, forKey: .seedRatioLimit) ?? 0
        seedRatioModeRaw = try c.decodeIfPresent(Int.self, forKey: .seedRatioModeRaw)
        recheckProgress = try c.decodeIfPresent(Double.self, forKey: .recheckProgress) ?? known?.recheckProgress ?? 0
        labels = (try? c.decodeIfPresent([String].self, forKey: .labels)) ?? []
    }

    /// False in the first list after a connect, which leaves out hashes (see
    /// `firstFetchFields`). Anything that names a torrent by hash has to wait.
    var isIdentified: Bool { !hashString.isEmpty }

    var status: TorrentStatus { TorrentStatus(rawValue: statusRaw) ?? .stopped }

    /// Stopped by the daemon because a seed limit was reached, as opposed to stopped
    /// by the user. The legacy app showed these as "Finished".
    var isFinishedStopped: Bool { isFinished && status == .stopped }

    /// Status column text: "Finished" for a limit-stopped torrent, else the status name.
    var statusDisplayName: String { isFinishedStopped ? String(localized: "Finished") : status.displayName }

    /// Status column sort key: the raw status, except finished torrents rank after
    /// every other status so they sink to the bottom of an ascending sort.
    var statusSortRank: Int { isFinishedStopped ? TorrentStatus.seeding.rawValue + 1 : statusRaw }

    /// Leading status icon for the Name column; errors take precedence over
    /// the raw status so broken torrents stand out immediately.
    var statusIcon: TorrentStatusIcon {
        if hasError { return .error }
        if isFinishedStopped { return .finished }
        switch status {
        case .downloading: return .downloading
        case .checking:    return .checking
        case .seeding:     return .seeding
        case .downloadWait, .checkWait, .seedWait: return .queued
        case .stopped:     return .stopped
        }
    }

    /// Tooltip and accessibility description for the status icon.
    var statusIconDescription: String { errorDescription ?? statusDisplayName }

    /// Progress (0...1) toward the effective seed ratio limit while actively
    /// seeding, or `nil` when not seeding, when the ratio mode hasn't arrived yet
    /// (slim first poll), or when no positive limit applies.
    func seedingRatioProgress(session: SessionInfo?) -> Double? {
        guard status == .seeding, !hasError,
              let mode = seedRatioModeRaw.flatMap(SeedRatioMode.init(rawValue:)) else { return nil }
        let limit: Double
        switch mode {
        case .single: limit = seedRatioLimit
        case .global: limit = session?.seedRatioLimited == true ? session?.seedRatioLimit ?? 0 : 0
        case .unlimited: return nil
        }
        guard limit > 0 else { return nil }
        return min(max(uploadRatio / limit, 0), 1)
    }

    /// The fraction to show in the progress bar: verify progress while checking,
    /// download progress otherwise (`percentDone` reflects download completion and
    /// is stale/misleading during a recheck).
    var displayProgress: Double { status == .checking ? recheckProgress : percentDone }

    /// True while the torrent is actually transferring (has up/down throughput).
    var isTransferring: Bool { rateDownload > 0 || rateUpload > 0 }

    /// True when the daemon reported a tracker/local error for this torrent.
    var hasError: Bool { !errorString.isEmpty }

    /// The full message with its code, as tooltips and the Info tab show it.
    var errorDescription: String? { hasError ? "[\(errorCode)] \(errorString)" : nil }

    /// Ascending order for the Error column: errored torrents first (so one header
    /// click surfaces them above the error-free majority), then by message.
    func sortsBeforeByError(_ other: Torrent) -> Bool {
        guard hasError == other.hasError else { return hasError }
        return errorString.localizedCaseInsensitiveCompare(other.errorString) == .orderedAscending
    }

    /// Orders `torrents` by `before` in the requested direction. Descending swaps the
    /// operands rather than negating the result: `!before(a, b)` makes every tie "before"
    /// in both directions, which is not a strict weak ordering and lets tied rows
    /// reshuffle between polls. Ties break on `id`, so the order is total and stable.
    static func ordered(_ torrents: [Torrent], ascending: Bool, by before: (Torrent, Torrent) -> Bool) -> [Torrent] {
        torrents.sorted { a, b in
            let (x, y) = ascending ? (a, b) : (b, a)
            if before(x, y) { return true }
            if before(y, x) { return false }
            return a.id < b.id
        }
    }

    /// Multi-column variant of `ordered` with the Mac `NSTableView` semantics: levels are
    /// in priority order (the most recently clicked header first), and a later level
    /// only decides rows that tie on every earlier one. Each level has its own
    /// direction. Ties on every level break on `id`, so the order stays total and stable.
    static func ordered(_ torrents: [Torrent],
                        levels: [(ascending: Bool, before: (Torrent, Torrent) -> Bool)]) -> [Torrent] {
        torrents.sorted { a, b in
            for level in levels {
                let (x, y) = level.ascending ? (a, b) : (b, a)
                if level.before(x, y) { return true }
                if level.before(y, x) { return false }
            }
            return a.id < b.id
        }
    }

    /// ETA string for display. `eta == -1` ("∞") is only meaningful for a torrent
    /// that is genuinely still downloading; for a completed/seeding/stopped torrent
    /// there is nothing left to finish, so show "—" instead.
    var etaDisplay: String {
        guard percentDone < 1, status == .downloading || status == .downloadWait else {
            return "—"
        }
        return Formatters.eta(eta)
    }

    /// Connected seeds (peers currently sending to us) and, when a tracker has
    /// reported one, the swarm-wide seeder total (`-1` when unknown — mirrors the
    /// legacy Pascal app's sentinel for "no tracker stats yet").
    var seedsConnected: Int { peersSendingToUs }
    var seedsTotal: Int { trackerStats.first?.seederCount ?? -1 }

    /// Connected peers we're uploading to, and the swarm-wide leecher total.
    var peersConnectedForUpload: Int { peersGettingFromUs }
    var leechersTotal: Int { trackerStats.first?.leecherCount ?? -1 }

    /// `downloadDir` normalized so location-equivalent strings collapse into one:
    /// runs of "/" collapsed and any trailing "/" trimmed (root "/" preserved).
    /// Two dirs that differ only by a trailing slash (or doubled separators) share
    /// a single sidebar folder node and filter together.
    var normalizedDownloadDir: String { Self.normalizeDownloadDir(downloadDir) }

    /// See `normalizedDownloadDir`. Exposed statically so the sidebar filter can
    /// normalize both sides of a comparison.
    static func normalizeDownloadDir(_ dir: String) -> String {
        var result = ""
        var lastWasSlash = false
        for ch in dir {
            if ch == "/" {
                if lastWasSlash { continue }
                lastWasSlash = true
            } else {
                lastWasSlash = false
            }
            result.append(ch)
        }
        if result.count > 1 && result.hasSuffix("/") { result.removeLast() }
        return result
    }

    /// The remote path of the torrent itself, or (with `fileName`) a file inside
    /// it: the normalized download dir + the torrent's name, or + the file's
    /// relative name. This is the path fed to `ServerConfig.mapRemoteToLocal(_:)`
    /// for Reveal in Finder / Open / drag-out-to-Finder — kept in one place so
    /// those three call sites can't drift apart.
    func remotePath(fileName: String? = nil) -> String {
        normalizedDownloadDir + "/" + (fileName ?? name)
    }

    /// Host of the torrent's primary tracker (e.g. `tracker.example.org`), or nil.
    /// Used to group torrents in the sidebar. Strips a leading `www.`.
    var trackerHost: String? {
        for tracker in trackers {
            if let host = URL(string: tracker.announce)?.host, !host.isEmpty {
                return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
            }
        }
        return nil
    }

    var bandwidthPriority: BandwidthPriority {
        BandwidthPriority(rawValue: bandwidthPriorityRaw) ?? .normal
    }

    var seedRatioMode: SeedRatioMode {
        seedRatioModeRaw.flatMap(SeedRatioMode.init(rawValue:)) ?? .global
    }

    /// Display string for the torrent's seed-ratio limit: the global default,
    /// this torrent's own limit, or ∞ for "seed regardless".
    var seedRatioDisplay: String {
        switch seedRatioMode {
        case .global: return String(localized: "Default")
        case .single: return Formatters.ratio(seedRatioLimit)
        case .unlimited: return "∞"
        }
    }

    /// Effective ratio limit for sorting: global → its own limit value, single →
    /// its limit, unlimited → +∞ so it sorts last.
    var effectiveRatioLimit: Double {
        switch seedRatioMode {
        case .global, .single: return seedRatioLimit
        case .unlimited: return .infinity
        }
    }

    /// A `magnet:` URI built client-side from fields already fetched by
    /// `torrent-get` (`hashString`, `name`, `trackers`) — no separate RPC field
    /// needed. Includes `tr=` params for every known tracker so magnet-based
    /// re-adds don't rely solely on DHT/PEX (which won't work for private torrents).
    var magnetLink: String { Self.buildMagnetLink(hashString: hashString, name: name, trackerURLs: trackers.map(\.announce)) }

    /// Percent-encodes every character except RFC 3986 "unreserved" ones — like
    /// `encodeURIComponent` — so a query-parameter *value* that is itself a URL
    /// (a tracker announce URL) doesn't leak `:`, `/`, `?`, `&` that would be
    /// misparsed as part of the outer magnet URI's query string.
    private static let magnetComponentAllowed: CharacterSet = {
        var set = CharacterSet.alphanumerics
        set.insert(charactersIn: "-_.~")
        return set
    }()

    /// Pure builder behind `magnetLink`, factored out for unit testing.
    static func buildMagnetLink(hashString: String, name: String, trackerURLs: [String]) -> String {
        let dn = name.addingPercentEncoding(withAllowedCharacters: magnetComponentAllowed) ?? name
        var uri = "magnet:?xt=urn:btih:\(hashString)&dn=\(dn)"
        for tracker in trackerURLs {
            let tr = tracker.addingPercentEncoding(withAllowedCharacters: magnetComponentAllowed) ?? tracker
            uri += "&tr=\(tr)"
        }
        return uri
    }

    /// Field groups the regular poll can request. Each one is asked for only while
    /// the UI that shows it is on screen (see `MainWindowController.requiredFieldGroups`),
    /// so a hidden column or a closed Info tab costs nothing on the wire.
    struct FieldGroups: OptionSet, Sendable {
        let rawValue: Int
        /// Seeds and Peers columns: connected counts plus the tracker scrape totals.
        static let seedsAndPeers = FieldGroups(rawValue: 1 << 0)
        /// Uploaded column.
        static let uploaded = FieldGroups(rawValue: 1 << 1)
        /// Ratio-Limit column.
        static let ratioLimit = FieldGroups(rawValue: 1 << 2)
        /// Added column, and the default order when no sort key is set.
        static let added = FieldGroups(rawValue: 1 << 3)
        /// Info tab: comment, dates, ever-totals, peer counts.
        static let info = FieldGroups(rawValue: 1 << 4)
        /// Completed column (`doneDate`).
        static let completed = FieldGroups(rawValue: 1 << 5)
        /// Seeding Time and Last Activity columns, without the heavier Info group.
        static let seedingTime = FieldGroups(rawValue: 1 << 6)
        static let lastActivity = FieldGroups(rawValue: 1 << 7)
        /// What `DownloadCompletionDetector` needs on top of the base fields; asked
        /// for only while download notifications are on.
        static let completion = FieldGroups(rawValue: 1 << 8)
        /// Labels column and sidebar group; only while labels are switched on.
        static let labels = FieldGroups(rawValue: 1 << 9)
        /// Every group the UI asks for, in request order (`.completion` is the
        /// poll's own and comes last).
        static let ordered: [FieldGroups] = [.seedsAndPeers, .uploaded, .ratioLimit, .added, .info, .completed,
                                             .seedingTime, .lastActivity]
        static let all = FieldGroups(ordered)
    }

    /// Always requested: identity, sidebar and filter inputs (`trackers`,
    /// `errorString`, `downloadDir`), the progress/rate columns, and the cheap
    /// scalars the scripting dictionary and context menu read.
    private static let baseFields = [
        "id", "name", "status", "isFinished", "percentDone", "totalSize", "sizeWhenDone",
        "leftUntilDone", "rateDownload", "rateUpload", "eta", "uploadRatio",
        "downloadDir", "errorString", "error", "hashString", "queuePosition",
        "bandwidthPriority", "trackers", "recheckProgress",
    ]

    private static func groupFields(_ group: FieldGroups) -> [String] {
        switch group {
        case .seedsAndPeers: return ["peersSendingToUs", "peersGettingFromUs", "trackerStats"]
        case .uploaded: return ["uploadedEver"]
        case .ratioLimit: return ["seedRatioLimit", "seedRatioMode"]
        case .added: return ["addedDate"]
        case .completed: return ["doneDate"]
        case .seedingTime: return ["secondsSeeding"]
        case .lastActivity: return ["activityDate"]
        case .completion: return ["downloadedEver", "metadataPercentComplete"]
        case .labels: return ["labels"]
        case .info: return ["peersConnected", "peersSendingToUs", "peersGettingFromUs", "addedDate",
                            "comment", "doneDate", "activityDate", "downloadedEver", "uploadedEver"]
        default: return []
        }
    }

    /// The `torrent-get` field list for the given groups: the base fields plus each
    /// requested group's fields, de-duplicated in first-seen order.
    static func fields(for groups: FieldGroups) -> [String] {
        let all = baseFields + (FieldGroups.ordered + [.completion, .labels])
            .filter { groups.contains($0) }
            .flatMap(groupFields)
        var seen = Set<String>()
        return all.filter { seen.insert($0).inserted }
    }

    /// Decoder `userInfo`: rows by id that fill in what a response left out.
    static let knownRowsKey = CodingUserInfoKey(rawValue: "Torrent.knownRows")!

    /// The order `init(from:)` reads fields in, so a table's rows decode in one pass.
    static func inDecodeOrder(_ fields: [String]) -> [String] {
        let wanted = Set(fields)
        return CodingKeys.allCases.map(\.rawValue).filter(wanted.contains)
    }

    /// Every field the UI can read; equal to the list the app used before groups.
    static let requestedFields = fields(for: .all)

    /// A slimmer field set for the very first poll after a fresh connect, so the
    /// cold list paints sooner — especially over high-latency LTE. Drops the two
    /// heaviest contributors (the per-torrent `trackers` array and `comment`) plus
    /// peer/ever/date extras not shown in the default columns. The sidebar tracker
    /// grouping and Info-pane comment fill in on the next (full) poll. Decoding
    /// tolerates the omitted fields via `init(from:)`.
    ///
    /// Hashes don't compress, so they'd be almost half of what is sent; without
    /// them, `isIdentified` holds back what needs them until that poll.
    static let firstFetchFields = [
        "id", "name", "status", "isFinished", "percentDone", "totalSize", "sizeWhenDone",
        "leftUntilDone", "rateDownload", "rateUpload", "eta", "uploadRatio",
        "downloadDir", "error", "errorString", "addedDate",
        "queuePosition", "bandwidthPriority", "recheckProgress",
    ]
}

/// One tracker entry from a torrent's `trackers` array (we only need the URL).
struct TrackerInfo: Codable, Sendable, Equatable {
    let announce: String
}

/// One entry from a torrent's `trackerStats` array — a tracker's announce URL,
/// its last announce/scrape outcome, and the swarm-wide seeder/leecher counts
/// it last reported (`-1` means "unknown"). Everything decodes tolerantly:
/// daemons omit zero-valued fields.
struct TrackerStatsInfo: Codable, Sendable, Equatable, Identifiable {
    let id: Int
    let announce: String
    /// Transmission's `announceState`: 0 inactive, 1 waiting, 2 queued, 3 active.
    let announceState: Int
    let hasAnnounced: Bool
    let lastAnnounceSucceeded: Bool
    let lastAnnounceResult: String
    let hasScraped: Bool
    let lastScrapeSucceeded: Bool
    let lastScrapeResult: String
    /// Epoch seconds; `0` when no announce is scheduled.
    let nextAnnounceTime: Double
    let seederCount: Int
    let leecherCount: Int

    init(id: Int = 0, announce: String = "", announceState: Int = 0,
         hasAnnounced: Bool = false, lastAnnounceSucceeded: Bool = false,
         lastAnnounceResult: String = "", hasScraped: Bool = false,
         lastScrapeSucceeded: Bool = false, lastScrapeResult: String = "",
         nextAnnounceTime: Double = 0, seederCount: Int = -1, leecherCount: Int = -1) {
        self.id = id
        self.announce = announce
        self.announceState = announceState
        self.hasAnnounced = hasAnnounced
        self.lastAnnounceSucceeded = lastAnnounceSucceeded
        self.lastAnnounceResult = lastAnnounceResult
        self.hasScraped = hasScraped
        self.lastScrapeSucceeded = lastScrapeSucceeded
        self.lastScrapeResult = lastScrapeResult
        self.nextAnnounceTime = nextAnnounceTime
        self.seederCount = seederCount
        self.leecherCount = leecherCount
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.nestedRowContainer(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(Int.self, forKey: .id) ?? 0
        announce = try c.decodeIfPresent(String.self, forKey: .announce) ?? ""
        announceState = try c.decodeIfPresent(Int.self, forKey: .announceState) ?? 0
        hasAnnounced = try c.decodeIfPresent(Bool.self, forKey: .hasAnnounced) ?? false
        lastAnnounceSucceeded = try c.decodeIfPresent(Bool.self, forKey: .lastAnnounceSucceeded) ?? false
        lastAnnounceResult = try c.decodeIfPresent(String.self, forKey: .lastAnnounceResult) ?? ""
        hasScraped = try c.decodeIfPresent(Bool.self, forKey: .hasScraped) ?? false
        lastScrapeSucceeded = try c.decodeIfPresent(Bool.self, forKey: .lastScrapeSucceeded) ?? false
        lastScrapeResult = try c.decodeIfPresent(String.self, forKey: .lastScrapeResult) ?? ""
        nextAnnounceTime = try c.decodeIfPresent(Double.self, forKey: .nextAnnounceTime) ?? 0
        seederCount = try c.decodeIfPresent(Int.self, forKey: .seederCount) ?? -1
        leecherCount = try c.decodeIfPresent(Int.self, forKey: .leecherCount) ?? -1
    }

    /// True while an announce is queued or in flight.
    var isUpdating: Bool { announceState == 2 || announceState == 3 }

    /// The Status column (legacy `FillTrackersList`): "Updating" mid-announce,
    /// "Working" after a successful one, otherwise the tracker's own error
    /// text; empty before the first announce. A tracker whose announce worked
    /// but whose scrape failed shows the scrape error — the "tracker doesn't
    /// recognize this torrent" case.
    var statusText: String {
        if isUpdating { return String(localized: "Updating") }
        guard hasAnnounced else { return "" }
        guard lastAnnounceSucceeded else { return lastAnnounceResult }
        if hasScraped, !lastScrapeSucceeded, !lastScrapeResult.isEmpty { return lastScrapeResult }
        return String(localized: "Working")
    }

    /// Seconds until the next announce: `nil` when none is scheduled (or one is
    /// in flight — see `isUpdating`), otherwise clamped to `>= 0`.
    func secondsUntilNextAnnounce(now: Date = Date()) -> Int? {
        guard !isUpdating, nextAnnounceTime > 0 else { return nil }
        return max(0, Int(nextAnnounceTime - now.timeIntervalSince1970))
    }
}

extension TrackerStatsInfo {
    /// The Update In cell: "Updating…" mid-announce, a countdown, or "–" when
    /// nothing is scheduled.
    func updateInText(now: Date = Date()) -> String {
        if isUpdating { return String(localized: "Updating…") }
        guard let seconds = secondsUntilNextAnnounce(now: now) else { return "–" }
        // `eta(0)` reads "Done"; an announce that is due now is "0s", not done.
        return seconds == 0 ? String(localized: "\(0)s") : Formatters.eta(seconds)
    }

    /// Seeds / Leechers cells: blank while the tracker hasn't reported (`< 0`).
    var seedsText: String { seederCount >= 0 ? "\(seederCount)" : "" }
    var leechersText: String { leecherCount >= 0 ? "\(leecherCount)" : "" }
}

// MARK: - Detail-table helpers

/// Header-click cycle shared by the detail tables: ascending → descending →
/// unsorted. AppKit never clears a sort descriptor itself, so a second click
/// on a descending column (which AppKit flips back to ascending) is the cue
/// to clear it.
enum HeaderSortCycle {
    /// `togglingKey` names a column that only flips ascending ↔ descending
    /// (never clears), e.g. the Files tab's Name column.
    static func shouldClear(oldKey: String?, oldAscending: Bool?,
                            newKey: String?, newAscending: Bool?,
                            togglingKey: String? = nil) -> Bool {
        guard let newKey, let oldKey, let newAscending, let oldAscending else { return false }
        return newKey == oldKey && newKey != togglingKey && newAscending && !oldAscending
    }
}

/// Orders overlapping async fetches: each fetch takes a ticket when it starts,
/// and a result is applied only if no later-started fetch has already applied.
/// A slow fetch begun before a change can then never overwrite the post-change
/// refetch that finished first.
struct FetchSequencer {
    private var issued = 0
    private var applied = 0

    mutating func begin() -> Int {
        issued += 1
        return issued
    }

    /// True (and records it) when `ticket` is newer than anything applied so far.
    mutating func shouldApply(_ ticket: Int) -> Bool {
        guard ticket > applied else { return false }
        applied = ticket
        return true
    }
}

/// Rows to re-select after a reload, by identity (a sort or a poll can move
/// items to other rows).
func rowsToReselect<Item: Identifiable>(ids: Set<Item.ID>, in items: [Item]) -> IndexSet {
    IndexSet(items.indices.filter { ids.contains(items[$0].id) })
}

/// One torrent's `trackerStats` array from a single-torrent `torrent-get`.
struct TorrentTrackersEntry: Decodable, Sendable {
    let id: Int
    let trackerStats: [TrackerStatsInfo]
}

/// Decoded `arguments` for a single-torrent trackers `torrent-get`.
struct TorrentTrackersArguments: Decodable, Sendable {
    let torrents: [TorrentTrackersEntry]
}

// MARK: - Trackers sorting

/// Sortable columns of the Trackers tab; raw values match `TrackerColumn`
/// identifiers (the `NSSortDescriptor` keys).
enum TrackerSortKey: String, Sendable {
    case name, status, updateIn, seeds, leechers

    /// Trackers in the given order. `nil` keeps the daemon's order (the third
    /// header-click state). Ties break by tracker id, always ascending.
    /// "No next announce" sorts as 0, so unscheduled trackers cluster together.
    static func sorted(_ trackers: [TrackerStatsInfo], by key: TrackerSortKey?, ascending: Bool,
                       now: Date = Date()) -> [TrackerStatsInfo] {
        guard let key else { return trackers }
        func compare<T: Comparable>(_ l: T, _ r: T) -> ComparisonResult {
            l < r ? .orderedAscending : (l > r ? .orderedDescending : .orderedSame)
        }
        return trackers.sorted { a, b in
            let order: ComparisonResult
            switch key {
            case .name: order = a.announce.localizedStandardCompare(b.announce)
            case .status: order = a.statusText.localizedCaseInsensitiveCompare(b.statusText)
            case .updateIn: order = compare(a.secondsUntilNextAnnounce(now: now) ?? 0,
                                            b.secondsUntilNextAnnounce(now: now) ?? 0)
            case .seeds: order = compare(a.seederCount, b.seederCount)
            case .leechers: order = compare(a.leecherCount, b.leecherCount)
            }
            if order != .orderedSame {
                return ascending ? order == .orderedAscending : order == .orderedDescending
            }
            return a.id < b.id
        }
    }
}

/// Which direction a speed limit applies to.
enum SpeedDirection: String, CaseIterable, Sendable {
    case down, up
}

/// A speed limit as the daemon reports it: KB/s, or nil for unlimited.
struct SpeedLimits: Equatable, Sendable {
    var down: Int?
    var up: Int?

    subscript(direction: SpeedDirection) -> Int? {
        get { direction == .down ? down : up }
        set { if direction == .down { down = newValue } else { up = newValue } }
    }
}

/// Feature versions from the Transmission RPC revision history. JSON-RPC
/// transport selection does not imply that optional response fields exist.
struct TransmissionRPCCapabilities: Sendable {
    private let semantic: (major: Int, minor: Int, patch: Int, stable: Int)?
    private let legacy: Int?

    init(semantic: String?, legacy: Int?) {
        self.legacy = legacy
        if let match = semantic?.wholeMatch(of: #/(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(-[0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*)?(?:\+[0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*)?/#),
           let major = Int(match.1), let minor = Int(match.2), let patch = Int(match.3) {
            self.semantic = (major, minor, patch, match.4 == nil ? 1 : 0)
        } else {
            self.semantic = nil
        }
    }

    var supportsSeedIdle: Bool { allows(3, 4, legacy: 10) }
    var supportsLabels: Bool { allows(5, 0, legacy: 16) }
    var supportsTrackerList: Bool { allows(5, 3, legacy: 17) }
    var supportsGroups: Bool { allows(5, 3, legacy: 17) }
    var supportsPortProtocol: Bool { allows(6, 0, legacy: 18) }

    private func allows(_ major: Int, _ minor: Int, legacy minimum: Int) -> Bool {
        if (legacy ?? 0) >= minimum { return true }
        return semantic.map { $0 >= (major, minor, 0, 1) } ?? false
    }
}

/// Server-wide counters from `session-stats`, for this daemon run and all time.
/// A daemon may omit a period or a counter; those show as "—".
struct ServerStatistics: Decodable, Equatable, Sendable {
    struct Totals: Decodable, Equatable, Sendable {
        let downloadedBytes: Int64?
        let uploadedBytes: Int64?
        let filesAdded: Int?
        let secondsActive: Int?
    }

    let current: Totals?
    let cumulative: Totals?

    private enum CodingKeys: String, CodingKey {
        case current = "current-stats"
        case cumulative = "cumulative-stats"
    }
}

/// Subset of `session-get` we care about: version, download dir, and the
/// speed-limit state. Speed fields are optional because older daemons omit them.
struct SessionInfo: Codable, Sendable {
    let version: String
    let downloadDir: String?
    let speedLimitDown: Int?
    let speedLimitDownEnabled: Bool?
    let speedLimitUp: Int?
    let speedLimitUpEnabled: Bool?
    let altSpeedEnabled: Bool?
    let altSpeedDown: Int?
    let altSpeedUp: Int?
    /// Bytes per "KB" on this daemon (1000 on Transmission 4.x).
    let speedBytes: Int?
    let rpcVersion: Int?
    let rpcSemver: String?
    /// Global seed ratio limit (`seedRatioLimited` / `seedRatioLimit`).
    let seedRatioLimit: Double?
    let seedRatioLimited: Bool?

    init(
        version: String, downloadDir: String? = nil,
        speedLimitDown: Int? = nil, speedLimitDownEnabled: Bool? = nil,
        speedLimitUp: Int? = nil, speedLimitUpEnabled: Bool? = nil,
        altSpeedEnabled: Bool? = nil, altSpeedDown: Int? = nil, altSpeedUp: Int? = nil,
        speedBytes: Int? = nil, rpcVersion: Int? = nil, rpcSemver: String? = nil,
        seedRatioLimit: Double? = nil, seedRatioLimited: Bool? = nil
    ) {
        self.version = version
        self.downloadDir = downloadDir
        self.speedLimitDown = speedLimitDown
        self.speedLimitDownEnabled = speedLimitDownEnabled
        self.speedLimitUp = speedLimitUp
        self.speedLimitUpEnabled = speedLimitUpEnabled
        self.altSpeedEnabled = altSpeedEnabled
        self.altSpeedDown = altSpeedDown
        self.altSpeedUp = altSpeedUp
        self.speedBytes = speedBytes
        self.rpcVersion = rpcVersion
        self.rpcSemver = rpcSemver
        self.seedRatioLimit = seedRatioLimit
        self.seedRatioLimited = seedRatioLimited
    }

    enum CodingKeys: String, CodingKey {
        case version
        case downloadDir = "download-dir"
        case speedLimitDown = "speed-limit-down"
        case speedLimitDownEnabled = "speed-limit-down-enabled"
        case speedLimitUp = "speed-limit-up"
        case speedLimitUpEnabled = "speed-limit-up-enabled"
        case altSpeedEnabled = "alt-speed-enabled"
        case altSpeedDown = "alt-speed-down"
        case altSpeedUp = "alt-speed-up"
        case units
        case rpcVersion = "rpc-version"
        case rpcSemver = "rpc-version-semver"
        case seedRatioLimit
        case seedRatioLimited
    }

    private struct Units: Codable {
        let speedBytes: Int?
        enum CodingKeys: String, CodingKey { case speedBytes = "speed-bytes" }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decode(String.self, forKey: .version)
        downloadDir = try c.decodeIfPresent(String.self, forKey: .downloadDir)
        speedLimitDown = try c.decodeIfPresent(Int.self, forKey: .speedLimitDown)
        speedLimitDownEnabled = try c.decodeIfPresent(Bool.self, forKey: .speedLimitDownEnabled)
        speedLimitUp = try c.decodeIfPresent(Int.self, forKey: .speedLimitUp)
        speedLimitUpEnabled = try c.decodeIfPresent(Bool.self, forKey: .speedLimitUpEnabled)
        altSpeedEnabled = try c.decodeIfPresent(Bool.self, forKey: .altSpeedEnabled)
        altSpeedDown = try c.decodeIfPresent(Int.self, forKey: .altSpeedDown)
        altSpeedUp = try c.decodeIfPresent(Int.self, forKey: .altSpeedUp)
        speedBytes = try c.decodeIfPresent(Units.self, forKey: .units)?.speedBytes
        rpcVersion = try c.decodeIfPresent(Int.self, forKey: .rpcVersion)
        rpcSemver = try? c.decode(String.self, forKey: .rpcSemver)
        seedRatioLimit = try c.decodeIfPresent(Double.self, forKey: .seedRatioLimit)
        seedRatioLimited = try c.decodeIfPresent(Bool.self, forKey: .seedRatioLimited)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(version, forKey: .version)
        try c.encodeIfPresent(downloadDir, forKey: .downloadDir)
        try c.encodeIfPresent(speedLimitDown, forKey: .speedLimitDown)
        try c.encodeIfPresent(speedLimitDownEnabled, forKey: .speedLimitDownEnabled)
        try c.encodeIfPresent(speedLimitUp, forKey: .speedLimitUp)
        try c.encodeIfPresent(speedLimitUpEnabled, forKey: .speedLimitUpEnabled)
        try c.encodeIfPresent(altSpeedEnabled, forKey: .altSpeedEnabled)
        try c.encodeIfPresent(altSpeedDown, forKey: .altSpeedDown)
        try c.encodeIfPresent(altSpeedUp, forKey: .altSpeedUp)
        try c.encodeIfPresent(speedBytes.map { Units(speedBytes: $0) }, forKey: .units)
        try c.encodeIfPresent(rpcVersion, forKey: .rpcVersion)
        try c.encodeIfPresent(rpcSemver, forKey: .rpcSemver)
        try c.encodeIfPresent(seedRatioLimit, forKey: .seedRatioLimit)
        try c.encodeIfPresent(seedRatioLimited, forKey: .seedRatioLimited)
    }

    /// Torrent labels need Transmission 3.00 (RPC 16) or later.
    var supportsLabels: Bool { TransmissionRPCCapabilities(semantic: rpcSemver, legacy: rpcVersion).supportsLabels }

    /// True when turtle ("alternative speed") mode is on.
    var isTurtleOn: Bool { altSpeedEnabled ?? false }

    /// The regular (non-turtle) limits; nil = unlimited.
    var normalLimits: SpeedLimits {
        SpeedLimits(
            down: (speedLimitDownEnabled ?? false) ? speedLimitDown : nil,
            up: (speedLimitUpEnabled ?? false) ? speedLimitUp : nil)
    }

    /// The turtle-mode limits (always finite on the daemon).
    var turtleLimits: SpeedLimits { SpeedLimits(down: altSpeedDown, up: altSpeedUp) }

    /// The limits actually in force right now.
    var effectiveLimits: SpeedLimits { isTurtleOn ? turtleLimits : normalLimits }
}

/// Rolling window of whole-server (down, up) byte/s samples for the status-bar
/// sparkline. Fed once per poll; cleared on a server switch.
struct RateHistory: Equatable, Sendable {
    static let defaultCapacity = 60

    private(set) var down: [Int64] = []
    private(set) var up: [Int64] = []
    let capacity: Int

    init(capacity: Int = RateHistory.defaultCapacity) {
        self.capacity = max(1, capacity)
    }

    var count: Int { down.count }

    mutating func append(down d: Int64, up u: Int64) {
        down.append(d)
        up.append(u)
        if down.count > capacity {
            down.removeFirst(down.count - capacity)
            up.removeFirst(up.count - capacity)
        }
    }

    mutating func removeAll() {
        down.removeAll()
        up.removeAll()
    }
}

// MARK: - RPC envelope

/// Generic Transmission RPC response: `{ "result": "...", "arguments": { ... } }`.
struct RPCResponse<Arguments: Decodable>: Decodable {
    let result: String
    let arguments: Arguments?

    init(result: String, arguments: Arguments?) {
        self.result = result
        self.arguments = arguments
    }

    private enum CodingKeys: String, CodingKey { case result, arguments }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        result = try container.decode(String.self, forKey: .result)
        // Failed RPCs may return an empty or differently shaped arguments object.
        // Preserve the server's error instead of trying to decode a success payload.
        arguments = result == "success" ? try container.decodeIfPresent(Arguments.self, forKey: .arguments) : nil
    }
}

/// Decoded `arguments` for `torrent-get`.
typealias TorrentListArguments = TorrentRows<Torrent>

// MARK: - Files RPC decoding

/// Raw `files` array entry from a single-torrent `torrent-get`.
private struct RawFile: Decodable {
    let name: String
    let length: Int64
    let bytesCompleted: Int64
}

/// Raw `fileStats` array entry (parallel to `files`).
private struct RawFileStat: Decodable {
    let wanted: Bool
    let priority: Int

    private enum CodingKeys: CodingKey { case wanted, priority }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        if let flag = try? fields.decode(Bool.self, forKey: .wanted) {
            wanted = flag
        } else {
            let number = try fields.decode(Int.self, forKey: .wanted)
            guard number == 0 || number == 1 else {
                throw DecodingError.dataCorruptedError(forKey: .wanted, in: fields, debugDescription: "invalid file wanted flag")
            }
            wanted = number == 1
        }
        priority = try fields.decode(Int.self, forKey: .priority)
    }
}

/// One torrent's `files` + `fileStats`, merged into `[TorrentFile]`.
struct TorrentFilesEntry: Decodable, Sendable {
    let id: Int
    let files: [TorrentFile]

    private enum CodingKeys: String, CodingKey {
        case id, files, fileStats
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int.self, forKey: .id)
        let raw = try c.decode([RawFile].self, forKey: .files)
        let stats = try c.decodeIfPresent([RawFileStat].self, forKey: .fileStats) ?? []
        files = raw.enumerated().map { index, file in
            let stat = stats.indices.contains(index) ? stats[index] : nil
            return TorrentFile(
                index: index,
                name: file.name,
                length: file.length,
                bytesCompleted: file.bytesCompleted,
                wanted: stat?.wanted ?? true,
                priorityRaw: stat?.priority ?? 0
            )
        }
    }
}

/// Decoded `arguments` for a single-torrent files `torrent-get`.
struct TorrentFilesArguments: Decodable, Sendable {
    let torrents: [TorrentFilesEntry]
}

// MARK: - Peers RPC decoding

/// One entry from a torrent's `peers` array (single-torrent `torrent-get`).
/// Everything but `address` decodes tolerantly: daemons omit zero-valued
/// fields (`rateToClient`/`rateToPeer`, sometimes `port`) — the legacy app
/// guarded those with `IndexOfName`.
struct TorrentPeer: Decodable, Sendable, Equatable, Identifiable {
    let address: String
    let port: Int
    let clientName: String
    let flagStr: String
    let progress: Double
    let rateToClient: Int64
    let rateToPeer: Int64
    let isEncrypted: Bool
    let isIncoming: Bool
    let isUTP: Bool
    let isDownloadingFrom: Bool
    let isUploadingTo: Bool
    /// ISO 3166 alpha-2 country from the optional GeoIP database; filled in by the
    /// Peers tab after decoding (never sent by the daemon). "" when unknown.
    var countryCode: String = ""

    /// Address + port — unique per connected peer; the identity that survives
    /// the table reloads each poll.
    var id: String { "\(address):\(port)" }

    private enum CodingKeys: String, CodingKey {
        case address, port, clientName, flagStr, progress
        case rateToClient, rateToPeer
        case isEncrypted, isIncoming, isUTP
        case isDownloadingFrom, isUploadingTo
    }

    init(address: String = "", port: Int = 0, clientName: String = "",
         flagStr: String = "", progress: Double = 0,
         rateToClient: Int64 = 0, rateToPeer: Int64 = 0,
         isEncrypted: Bool = false, isIncoming: Bool = false, isUTP: Bool = false,
         isDownloadingFrom: Bool = false, isUploadingTo: Bool = false) {
        self.address = address
        self.port = port
        self.clientName = clientName
        self.flagStr = flagStr
        self.progress = progress
        self.rateToClient = rateToClient
        self.rateToPeer = rateToPeer
        self.isEncrypted = isEncrypted
        self.isIncoming = isIncoming
        self.isUTP = isUTP
        self.isDownloadingFrom = isDownloadingFrom
        self.isUploadingTo = isUploadingTo
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        address = try c.decode(String.self, forKey: .address)
        port = try c.decodeIfPresent(Int.self, forKey: .port) ?? 0
        clientName = try c.decodeIfPresent(String.self, forKey: .clientName) ?? ""
        flagStr = try c.decodeIfPresent(String.self, forKey: .flagStr) ?? ""
        progress = try c.decodeIfPresent(Double.self, forKey: .progress) ?? 0
        rateToClient = try c.decodeIfPresent(Int64.self, forKey: .rateToClient) ?? 0
        rateToPeer = try c.decodeIfPresent(Int64.self, forKey: .rateToPeer) ?? 0
        isEncrypted = try c.decodeIfPresent(Bool.self, forKey: .isEncrypted) ?? false
        isIncoming = try c.decodeIfPresent(Bool.self, forKey: .isIncoming) ?? false
        isUTP = try c.decodeIfPresent(Bool.self, forKey: .isUTP) ?? false
        isDownloadingFrom = try c.decodeIfPresent(Bool.self, forKey: .isDownloadingFrom) ?? false
        isUploadingTo = try c.decodeIfPresent(Bool.self, forKey: .isUploadingTo) ?? false
    }
}

/// One torrent's `peers` array from a single-torrent `torrent-get`.
struct TorrentPeersEntry: Decodable, Sendable {
    let hashString: String
    let peers: [TorrentPeer]
}

/// Decoded `arguments` for a single-torrent peers `torrent-get`.
struct TorrentPeersArguments: Decodable, Sendable {
    let torrents: [TorrentPeersEntry]
}

// MARK: - Peer flag meanings

/// Explains the letters in a peer's `flagStr` (Transmission's connection flags),
/// for the Flags column tooltip.
enum PeerFlagLegend {
    static let meanings: [Character: String] = [
        "O": String(localized: "Optimistic unchoke"),
        "D": String(localized: "Downloading from this peer"),
        "d": String(localized: "Would download from this peer, but it is choking us"),
        "U": String(localized: "Uploading to this peer"),
        "u": String(localized: "Would upload to this peer, but it isn't interested"),
        "K": String(localized: "Peer has unchoked us, but we aren't interested"),
        "?": String(localized: "We unchoked this peer, but it isn't interested"),
        "E": String(localized: "Encrypted connection"),
        "X": String(localized: "Peer found via peer exchange (PEX)"),
        "H": String(localized: "Peer found via DHT"),
        "L": String(localized: "Peer found via local peer discovery"),
        "I": String(localized: "Incoming connection"),
        "T": String(localized: "Connected over µTP"),
    ]

    /// One "X — meaning" line per flag present, in the order given; unknown
    /// letters are shown as-is. Nil when there are no flags to explain.
    static func tooltip(for flagStr: String) -> String? {
        let lines = flagStr.filter { !$0.isWhitespace }.map { flag in
            "\(flag) — \(meanings[flag] ?? String(localized: "Unknown flag"))"
        }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }
}

// MARK: - Peers sorting

/// Sortable columns of the Peers tab. Raw values match `PeerColumn`
/// identifiers (which are the `NSSortDescriptor` keys); sorting itself is the
/// Foundation-only `sorted` below so it is unit-testable.
enum PeerSortKey: String, Sendable {
    case address, country, client, flags, progress, down, up

    /// `ComparisonResult` for two `Comparable` values (Swift's `Comparable`
    /// has no `compare`, unlike Foundation's `NSNumber`).
    private static func compare<T: Comparable>(_ lhs: T, _ rhs: T) -> ComparisonResult {
        if lhs < rhs { return .orderedAscending }
        if lhs > rhs { return .orderedDescending }
        return .orderedSame
    }

    /// Peers in the given order. `nil` key keeps the daemon's own order (the
    /// third header-click state, mirroring the Files tab). Equal primary values
    /// tie-break by address then port, always ascending, so the poll reloads
    /// reorder identically instead of shuffling (`sorted` isn't stable).
    static func sorted(_ peers: [TorrentPeer], by key: PeerSortKey?, ascending: Bool) -> [TorrentPeer] {
        guard let key else { return peers }
        return peers.sorted { a, b in
            let order: ComparisonResult
            switch key {
            // Finder-style numeric-aware compare so IP addresses order by
            // their digit runs ("10.0.0.2" before "10.0.0.10"), not
            // lexicographically.
            case .address: order = a.address.localizedStandardCompare(b.address)
            case .country:
                // Unknown countries sort last when ascending.
                switch (a.countryCode.isEmpty, b.countryCode.isEmpty) {
                case (true, true): order = .orderedSame
                case (true, false): order = .orderedDescending
                case (false, true): order = .orderedAscending
                default: order = a.countryCode.compare(b.countryCode)
                }
            case .client: order = a.clientName.localizedCaseInsensitiveCompare(b.clientName)
            case .flags: order = a.flagStr.localizedCaseInsensitiveCompare(b.flagStr)
            case .progress: order = compare(a.progress, b.progress)
            case .down: order = compare(a.rateToClient, b.rateToClient)
            case .up: order = compare(a.rateToPeer, b.rateToPeer)
            }
            if order != .orderedSame {
                return ascending ? order == .orderedAscending : order == .orderedDescending
            }
            let byAddress = a.address.localizedStandardCompare(b.address)
            if byAddress != .orderedSame { return byAddress == .orderedAscending }
            return a.port < b.port
        }
    }
}

// MARK: - torrent-add

/// The torrent named in a `torrent-add` response (under `torrent-added` or
/// `torrent-duplicate`).
struct AddedTorrent: Decodable, Sendable {
    let id: Int?
    let name: String?
    let hashString: String?
}

/// Decoded `arguments` for `torrent-add`. Exactly one of these is present.
struct AddArguments: Decodable, Sendable {
    let added: AddedTorrent?
    let duplicate: AddedTorrent?

    enum CodingKeys: String, CodingKey {
        case added = "torrent-added"
        case duplicate = "torrent-duplicate"
    }
}

/// Outcome of an add request, surfaced to the UI.
struct AddOutcome: Sendable {
    let name: String
    let duplicate: Bool
}

/// Decoded `arguments` for `free-space`.
struct FreeSpaceArguments: Decodable, Sendable {
    let path: String
    let sizeBytes: Int64

    enum CodingKeys: String, CodingKey {
        case path
        case sizeBytes = "size-bytes"
    }
}

/// Which server path to ask `free-space` about (issue #20).
enum FreeSpaceTarget {
    /// One selected torrent → its own folder; otherwise the sidebar folder filter;
    /// otherwise the daemon's default download dir.
    static func path(selection: [Torrent], sidebarFolder: String?, defaultDir: String?) -> String? {
        if selection.count == 1 { return selection[0].normalizedDownloadDir }
        return sidebarFolder ?? defaultDir
    }
}

// MARK: - Files sorting

/// Sortable columns of the Files tab. Raw values match `FileColumn` identifiers
/// (which are the `NSSortDescriptor` keys). Sorting itself lives in
/// `TorrentFileTree.sorted` — folder nodes compare by their aggregates.
enum TorrentFileSortKey: String, Sendable {
    case name, size, progress, priority
}

// MARK: - Pieces RPC decoding

/// A torrent's piece bitfield from a single-torrent `torrent-get` (`pieces`,
/// `pieceCount`, `pieceSize`): one bit per piece, set when the daemon has it,
/// most-significant bit first within each byte — the order the legacy app's
/// `ProcessPieces` walks (`$80` shifted down). The base64 `pieces` string is
/// decoded once at init; `pieceCount` bounds which bits count, so the padding
/// bits of the last byte are ignored. Everything decodes tolerantly, since
/// daemons omit zero-valued fields.
struct TorrentPieces: Decodable, Sendable, Equatable {
    let pieceCount: Int
    let pieceSize: Int64
    /// The decoded bitfield (`pieces`), possibly shorter than `pieceCount / 8`.
    let bitfield: Data

    private enum CodingKeys: String, CodingKey {
        case pieceCount, pieceSize, pieces
    }

    init(pieceCount: Int, pieceSize: Int64 = 0, bitfield: Data = Data()) {
        self.pieceCount = pieceCount
        self.pieceSize = pieceSize
        self.bitfield = bitfield
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let base64 = try c.decodeIfPresent(String.self, forKey: .pieces) ?? ""
        bitfield = Data(base64Encoded: base64) ?? Data()
        // Only bits the bitfield actually carries can be "present", so bound the
        // reported count by them: a hostile or buggy daemon claiming billions of
        // pieces must not turn `coverage` into a main-thread hang (or overflow
        // its Double→Int conversions). A real daemon sends ⌈pieceCount/8⌉ bytes,
        // so legitimate counts are unchanged.
        let reported = try c.decodeIfPresent(Int.self, forKey: .pieceCount) ?? 0
        pieceCount = max(0, min(reported, bitfield.count * 8))
        pieceSize = max(0, try c.decodeIfPresent(Int64.self, forKey: .pieceSize) ?? 0)
    }

    /// Whether the daemon has piece `index`. False outside `0..<pieceCount` or
    /// beyond the end of a short bitfield.
    func has(_ index: Int) -> Bool {
        guard index >= 0, index < pieceCount else { return false }
        let byteOffset = index >> 3
        guard byteOffset < bitfield.count else { return false }
        let byte = bitfield[bitfield.startIndex + byteOffset]
        return byte & (0x80 >> UInt8(index & 7)) != 0
    }

    /// How many of the `pieceCount` pieces the daemon has.
    var haveCount: Int {
        guard pieceCount > 0 else { return 0 }
        let fullBytes = pieceCount / 8
        let tailBits = pieceCount % 8
        var count = 0
        for (i, byte) in bitfield.enumerated() {
            if i < fullBytes {
                count += byte.nonzeroBitCount
            } else {
                if tailBits > 0 {
                    let mask = UInt8(0xFF) << UInt8(8 - tailBits)
                    count += (byte & mask).nonzeroBitCount
                }
                break
            }
        }
        return count
    }

    /// Share of pieces present in each of `columns` equal buckets across the
    /// piece range — the per-pixel coverage the piece map draws. Pieces are
    /// treated as a continuous span: with fewer columns than pieces a column
    /// averages the pieces inside it, with more columns a piece spreads over
    /// several (each 0 or 1), and a column straddling a boundary gets the
    /// overlap-weighted mix. Empty when `columns` is zero; all zeros for a
    /// torrent with no pieces (a magnet still fetching metadata).
    func coverage(columns: Int) -> [Double] {
        guard columns > 0 else { return [] }
        guard pieceCount > 0 else { return Array(repeating: 0, count: columns) }
        // Pieces past the end of the bitfield are absent; never walk them (the
        // memberwise init doesn't bound `pieceCount` the way decoding does).
        let walkable = min(pieceCount, bitfield.count * 8)
        let perColumn = Double(pieceCount) / Double(columns)
        var result = [Double](repeating: 0, count: columns)
        for column in 0..<columns {
            let lo = Double(column) * perColumn
            let hi = Double(column + 1) * perColumn
            var covered = 0.0
            var piece = Int(lo.rounded(.down))
            let last = min(walkable - 1, Int(hi.rounded(.up)) - 1)
            while piece <= last {
                if has(piece) {
                    covered += min(hi, Double(piece + 1)) - max(lo, Double(piece))
                }
                piece += 1
            }
            // Snap float drift so a complete torrent is exactly 1 (the view merges
            // equal-coverage columns into one fill) and an empty one exactly 0.
            let share = covered / perColumn
            result[column] = share > 1 - 1e-9 ? 1 : (share < 1e-9 ? 0 : share)
        }
        return result
    }

    /// "310 of 1203 pieces · 4.00 MB each" — the legacy `txPieces` caption,
    /// used as the piece map's tooltip and accessibility description.
    var summary: String {
        guard pieceCount > 0 else { return String(localized: "No pieces yet") }
        let text: String
        if pieceSize > 0 {
            let size = Formatters.size(pieceSize)
            text = String(localized: "\(haveCount) of \(pieceCount) pieces · \(size) each")
        } else {
            text = String(localized: "\(haveCount) of \(pieceCount) pieces")
        }
        return text
    }
}

/// Decoded `arguments` for a single-torrent pieces `torrent-get`. Each entry
/// is the flat torrent object (`id` + the three piece fields), so it decodes
/// straight into `TorrentPieces`.
struct TorrentPiecesArguments: Decodable, Sendable {
    let torrents: [TorrentPieces]
}


/// Persisted form of the transfer list's sort order: every `NSSortDescriptor`, primary
/// first, so a secondary sort survives relaunch. Encoded as `["name", "-size"]`
/// (a leading `-` means descending).
enum TorrentSortState {
    static func encode(_ descriptors: [NSSortDescriptor]) -> [String] {
        descriptors.compactMap { d in d.key.map { d.ascending ? $0 : "-" + $0 } }
    }

    static func decode(_ encoded: [String]) -> [NSSortDescriptor] {
        encoded.compactMap { item in
            let descending = item.hasPrefix("-")
            let key = descending ? String(item.dropFirst()) : item
            return key.isEmpty ? nil : NSSortDescriptor(key: key, ascending: !descending)
        }
    }
}
