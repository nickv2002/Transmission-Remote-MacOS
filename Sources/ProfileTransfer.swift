import Foundation

/// Server profiles as a portable file: reading and writing this app's JSON
/// format, and reading `transgui.ini` from the legacy app. Passwords and proxy
/// headers never leave or enter through here, and every field of an imported
/// file is treated as untrusted.
///
/// Ported from x-plora's pull request #44.
enum ProfileTransfer {
    private static let marker = "transmission-remote-profiles"
    private static let version = 1
    private static let defaultRPCPath = "/transmission/rpc"
    static let maximumFileBytes = 1024 * 1024
    static let maximumProfiles = 500

    enum Failure: LocalizedError, Equatable {
        case unreadable
        case unrecognizedFormat
        case newerVersion
        case noProfiles
        case unexportable(String)
        case preferencesFile

        var errorDescription: String? {
            switch self {
            case .unreadable: return String(localized: "The file could not be read.")
            case .unrecognizedFormat: return String(localized: "Choose a Transmission Remote profiles file or a transgui.ini file.")
            case .newerVersion: return String(localized: "This file was made by a newer version of Transmission Remote.")
            case .noProfiles: return String(localized: "The file contains no server profiles.")
            case .preferencesFile: return String(localized: "That file holds this app’s preferences. Choose another name.")
            case .unexportable(let name): return String(localized: "Check the address of “\(name)” in Settings, then export again.")
            }
        }
    }

    /// Exactly the fields that may be written to or read from a file.
    struct Profile: Codable, Sendable, Equatable {
        var name: String
        var host: String
        var port: Int?
        var useHTTPS: Bool?
        var rpcPath: String?
        var username: String?
        var pathMappings: [PathMapping]?
        var downSpeedPresets: [Int]?
        var upSpeedPresets: [Int]?
    }

    /// One profile of a file, sanitized; `server` is nil when it can't be used.
    struct Entry: Sendable, Decodable {
        let name: String
        let server: ServerConfig?

        init(name: String, profile: Profile?) {
            self.name = safeText(name) ?? ""
            server = profile.flatMap(sanitized).map(ProfileTransfer.server(from:))
        }

        init(from decoder: Decoder) {
            struct Named: Decodable { let name: String }
            self.init(name: (try? Named(from: decoder))?.name ?? "", profile: try? Profile(from: decoder))
        }
    }

    // MARK: - Planning an import

    enum Outcome: Equatable, Sendable {
        case add(ServerConfig)
        case duplicate
        case invalid
    }

    struct Row: Equatable, Sendable {
        let name: String
        let outcome: Outcome

        /// The server this row adds, if it adds one.
        var addition: ServerConfig? {
            if case .add(let server) = outcome { server } else { nil }
        }
    }

    /// What importing `entries` would do. A profile with the same name and
    /// address as a saved one is skipped; another server whose name is taken
    /// gets a numbered name. `reservedNames` are names in use but not saved.
    static func plan(_ entries: [Entry], existing: [ServerConfig], reservedNames: [String] = []) -> [Row] {
        var taken: [String: String] = [:]
        for name in reservedNames { taken[name.lowercased()] = "" }
        for server in existing { taken[server.name.lowercased()] = address(of: server) }
        return entries.map { entry in
            guard var server = entry.server else { return Row(name: entry.name, outcome: .invalid) }
            let base = server.name
            let address = address(of: server)
            var suffix = 2
            while let other = taken[server.name.lowercased()] {
                if other == address { return Row(name: entry.name, outcome: .duplicate) }
                server.name = "\(base) (\(suffix))"
                suffix += 1
            }
            taken[server.name.lowercased()] = address
            return Row(name: entry.name, outcome: .add(server))
        }
    }

    /// Every endpoint a server connects to, so different spellings compare equal.
    private static func address(of server: ServerConfig) -> String {
        var clean = server
        clean.host = sanitizedHosts(server.host) ?? server.host
        clean.rpcPath = sanitizedRPCPath(server.rpcPath) ?? server.rpcPath
        return clean.connectionCandidates.map { candidate in
            var folded = candidate
            folded.host = folded.host.lowercased()
            return folded.connectionKey
        }.joined(separator: ",")
    }

    private static func profile(of server: ServerConfig) -> Profile {
        Profile(name: server.name, host: server.host, port: server.port, useHTTPS: server.useHTTPS,
                rpcPath: server.rpcPath, username: server.username, pathMappings: server.pathMappings,
                downSpeedPresets: server.downSpeedPresets, upSpeedPresets: server.upSpeedPresets)
    }

