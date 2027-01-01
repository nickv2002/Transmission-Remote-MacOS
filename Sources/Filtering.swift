import AppKit

/// Status filter rows in the sidebar, mirroring the legacy app's `frow*` set
/// (`filtering.pas`) with native names.
enum StatusFilter: String, CaseIterable, Sendable {
    case all, downloading, completed, active, inactive, stopped, error, waiting

    var displayName: String {
        switch self {
        case .all: return String(localized: "All")
        case .downloading: return String(localized: "sidebar.status.downloading", defaultValue: "Downloading")
        case .completed: return String(localized: "Completed")
        case .active: return String(localized: "Active")
        case .inactive: return String(localized: "Inactive")
        case .stopped: return String(localized: "sidebar.status.stopped", defaultValue: "Stopped")
        case .error: return String(localized: "Error")
        case .waiting: return String(localized: "Waiting")
        }
    }

    /// SF Symbol name for the sidebar row.
    var symbol: String {
        switch self {
        case .all: return "tray.full"
        case .downloading: return "arrow.down.circle"
        case .completed: return "checkmark.circle"
        case .active: return "bolt.circle"
        case .inactive: return "pause.circle"
        case .stopped: return "stop.circle"
        case .error: return "exclamationmark.triangle"
        case .waiting: return "clock"
        }
    }

    /// State color for the sidebar row icon, kept consistent with
    /// `progressColor(for:)` in `MainWindowController`.
    var color: NSColor {
        switch self {
        case .all: return .secondaryLabelColor
        case .downloading: return .controlAccentColor
        case .completed: return .systemGreen
        case .active: return .systemPurple
        case .waiting: return .systemOrange
        case .error: return .systemRed
        case .stopped: return .systemYellow
        case .inactive: return .systemGray
        }
    }

    /// Mirrors `MatchSingleStateFilter` in `filtering.pas`.
    func matches(_ t: Torrent) -> Bool {
        switch self {
        case .all:
            return true
        case .downloading:
            return t.status == .downloading
        case .completed:
            return t.percentDone >= 1 || t.status == .seeding
        case .active:
            return t.status.isActive && t.isTransferring
        case .inactive:
            return !(t.status.isActive && t.isTransferring)
                && t.status != .stopped && t.percentDone < 1
        case .stopped:
            return t.status == .stopped
        case .error:
            return t.hasError
        case .waiting:
            return [.checkWait, .checking, .downloadWait, .seedWait].contains(t.status)
        }
    }
}

/// The active sidebar filter applied to the torrent list: whatever rows are
/// selected in the sidebar. Rows within a section match with OR, sections
/// combine with AND, and an empty section doesn't filter.
struct SidebarFilter: Equatable, Sendable {
    /// Never contains `.all`: "all" is the empty set.
    var statuses: Set<StatusFilter>
    var trackers: Set<String>
    /// Normalized via `Torrent.normalizeDownloadDir(_:)` so path variants
    /// (e.g. trailing slashes) deduplicate and match consistently.
    var folders: Set<String>
    var labels: Set<String>
    /// Selected folders match only themselves (the flat folder list). Set only while
    /// `folders` isn't empty, so an empty filter still equals `.all`.
    var exactFolders = false

    init(statuses: Set<StatusFilter> = [], trackers: Set<String> = [], folders: Set<String> = [],
         labels: Set<String> = []) {
        self.statuses = statuses.subtracting([.all])
        self.trackers = trackers
        self.folders = Set(folders.map(Torrent.normalizeDownloadDir))
        self.labels = labels
    }

    static func status(_ status: StatusFilter) -> SidebarFilter {
        SidebarFilter(statuses: [status])
    }

    static func tracker(_ host: String) -> SidebarFilter {
        SidebarFilter(trackers: [host])
    }

    static func folder(_ dir: String) -> SidebarFilter {
        SidebarFilter(folders: [dir])
    }

    static func label(_ label: String) -> SidebarFilter {
        SidebarFilter(labels: [label])
    }

    /// The default "show everything" filter.
    static let all = SidebarFilter()

    /// The single filtered download folder when exactly one folder is selected,
    /// used to point the status bar's free-space readout at that mount.
    var singleFolder: String? {
        folders.count == 1 ? folders.first : nil
    }

    func matchesStatus(_ t: Torrent) -> Bool {
        statuses.isEmpty || statuses.contains { $0.matches(t) }
    }

    /// Takes the already-derived host, so the sidebar can parse it once per torrent.
    func matchesTracker(host: String?) -> Bool {
        trackers.isEmpty || (host.map { trackers.contains($0) } ?? false)
    }

    func matchesFolder(_ normalizedDir: String) -> Bool {
        folders.isEmpty
            || (exactFolders ? folders.contains(normalizedDir) : FolderTree.path(normalizedDir, isWithin: folders))
    }

    func matchesLabels(_ t: Torrent) -> Bool {
        labels.isEmpty || t.labels.contains(where: { labels.contains($0) })
    }

    /// Cheapest checks first: the tracker host and folder are derived on each read.
    func matches(_ t: Torrent) -> Bool {
        matchesStatus(t) && matchesLabels(t)
            && (trackers.isEmpty || matchesTracker(host: t.trackerHost))
            && (folders.isEmpty || matchesFolder(t.normalizedDownloadDir))
    }

    /// Drop any selected trackers, folders, or labels that no longer exist on the
    /// server, keeping the rest of the selection intact.
    mutating func prune(validTrackers: Set<String>, folderTree: FolderTree,
                        validLabels: Set<String>? = nil) {
        trackers.formIntersection(validTrackers)
        folders = folderTree.resolve(folders)
        if let validLabels { labels.formIntersection(validLabels) }
    }
}
