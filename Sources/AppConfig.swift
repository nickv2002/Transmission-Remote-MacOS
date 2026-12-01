import Foundation
import Synchronization

/// One named Transmission server connection. Holds exactly the per-connection
/// fields `TransmissionClient` needs.
struct ServerConfig: Codable, Sendable, Equatable {
    /// Stable identity, independent of the (editable) name and host. Settings binds
    /// per-server state to it, so a rename or a resolved host candidate (which
    /// copies this value) still matches. Minted on decode for configs written
    /// before it existed; `PreferencesStore` then writes the minted ids back.
    var id: UUID
    var name: String
    var host: String
    var port: Int
    var useHTTPS: Bool
    var rpcPath: String
    var username: String?
    var password: String?
    /// Remote→local path-mapping rules (see `PathMapping`). Empty for servers that
    /// never need them; populated via the Settings screen.
    var pathMappings: [PathMapping]
    /// Preset speed limits (KB/s) offered in this server's speed-limit menus.
    var downSpeedPresets: [Int]
    var upSpeedPresets: [Int]
    /// Extra HTTP headers sent with every RPC request, in order. Only the names
    /// are stored in `preferences.json`; the values are kept in the Keychain
    /// (`HeaderSecretStore`) and filled in by `PreferencesStore` on load.
    var headers: [CustomHeader]
    /// Whether `headers` are sent. Off keeps them configured but unused.
    var useCustomHeaders: Bool
    /// Sign in through Cloudflare Access in the browser and send the app token
    /// (kept in the Keychain by `AccessSessions`) with requests to this server.
    var useCloudflareAccess: Bool
    /// Ordered Mac-side rules for suggesting a remote destination on add.
    var downloadFolderRules: [DownloadFolderRule]
    /// The original name of an imported profile, kept only in local preferences.
    var profileImportOriginName: String?

    enum CodingKeys: String, CodingKey {
        case id, name, host, port, useHTTPS, rpcPath, username, password, pathMappings
        case downSpeedPresets, upSpeedPresets, headers, useCustomHeaders, useCloudflareAccess
        case downloadFolderRules
        case profileImportOriginName
    }

    init(id: UUID = UUID(), name: String, host: String, port: Int, useHTTPS: Bool, rpcPath: String,
         username: String? = nil, password: String? = nil,
         pathMappings: [PathMapping] = [],
         downSpeedPresets: [Int] = SpeedPresets.defaults,
         upSpeedPresets: [Int] = SpeedPresets.defaults,
         headers: [CustomHeader] = [],
         useCustomHeaders: Bool? = nil,
         useCloudflareAccess: Bool = false,
         downloadFolderRules: [DownloadFolderRule] = [],
         profileImportOriginName: String? = nil) {
        self.id = id
        self.name = name
        self.host = host
        self.port = port
        self.useHTTPS = useHTTPS
        self.rpcPath = rpcPath
        self.username = username
        self.password = password
        self.pathMappings = pathMappings
        self.downSpeedPresets = downSpeedPresets
        self.upSpeedPresets = upSpeedPresets
        self.headers = headers
        // Unspecified: on exactly when there are headers, as before the switch existed.
        self.useCustomHeaders = useCustomHeaders ?? !headers.isEmpty
        self.useCloudflareAccess = useCloudflareAccess
        self.downloadFolderRules = downloadFolderRules
        self.profileImportOriginName = profileImportOriginName
    }

