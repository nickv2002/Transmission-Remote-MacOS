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

/// The active sidebar filter applied to the torrent list: one status plus any
/// combination of checked trackers, download folders, and labels.
///
/// Multiple selections within Trackers, Folders, or Labels match with OR (any
/// checked item in that section), while sections combine with AND — matching
/// standard faceted filtering.
struct SidebarFilter: Equatable, Sendable {
    var status: StatusFilter
    var trackers: Set<String>
    /// Normalized via `Torrent.normalizeDownloadDir(_:)` so path variants
    /// (e.g. trailing slashes) deduplicate and match consistently.
    var folders: Set<String>
    var labels: Set<String>

    init(status: StatusFilter = .all, trackers: Set<String> = [], folders: Set<String> = [],
         labels: Set<String> = []) {
        self.status = status
        self.trackers = trackers
        self.folders = Set(folders.map(Torrent.normalizeDownloadDir))
        self.labels = labels
    }

    static func status(_ status: StatusFilter) -> SidebarFilter {
        SidebarFilter(status: status)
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

    var isAll: Bool {
        status == .all && trackers.isEmpty && folders.isEmpty && labels.isEmpty
    }

    /// The single filtered download folder when exactly one folder is checked,
    /// used to point the status bar's free-space readout at that mount.
    var singleFolder: String? {
        folders.count == 1 ? folders.first : nil
    }

    func containsTracker(_ host: String) -> Bool {
        trackers.contains(host)
    }

    func containsFolder(_ dir: String) -> Bool {
        folders.contains(Torrent.normalizeDownloadDir(dir))
    }

    func containsLabel(_ label: String) -> Bool {
        labels.contains(label)
    }

    func matchesStatus(_ t: Torrent) -> Bool {
        status.matches(t)
    }

    func matchesTrackers(_ t: Torrent) -> Bool {
        trackers.isEmpty || (t.trackerHost.map { trackers.contains($0) } ?? false)
    }

    func matchesFolders(_ t: Torrent) -> Bool {
        folders.isEmpty || folders.contains(t.normalizedDownloadDir)
    }

    func matchesLabels(_ t: Torrent) -> Bool {
        labels.isEmpty || t.labels.contains(where: { labels.contains($0) })
    }

    func matches(_ t: Torrent) -> Bool {
        matchesStatus(t) && matchesTrackers(t) && matchesFolders(t) && matchesLabels(t)
    }

    /// Toggle a tracker host in the filter.
    mutating func toggleTracker(_ host: String) {
        Self.toggle(host, in: &trackers)
    }

    /// Toggle a download folder (normalized) in the filter.
    mutating func toggleFolder(_ dir: String) {
        Self.toggle(Torrent.normalizeDownloadDir(dir), in: &folders)
    }

    /// Toggle a label in the filter.
    mutating func toggleLabel(_ label: String) {
        Self.toggle(label, in: &labels)
    }

    /// Drop any checked trackers, folders, or labels that no longer exist on the
    /// server, keeping the rest of the selection intact.
    mutating func prune(validTrackers: Set<String>, validFolders: Set<String>,
                        validLabels: Set<String>? = nil) {
        trackers.formIntersection(validTrackers)
        folders.formIntersection(validFolders)
        if let validLabels { labels.formIntersection(validLabels) }
    }

    /// Exclude `host` from the tracker filter: when nothing (or only `host`, or
    /// a subset not containing `host`) is checked, checks every tracker in
    /// `allTrackers` except `host`; when multiple trackers including `host` are
    /// already checked, unchecks `host` so prior exclusions stay excluded.
    mutating func excludeTracker(_ host: String, among allTrackers: Set<String>) {
        Self.exclude(host, in: &trackers, among: allTrackers)
    }

    /// Reverse the checked trackers against `allTrackers`. No-op while no
    /// trackers are checked (inverting an unfiltered section would check all).
    mutating func invertTrackers(among allTrackers: Set<String>) {
        Self.invert(&trackers, among: allTrackers)
    }

    /// Exclude `dir` (normalized) from the folder filter, matching
    /// `excludeTracker(_:among:)`.
    mutating func excludeFolder(_ dir: String, among allFolders: Set<String>) {
        Self.exclude(
            Torrent.normalizeDownloadDir(dir),
            in: &folders,
            among: Set(allFolders.map(Torrent.normalizeDownloadDir))
        )
    }

    /// Reverse the checked folders against `allFolders`.
    mutating func invertFolders(among allFolders: Set<String>) {
        Self.invert(&folders, among: Set(allFolders.map(Torrent.normalizeDownloadDir)))
    }

    /// Check every label in `allLabels` other than `label`. Because a torrent
    /// can carry multiple labels (or none), this selects other labels rather
    /// than strictly excluding torrents that also carry `label`.
    mutating func selectOtherLabels(except label: String, among allLabels: Set<String>) {
        guard allLabels.count > 1 else { return }
        labels = allLabels.subtracting([label])
    }

    /// Reverse the checked labels against `allLabels`.
    mutating func invertLabels(among allLabels: Set<String>) {
        Self.invert(&labels, among: allLabels)
    }

    private static func toggle(_ value: String, in selected: inout Set<String>) {
        if !selected.insert(value).inserted { selected.remove(value) }
    }

    private static func exclude(_ value: String, in selected: inout Set<String>, among all: Set<String>) {
        guard all.count > 1 else { return }
        if selected.count > 1, selected.contains(value) {
            selected.remove(value)
        } else {
            selected = all.subtracting([value])
        }
    }

    private static func invert(_ selected: inout Set<String>, among all: Set<String>) {
        guard !selected.isEmpty else { return }
        selected = all.subtracting(selected)
    }
}