    private static func server(from profile: Profile) -> ServerConfig {
        ServerConfig(name: profile.name, host: profile.host, port: profile.port ?? 9091,
                     useHTTPS: profile.useHTTPS ?? false, rpcPath: profile.rpcPath ?? defaultRPCPath,
                     username: profile.username, pathMappings: profile.pathMappings ?? [],
                     downSpeedPresets: profile.downSpeedPresets ?? SpeedPresets.defaults,
                     upSpeedPresets: profile.upSpeedPresets ?? SpeedPresets.defaults)
    }

    // MARK: - Files

    private struct File: Codable {
        let format: String
        let version: Int
        let profiles: [Profile]
    }

    static func export(_ servers: [ServerConfig]) throws -> Data {
        let profiles = try servers.map { server in
            guard let clean = sanitized(profile(of: server)) else { throw Failure.unexportable(server.name) }
            return clean
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(File(format: marker, version: version, profiles: profiles))
    }

    static func read(from url: URL) throws -> [Entry] {
        let data: Data
        do {
            guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                throw Failure.unreadable
            }
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            data = try handle.read(upToCount: maximumFileBytes + 1) ?? Data()
        } catch {
            throw Failure.unreadable
        }
        return try decode(data)
    }

    static func decode(_ data: Data) throws -> [Entry] {
        let utf16 = data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF])
        guard data.count <= maximumFileBytes,
              var text = String(data: data, encoding: utf16 ? .utf16 : .utf8) else { throw Failure.unrecognizedFormat }
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        let entries = try text.first(where: { !$0.isWhitespace }) == "{" ? parseJSON(Data(text.utf8)) : parseINI(text)
        guard !entries.isEmpty else { throw Failure.noProfiles }
        guard entries.count <= maximumProfiles else { throw Failure.unrecognizedFormat }
        return entries
    }

    private static func parseJSON(_ data: Data) throws -> [Entry] {
        struct Header: Decodable { let format: String; let version: Int }
        struct Body: Decodable { let profiles: [Entry] }
        let decoder = JSONDecoder()
        guard let header = try? decoder.decode(Header.self, from: data), header.format == marker else {
            throw Failure.unrecognizedFormat
        }
        guard header.version == version else { throw Failure.newerVersion }
        guard let body = try? decoder.decode(Body.self, from: data) else { throw Failure.unrecognizedFormat }
        return body.profiles
    }

    /// The legacy app's settings: `[Hosts]` lists the connections by name, each
    /// configured in `[Connection.<name>]` (or one unnamed `[Connection]`).
    private static func parseINI(_ text: String) throws -> [Entry] {
        var sections: [String: [String: String]] = [:]
        var current = ""
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("["), line.hasSuffix("]") {
                current = line.dropFirst().dropLast().lowercased()
                if sections[current] == nil { sections[current] = [:] }
            } else if !line.hasPrefix(";"), let equals = line.firstIndex(of: "=") {
                let key = line[..<equals].trimmingCharacters(in: .whitespaces).lowercased()
                sections[current]?[key] = line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces)
            }
        }
        let hosts = sections["hosts"]
        let single = sections["connection"]
        guard hosts != nil || single != nil else { throw Failure.unrecognizedFormat }

        let count = min(max(0, hosts?["count"].flatMap { Int($0) } ?? 0), maximumProfiles)
        var seen: Set<String> = []
        var names = (0..<count)
            .compactMap { hosts?["host\($0 + 1)"] }
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
        if names.isEmpty, let host = single?["host"] { names = [host] }

        // The unnamed section describes one connection, so only one name may use it.
        var unclaimed = single
        return names.map { name in
            var fields = sections["connection.\(name.lowercased())"]
            if fields == nil {
                fields = unclaimed
                unclaimed = nil
            }
            return Entry(name: name, profile: fields.flatMap { legacyProfile(named: name, fields: $0) })
        }
    }

    private static func legacyProfile(named name: String, fields: [String: String]) -> Profile? {
        guard let host = fields["host"], let port = fields["port"].map(ServerPort.parse) ?? 9091 else { return nil }
        return Profile(name: name, host: host, port: port, useHTTPS: (fields["usessl"] ?? "0") != "0",
                       rpcPath: fields["rpcpath"], username: fields["username"],
                       pathMappings: PathMapping.parse((fields["pathmap"] ?? "").replacingOccurrences(of: "|", with: "\n")),
                       downSpeedPresets: fields["downspeeds"].map(SpeedPresets.parse),
                       upSpeedPresets: fields["upspeeds"].map(SpeedPresets.parse))
    }

    // MARK: - Sanitizing

    /// The profile with credentials, control characters and unusable values
    /// removed, or nil when it has no usable name or address.
    private static func sanitized(_ profile: Profile) -> Profile? {
        let port = profile.port ?? 9091
        let path = profile.rpcPath?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard let name = safeText(profile.name), ServerPort.validRange.contains(port),
              let host = sanitizedHosts(profile.host),
              let rpcPath = sanitizedRPCPath(path.isEmpty ? defaultRPCPath : path) else { return nil }
        var result = profile
        result.name = name
        result.host = host
        result.port = port
        result.useHTTPS = profile.useHTTPS ?? false
        result.rpcPath = rpcPath
        result.username = profile.username.flatMap(safeText).flatMap { $0.contains(":") ? nil : $0 }
        result.pathMappings = (profile.pathMappings ?? []).compactMap { mapping in
            guard let remote = safeText(mapping.remote), let local = sanitizedLocalPath(mapping.local) else { return nil }
            return PathMapping(remote: remote, local: local)
        }
        result.downSpeedPresets = sanitizedPresets(profile.downSpeedPresets)
        result.upSpeedPresets = sanitizedPresets(profile.upSpeedPresets)
        return result
    }

    /// Trimmed text with nothing that could fake or reorder lines in the preview,
    /// and no URL (which could carry credentials).
    private static func safeText(_ value: String) -> String? {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains("://"), !text.unicodeScalars.contains(where: isUnsafe) else { return nil }
        return text
    }

    private static func isUnsafe(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0..<32, 127...159, 0x2028, 0x2029, 0x202A...0x202E, 0x2066...0x2069: return true
        default: return false
        }
    }

    private static func sanitizedPresets(_ presets: [Int]?) -> [Int] {
        var seen: Set<Int> = []
        return (presets ?? SpeedPresets.defaults).filter { $0 > 0 && seen.insert($0).inserted }
    }

    /// The path without any query or fragment.
    private static func sanitizedRPCPath(_ value: String) -> String? {
        let path = String(value.prefix { $0 != "?" && $0 != "#" })
        guard path.hasPrefix("/"), !path.hasPrefix("//"), !path.contains("://"), !path.contains("\\"),
              !path.unicodeScalars.contains(where: isUnsafe) else { return nil }
        return path
    }

    /// The host list (see `ServerConfig.connectionCandidates`) with user names,
    /// passwords, queries and fragments stripped from each entry.
    private static func sanitizedHosts(_ list: String) -> String? {
        var tokens: [String] = []
        for line in list.split(whereSeparator: \.isNewline) {
            // A query or fragment can contain commas, so it goes before splitting.
            let clean = line.prefix { $0 != "?" && $0 != "#" }
            // A comma before @ may be part of a password: don't split it into hosts.
            guard !(clean.contains(",") && clean.contains("@")) else { return nil }
            tokens += clean.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
        guard !tokens.isEmpty else { return nil }
        var result: [String] = []
        for token in tokens {
            var body = token[...]
            var scheme = ""
            if let delimiter = body.range(of: "://") {
                let name = body[..<delimiter.lowerBound].lowercased()
                guard name == "http" || name == "https" else { return nil }
                scheme = name + "://"
                body = body[delimiter.upperBound...]
            }
            let rawAuthority = body.prefix { $0 != "/" }
            var authority = rawAuthority
            if let userInfo = rawAuthority.lastIndex(of: "@") {
                authority = rawAuthority[rawAuthority.index(after: userInfo)...]
            }
            guard !authority.isEmpty, !authority.hasSuffix(":"), !authority.contains("\\"),
                  !authority.unicodeScalars.contains(where: { $0.value < 33 || isUnsafe($0) }) else { return nil }
            // A bare IPv6 address needs brackets to parse.
            let host = !authority.hasPrefix("[") && authority.filter({ $0 == ":" }).count > 1
                ? "[\(authority)]" : String(authority)
            guard let parts = URLComponents(string: "http://\(host)"), parts.host?.isEmpty == false,
                  parts.user == nil, parts.password == nil,
                  parts.port.map(ServerPort.validRange.contains) ?? true else { return nil }
            var path = ""
            if rawAuthority.endIndex < body.endIndex {
                guard let safe = sanitizedRPCPath(String(body[rawAuthority.endIndex...])) else { return nil }
                path = safe
            }
            result.append(scheme + host + path)
        }
        return result.joined(separator: ", ")
    }

    /// A mapping's Mac side: a plain path, or an `smb://` share without credentials.
    private static func sanitizedLocalPath(_ value: String) -> String? {
        guard value.lowercased().hasPrefix("smb://") else { return safeText(value) }
        guard !value.unicodeScalars.contains(where: isUnsafe),
              var parts = URLComponents(string: value), let host = parts.host, !host.isEmpty,
              !host.contains(where: { $0.isWhitespace || "@/?#\\".contains($0) }),
              !parts.path.contains("://") else { return nil }
        parts.scheme = "smb"
        parts.user = nil
        parts.password = nil
        parts.query = nil
        parts.fragment = nil
        return parts.string
    }
}