    private struct StoredFolderRule: Decodable {
        let value: DownloadFolderRule?
        init(from decoder: Decoder) { value = try? DownloadFolderRule(from: decoder) }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // Backward-compatible: older preferences have no id, so mint one.
        // A malformed id (hand-edited file) is replaced rather than failing the whole decode.
        id = (try? c.decodeIfPresent(String.self, forKey: .id)).flatMap { $0.flatMap(UUID.init(uuidString:)) } ?? UUID()
        host = try c.decodeIfPresent(String.self, forKey: .host) ?? "localhost"
        port = try c.decodeIfPresent(Int.self, forKey: .port) ?? 9091
        // Default the display name to "host:port" if none was given.
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "\(host):\(port)"
        useHTTPS = try c.decodeIfPresent(Bool.self, forKey: .useHTTPS) ?? false
        rpcPath = try c.decodeIfPresent(String.self, forKey: .rpcPath) ?? "/transmission/rpc"
        username = try c.decodeIfPresent(String.self, forKey: .username)
        password = try c.decodeIfPresent(String.self, forKey: .password)
        // Backward-compatible: configs written before this feature have no key.
        pathMappings = try c.decodeIfPresent([PathMapping].self, forKey: .pathMappings) ?? []
        downSpeedPresets = try c.decodeIfPresent([Int].self, forKey: .downSpeedPresets) ?? SpeedPresets.defaults
        upSpeedPresets = try c.decodeIfPresent([Int].self, forKey: .upSpeedPresets) ?? SpeedPresets.defaults
        // Backward-compatible: preferences written before custom headers have no key.
        headers = try c.decodeIfPresent([CustomHeader].self, forKey: .headers) ?? []
        // Preferences from before the switch: headers that exist were being sent.
        useCustomHeaders = try c.decodeIfPresent(Bool.self, forKey: .useCustomHeaders) ?? !headers.isEmpty
        useCloudflareAccess = try c.decodeIfPresent(Bool.self, forKey: .useCloudflareAccess) ?? false
        let rules = (try? c.decode([StoredFolderRule].self, forKey: .downloadFolderRules)) ?? []
        downloadFolderRules = rules.compactMap(\.value)
        profileImportOriginName = try? c.decode(String.self, forKey: .profileImportOriginName)
    }

    /// The built-in default used when the config has no servers.
    static let localhost = ServerConfig(
        name: "localhost", host: "localhost", port: 9091,
        useHTTPS: false, rpcPath: "/transmission/rpc")
}

/// Validation for a server port as typed in Settings. Pure and Foundation-only, so
/// the Settings pane and the tests share one rule: digits only, 1–65535. It never
/// substitutes a default for bad input.
enum ServerPort {
    static let validRange = 1...65535

    /// The port for `text` (surrounding spaces ignored), or nil when it is blank,
    /// not all ASCII digits, or outside 1–65535.
    static func parse(_ text: String) -> Int? {
        let raw = text.trimmingCharacters(in: .whitespaces)
        guard !raw.isEmpty, raw.allSatisfy({ $0.isASCII && $0.isNumber }),
              let port = Int(raw), validRange.contains(port) else { return nil }
        return port
    }

    /// The message to show for an unusable port, or nil when `text` is valid.
    static func validationMessage(for text: String) -> String? {
        parse(text) == nil ? String(localized: "Enter a port number from 1 to 65535.") : nil
    }
}

/// How the local `.torrent` file is disposed of after the daemon has accepted
/// the add. `none` leaves it in place. This never touches the torrent's
/// downloaded data or removes the torrent itself — only the `.torrent` file
/// used to add it.
enum TorrentFileRemoval: String, Codable, Sendable, CaseIterable {
    /// Leave the `.torrent` file where it is.
    case none
    /// Move the `.torrent` file to the Trash (recoverable).
    case trash
    /// Delete the `.torrent` file permanently.
    case delete

    var displayName: String {
        switch self {
        case .none: return String(localized: "Don't remove the .torrent file")
        case .trash: return String(localized: "Move the .torrent file to Trash")
        case .delete: return String(localized: "Delete the .torrent file permanently")
        }
    }
}

/// Whether the window shows its full title bar ("Transmission Remote" plus the
/// proxy icon, above the toolbar row) or hides it for one slim row.
enum TitleBarStyle: String, Codable, Sendable, CaseIterable {
    case full
    case hidden

    var displayName: String {
        switch self {
        case .full: return String(localized: "Full")
        case .hidden: return String(localized: "Hidden")
        }
    }
}

/// Main-window title bar + toolbar layout: two independent choices, whether the
/// title bar is shown and whether toolbar buttons carry text labels.
struct ToolbarLayout: Equatable, Sendable {
    var titleBar: TitleBarStyle = .full
    var showsLabels = true

    static let `default` = ToolbarLayout()

    // Layout decisions live here (Foundation-only, so tested); the window
    // controller just maps them onto AppKit.

    /// The title row (with the proxy icon) is drawn above the toolbar.
    var showsTitle: Bool { titleBar == .full }
    /// Without labels the buttons show them as tooltips instead.
    var showsToolTips: Bool { !showsLabels }
}

/// Opt-in local watch tied to a saved profile instead of the active toolbar server.
struct WatchFolderSettings: Codable, Equatable, Sendable {
    var enabled = false
    var localFolder = ""
    var serverID: UUID? = nil
    var downloadDir = ""

    var hasValidPaths: Bool {
        localFolder.hasPrefix("/") && !localFolder.utf8.contains(0)
            && RemoteDownloadPath.isAbsolute(downloadDir)
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.enabled == rhs.enabled && lhs.serverID == rhs.serverID
            && lhs.localFolder.utf8.elementsEqual(rhs.localFolder.utf8)
            && lhs.downloadDir.utf8.elementsEqual(rhs.downloadDir.utf8)
    }
}

/// App configuration: the list of named servers, the active one, and the poll
/// interval. Persisted natively as JSON under Application Support by
/// `PreferencesStore` (migrated from the legacy JSONC file on first run) and
/// edited through the native Settings window.
struct AppConfig: Codable, Sendable, Equatable {
    var servers: [ServerConfig]
    var refreshSeconds: Double
    /// Name of the server selected in the config file (the menu/UserDefaults
    /// selection takes precedence at runtime).
    var currentServer: String?
    /// Whether Sparkle should automatically check for updates (once a day, at
    /// most, gated by its own last-check time). Defaults to `true`; the app asks
    /// the user to confirm this once on first launch (`AppDelegate`).
    var autoCheckForUpdates: Bool
    /// Opt in to local notifications for downloads completed on the active server.
    var notifyOnDownloadCompletion: Bool
    /// Default disposition of a `.torrent` file added via the file route, once
    /// the daemon accepts it (including when it reports the torrent was already
    /// present). The Add dialog seeds its per-add dropdown from this and lets
    /// the user override it for that add.
    var removeTorrentFileMethod: TorrentFileRemoval
    /// Show the Add options sheet (destination / start) for torrents arriving
    /// from outside the app — a clicked magnet link, an opened `.torrent`, a drop,
    /// or the clipboard. When off they're added straight away to the daemon's
    /// default folder, started. Mirrors the legacy `ShowAddTorrentWindow`.
    var showAddOptions: Bool
    /// When the app becomes active, add a magnet link (or `.torrent` URL / bare
    /// info-hash) newly copied to the clipboard. Mirrors the legacy
    /// `LinksFromClipboard`, but off by default and never clears the clipboard.
    var addLinksFromClipboard: Bool
    /// Files tab: when a column sort is active, list folders before files
    /// (in both directions). Off interleaves them by the sort key.
    var filesFoldersFirst: Bool
    /// Info tab: show the "Pieces" row (classic progress bar + piece map). Off
    /// hides it and skips the per-poll `pieces` fetch.
    var showPieceMap: Bool
    /// Peers tab: show a Country column from the optional downloaded DB-IP
    /// database. Off by default; turning it on downloads the file (see `GeoIPStore`).
    var showPeerCountry: Bool
    /// Peers tab: look up and display hostnames using this Mac’s DNS.
    var showPeerHostnames: Bool
    var smoothTorrentSpeeds: Bool
    var showRelativeTorrentDates: Bool
    var keepInMenuBarOnClose: Bool
    var hideDockIcon: Bool
    /// Title bar shown/hidden and toolbar button labels shown/hidden.
    var toolbarLayout: ToolbarLayout
    var watchFolder: WatchFolderSettings

    enum CodingKeys: String, CodingKey {
        case servers, refreshSeconds, currentServer, autoCheckForUpdates, notifyOnDownloadCompletion
        case removeTorrentFileMethod, showAddOptions, addLinksFromClipboard, filesFoldersFirst
        case showPieceMap, showPeerCountry, showPeerHostnames, smoothTorrentSpeeds, showRelativeTorrentDates
        case keepInMenuBarOnClose, hideDockIcon
        case titleBar, toolbarLabels
        case toolbarLayout   // legacy single "default"/"compact" setting, decode-only
        case watchFolder
    }

    init(servers: [ServerConfig], refreshSeconds: Double, currentServer: String? = nil,
         autoCheckForUpdates: Bool = true,
         notifyOnDownloadCompletion: Bool = false,
         removeTorrentFileMethod: TorrentFileRemoval = .none,
         showAddOptions: Bool = true,
         addLinksFromClipboard: Bool = false,
         filesFoldersFirst: Bool = true,
         showPieceMap: Bool = true,
         showPeerCountry: Bool = false,
         showPeerHostnames: Bool = false,
         smoothTorrentSpeeds: Bool = false,
         showRelativeTorrentDates: Bool = false,
         keepInMenuBarOnClose: Bool = false,
         hideDockIcon: Bool = false,
         toolbarLayout: ToolbarLayout = .default,
         watchFolder: WatchFolderSettings = .init()) {
        self.servers = Self.normalizedServers(servers.isEmpty ? [.localhost] : servers)
        self.refreshSeconds = max(1, refreshSeconds)
        self.currentServer = currentServer
        self.autoCheckForUpdates = autoCheckForUpdates
        self.notifyOnDownloadCompletion = notifyOnDownloadCompletion
        self.removeTorrentFileMethod = removeTorrentFileMethod
        self.showAddOptions = showAddOptions
        self.addLinksFromClipboard = addLinksFromClipboard
        self.filesFoldersFirst = filesFoldersFirst
        self.showPieceMap = showPieceMap
        self.showPeerCountry = showPeerCountry
        self.showPeerHostnames = showPeerHostnames
        self.smoothTorrentSpeeds = smoothTorrentSpeeds
        self.showRelativeTorrentDates = showRelativeTorrentDates
        self.keepInMenuBarOnClose = keepInMenuBarOnClose
        self.hideDockIcon = keepInMenuBarOnClose && hideDockIcon
        self.toolbarLayout = toolbarLayout
        self.watchFolder = watchFolder
    }

    /// Makes every server's id unique: a later entry repeating an earlier id (a
    /// hand-edited preferences file) gets a fresh one, so each row resolves to its
    /// own server. The first occurrence keeps its id.
    private static func dedupeIDs(_ servers: [ServerConfig]) -> [ServerConfig] {
        var seen: Set<UUID> = []
        return servers.map { server in
            var server = server
            if !seen.insert(server.id).inserted { server.id = UUID() }
            return server
        }
    }

    /// Applies the id and name de-duplication used on every decode and init.
    private static func normalizedServers(_ servers: [ServerConfig]) -> [ServerConfig] {
        dedupeNames(dedupeIDs(servers))
    }

    /// Disambiguates servers that share a name (e.g. two decoded entries that both
    /// fell back to the same "host:port" default) by suffixing " (2)", " (3)", ...
    /// on later duplicates, so `server(named:)` can address every server — a
    /// duplicate name would otherwise make later entries permanently unreachable
    /// via the Server menu until manually renamed in Settings.
    private static func dedupeNames(_ servers: [ServerConfig]) -> [ServerConfig] {
        var seenCounts: [String: Int] = [:]
        return servers.map { server in
            var server = server
            let count = (seenCounts[server.name] ?? 0) + 1
            seenCounts[server.name] = count
            if count > 1 { server.name += " (\(count))" }
            return server
        }
    }

    /// The built-in default config used when nothing is stored yet.
    static let `default` = AppConfig(servers: [.localhost], refreshSeconds: 4,
                                     currentServer: ServerConfig.localhost.name)

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let decoded = try c.decodeIfPresent([ServerConfig].self, forKey: .servers) ?? []
        // Fall back to a single localhost default so the app still launches when
        // `servers` is empty or missing.
        servers = Self.normalizedServers(decoded.isEmpty ? [.localhost] : decoded)
        let refresh = try c.decodeIfPresent(Double.self, forKey: .refreshSeconds) ?? 4
        refreshSeconds = max(1, refresh)
        currentServer = try c.decodeIfPresent(String.self, forKey: .currentServer)
        // Backward-compatible: configs written before this feature have no key.
        autoCheckForUpdates = try c.decodeIfPresent(Bool.self, forKey: .autoCheckForUpdates) ?? true
        notifyOnDownloadCompletion = try c.decodeIfPresent(Bool.self, forKey: .notifyOnDownloadCompletion) ?? false
        // Decode via the raw string (not the enum directly) so an unrecognized
        // value from a future version — or a downgrade — falls back to the safe
        // default instead of failing the whole config decode. Also covers configs
        // from before this key existed, and pre-3-way configs that only ever
        // wrote "trash"/"delete" (their value still decodes fine).
        let methodRaw = try c.decodeIfPresent(String.self, forKey: .removeTorrentFileMethod)
        removeTorrentFileMethod = methodRaw.flatMap(TorrentFileRemoval.init(rawValue:)) ?? .none
        showAddOptions = try c.decodeIfPresent(Bool.self, forKey: .showAddOptions) ?? true
        addLinksFromClipboard = try c.decodeIfPresent(Bool.self, forKey: .addLinksFromClipboard) ?? false
        filesFoldersFirst = try c.decodeIfPresent(Bool.self, forKey: .filesFoldersFirst) ?? true
        showPieceMap = try c.decodeIfPresent(Bool.self, forKey: .showPieceMap) ?? true
        showPeerCountry = try c.decodeIfPresent(Bool.self, forKey: .showPeerCountry) ?? false
        showPeerHostnames = try c.decodeIfPresent(Bool.self, forKey: .showPeerHostnames) ?? false
        smoothTorrentSpeeds = try c.decodeIfPresent(Bool.self, forKey: .smoothTorrentSpeeds) ?? false
        showRelativeTorrentDates = try c.decodeIfPresent(Bool.self, forKey: .showRelativeTorrentDates) ?? false
        keepInMenuBarOnClose = try c.decodeIfPresent(Bool.self, forKey: .keepInMenuBarOnClose) ?? false
        hideDockIcon = keepInMenuBarOnClose ? (try c.decodeIfPresent(Bool.self, forKey: .hideDockIcon) ?? false) : false
        // Raw string, like `removeTorrentFileMethod`: unknown values fall back.
        // The legacy `toolbarLayout` ("compact") only ever meant icon-only buttons
        // (and, wrongly, a hidden title), so it now maps to labels off.
        var layout = ToolbarLayout.default
        if try c.decodeIfPresent(String.self, forKey: .toolbarLayout) == "compact" {
            layout.showsLabels = false
        }
        if let raw = try c.decodeIfPresent(String.self, forKey: .titleBar),
           let style = TitleBarStyle(rawValue: raw) { layout.titleBar = style }
        layout.showsLabels = try c.decodeIfPresent(Bool.self, forKey: .toolbarLabels) ?? layout.showsLabels
        toolbarLayout = layout
        watchFolder = (try? c.decode(WatchFolderSettings.self, forKey: .watchFolder)) ?? .init()
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(servers, forKey: .servers)
        try c.encode(refreshSeconds, forKey: .refreshSeconds)
        try c.encodeIfPresent(currentServer, forKey: .currentServer)
        try c.encode(autoCheckForUpdates, forKey: .autoCheckForUpdates)
        try c.encode(notifyOnDownloadCompletion, forKey: .notifyOnDownloadCompletion)
        try c.encode(removeTorrentFileMethod, forKey: .removeTorrentFileMethod)
        try c.encode(showAddOptions, forKey: .showAddOptions)
        try c.encode(addLinksFromClipboard, forKey: .addLinksFromClipboard)
        try c.encode(filesFoldersFirst, forKey: .filesFoldersFirst)
        try c.encode(showPieceMap, forKey: .showPieceMap)
        try c.encode(showPeerCountry, forKey: .showPeerCountry)
        try c.encode(showPeerHostnames, forKey: .showPeerHostnames)
        try c.encode(smoothTorrentSpeeds, forKey: .smoothTorrentSpeeds)
        try c.encode(showRelativeTorrentDates, forKey: .showRelativeTorrentDates)
        try c.encode(keepInMenuBarOnClose, forKey: .keepInMenuBarOnClose)
        try c.encode(keepInMenuBarOnClose && hideDockIcon, forKey: .hideDockIcon)
        try c.encode(toolbarLayout.titleBar, forKey: .titleBar)
        try c.encode(toolbarLayout.showsLabels, forKey: .toolbarLabels)
        try c.encode(watchFolder, forKey: .watchFolder)
    }

    /// The display names of all configured servers, in file order.
    var serverNames: [String] { servers.map(\.name) }

    /// The server with the given name, if any.
    func server(named name: String) -> ServerConfig? {
        servers.first { $0.name == name }
    }

    /// The server with the given stable id, if any.
    func server(id: UUID) -> ServerConfig? {
        servers.first { $0.id == id }
    }
}

/// Whether the app was launched under test isolation (`-PreferencesPath`). Gates
/// incidental `UserDefaults.standard` reads/writes (first-run prompts, the
/// persisted server selection) that would otherwise leak into or read from the
/// owner's real defaults domain even while preferences themselves are isolated.
enum TestIsolation {
    static var isActive: Bool { PreferencesStore.overrideStoreURL != nil }
}

enum ConfigError: LocalizedError {
    case unreadable(String)
    case malformed(String)

    var errorDescription: String? {
        switch self {
        case .unreadable(let detail): return String(localized: "Could not read the preferences file: \(detail)")
        case .malformed(let detail): return String(localized: "The preferences file is not valid: \(detail)")
        }
    }
}

/// Native preferences store. Persists `AppConfig` as JSON under
/// `~/Library/Application Support/Transmission Remote/preferences.json` (a
/// standard macOS location), replacing the old hand-edited JSONC file. On first
/// run it migrates any legacy JSONC config so an existing server list (including
/// credentials) carries over automatically.
enum PreferencesStore {
    /// When launched with `-PreferencesPath <path>`, all preferences reads/writes
    /// (and `TestIsolation`-gated `UserDefaults` reads/writes elsewhere) redirect
    /// to that path instead of the real Application Support store and never touch
    /// the legacy JSONC migration. Used by the AppleScript test suite so it never
    /// reads or mutates the owner's real server list/credentials.
    static var overrideStoreURL: URL? {
        let args = ProcessInfo.processInfo.arguments
        guard let idx = args.firstIndex(of: "-PreferencesPath"), args.indices.contains(idx + 1)
        else { return nil }
        return URL(fileURLWithPath: args[idx + 1])
    }

    /// The Application Support folder for this app.
    static var supportDirectory: URL {
        let base = (try? FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask,
            appropriateFor: nil, create: false))
            ?? FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support", isDirectory: true)
        return base.appendingPathComponent("Transmission Remote", isDirectory: true)
    }

    /// `~/Library/Application Support/Transmission Remote/preferences.json`
    static var storeURL: URL {
        supportDirectory.appendingPathComponent("preferences.json", isDirectory: false)
    }

    /// The legacy JSONC file we migrate from (and then leave in place as a backup).
    static var legacyConfigURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config", isDirectory: true)
            .appendingPathComponent("transmission-remote-mac", isDirectory: true)
            .appendingPathComponent("config.jsonc", isDirectory: false)
    }

    /// Load the stored preferences, migrating from legacy JSONC or seeding a
    /// default on first run. Always leaves a `preferences.json` on disk afterward.
    static func load() throws -> AppConfig {
        try loadReportingFirstRun().config
    }

    /// Like `load()`, and also reports whether this launch had no stored settings
    /// and nothing to migrate, so the built-in placeholder server was seeded and
    /// the user still has to configure a real one.
    static func loadReportingFirstRun() throws -> (config: AppConfig, isFirstRun: Bool) {
        var result = if let override = overrideStoreURL {
            try loadReportingFirstRun(storeURL: override, legacyURL: nil)
        } else {
            try loadReportingFirstRun(storeURL: storeURL, legacyURL: legacyConfigURL)
        }
        do {
            result.config = try headerSecrets.hydrate(result.config)
            headerValuesLoaded.withLock { $0 = true }
        } catch {
            // Keep running without the values (requests then go out without those
            // headers), and never write values back this session: the in-memory
            // copies are empty, and saving them would erase the stored ones.
            NSLog("Couldn’t read custom header values: \(error.localizedDescription)")
        }
        return result
    }

    /// Persist the config as pretty-printed JSON, creating the support folder.
    /// Header values go to the Keychain first (only when they were read at launch);
    /// the JSON is written even if that fails, and the Keychain error is rethrown.
    static func save(_ config: AppConfig) throws {
        var secretsError: Error?
        if headerValuesLoaded.withLock({ $0 }) {
            do { try headerSecrets.persist(config) } catch { secretsError = error }
        }
        try save(config, to: overrideStoreURL ?? storeURL)
        // A removed server's Access session goes with it.
        try? AccessSessions.shared.prune(keeping: Set(config.servers.map(\.id)))
        if let secretsError { throw secretsError }
    }

    /// Where header values are kept: the login Keychain, or memory under test
    /// isolation so a scripted run never touches the real Keychain.
    static let headerSecrets: any HeaderSecretStore =
        TestIsolation.isActive ? InMemoryHeaderStore() : KeychainHeaderStore()

    /// Whether this launch read the header values, which gates writing them back.
    private static let headerValuesLoaded = Mutex(false)

    // MARK: - Testable core (path-injectable)

    /// Load from `storeURL`, migrating from `legacyURL` (or the built-in default)
    /// when no native store exists yet, then persisting the result.
    static func load(storeURL: URL, legacyURL: URL?) throws -> AppConfig {
        try loadReportingFirstRun(storeURL: storeURL, legacyURL: legacyURL).config
    }

    static func loadReportingFirstRun(storeURL: URL, legacyURL: URL?) throws
        -> (config: AppConfig, isFirstRun: Bool) {
        if FileManager.default.fileExists(atPath: storeURL.path) {
            let data: Data
            do {
                data = try Data(contentsOf: storeURL)
            } catch {
                throw ConfigError.unreadable(error.localizedDescription)
            }
            let config = try decode(data)
            // Older stores have servers without ids, and hand-edited stores can repeat
            // one: decoding minted or de-duplicated them, so write the ids back once,
            // or every launch would mint different ones.
            if let migrated = addingServerIDs(to: data, from: config) {
                try? migrated.write(to: storeURL, options: .atomic)
            }
            return (config, false)
        }

        // First run for the native store: migrate the legacy JSONC if present,
        // otherwise start from the built-in default.
        let legacy = legacyURL.flatMap { try? loadLegacyJSONC(from: $0) }
        let migrated = legacy ?? .default
        try save(migrated, to: storeURL)
        return (migrated, legacy == nil)
    }

    static func save(_ config: AppConfig, to url: URL) throws {
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try encode(config).write(to: url, options: .atomic)
        } catch {
            throw ConfigError.unreadable(error.localizedDescription)
        }
    }

    /// True when any stored server entry has no `id` key (written before ids existed).
    static func lacksServerIDs(_ data: Data) -> Bool {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let servers = object["servers"] as? [[String: Any]] else { return false }
        return servers.contains { $0["id"] == nil }
    }

    /// The stored JSON with the ids from `config` written back wherever the file
    /// lacks one or repeats one (minted or de-duplicated on decode) — every other
    /// key, including any this version doesn't know, is kept as it was. Nil when
    /// nothing differs (the file is then never rewritten on launch).
    static func addingServerIDs(to data: Data, from config: AppConfig) -> Data? {
        guard var object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              var servers = object["servers"] as? [[String: Any]],
              servers.count == config.servers.count else { return nil }
        var changed = false
        for i in servers.indices {
            let id = config.servers[i].id.uuidString
            if servers[i]["id"] as? String != id {
                servers[i]["id"] = id
                changed = true
            }
        }
        guard changed else { return nil }
        object["servers"] = servers
        return try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
    }

    /// Decode native preferences JSON into an `AppConfig`.
    static func decode(_ data: Data) throws -> AppConfig {
        do {
            return try JSONDecoder().decode(AppConfig.self, from: data)
        } catch {
            throw ConfigError.malformed(error.localizedDescription)
        }
    }

    /// Encode an `AppConfig` to pretty-printed, key-sorted JSON.
    static func encode(_ config: AppConfig) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(config)
    }

    /// Read a legacy JSONC config from `url`, or nil if the file is absent.
    static func loadLegacyJSONC(from url: URL) throws -> AppConfig? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let data = try Data(contentsOf: url)
        // JSONDecoder has no comment support, so normalize JSONC → object via
        // JSONSerialization's JSON5 reader (handles // /* */ comments and
        // trailing commas), then re-encode and decode into the typed struct.
        let object = try JSONSerialization.jsonObject(with: data, options: [.json5Allowed])
        let normalized = try JSONSerialization.data(withJSONObject: object)
        return try decode(normalized)
    }
}
