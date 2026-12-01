import Foundation

enum ProfileTransfer {
    private static let marker = "transmission-remote-profiles"
    private static let version = 1
    static let maximumFileBytes = 4 * 1024 * 1024
    private static let defaultRPCPath = "/transmission/rpc"

    enum Format: Equatable, Sendable { case json, legacyINI }
    enum Status: Equatable, Sendable { case add, rename, duplicate, invalid }

    struct Row: Equatable, Sendable {
        let sourceName: String
        let destinationName: String?
        let address: String?
        let status: Status
    }

    struct Preview: Sendable {
        let rows: [Row]
        let additions: [ServerConfig]
    }

    enum Error: LocalizedError, Equatable {
        case unreadable
        case tooLarge
        case unrecognizedFormat
        case unsupportedVersion(Int)
        case malformed
        case noProfiles
        case invalidExport

        var errorDescription: String? {
            switch self {
            case .unreadable: return String(localized: "The file could not be read. Check access to the file and try again.")
            case .tooLarge: return String(localized: "Choose a profile file no larger than 4 MB.")
            case .unrecognizedFormat: return String(localized: "Choose a Transmission Remote profiles file or a transgui.ini file.")
            case .unsupportedVersion(let version):
                return String(localized: "This profile file uses version \(version). Update Transmission Remote or export the profiles again in a supported format.")
            case .malformed: return String(localized: "The profile file is damaged. Export a new copy and try again.")
            case .noProfiles: return String(localized: "The file contains no connection profiles.")
            case .invalidExport: return String(localized: "Check the server names and connection addresses in Settings before exporting.")
            }
        }
    }

    struct Document: Sendable {
        let format: Format
        fileprivate let entries: [Entry]

        func preview(against existing: [ServerConfig], reservedNames: [String] = []) -> Preview {
            var occupied = Set((existing.map(\.name) + reservedNames).map { $0.lowercased() })
            let explicitNames = Set(entries.compactMap { $0.profile?.name.lowercased() })
            let incoming = entries.map { entry in
                (entry, entry.profile.flatMap { profile in
                    profile.identity.map { NamedIdentity(content: $0, name: profile.name.lowercased()) }
                })
            }
            let intendedNames = Set(incoming.compactMap { $0.1 })
            var profiles = matches(in: existing, for: intendedNames)
            var rows: [Row] = []
            var additions: [ServerConfig] = []
            var nextSuffix: [String: Int] = [:]
            for (entry, intended) in incoming {
                guard let source = entry.profile, let intended else {
                    rows.append(Row(sourceName: entry.name, destinationName: nil, address: nil, status: .invalid))
                    continue
                }
                if let importedName = profiles[intended] {
                    rows.append(Row(sourceName: entry.name, destinationName: importedName, address: source.host, status: .duplicate))
                    continue
                }
                var name = source.name
                let base = intended.name
                if !occupied.insert(base).inserted {
                    var suffix = nextSuffix[base] ?? 2
                    while true {
                        name = "\(source.name) (\(suffix))"
                        suffix += 1
                        let folded = name.lowercased()
                        if !explicitNames.contains(folded), occupied.insert(folded).inserted { break }
                    }
                    nextSuffix[base] = suffix
                }
                profiles[intended] = name
                additions.append(source.server(named: name, importOriginName: source.name))
                rows.append(Row(sourceName: entry.name, destinationName: name, address: source.host,
                                status: name == source.name ? .add : .rename))
            }
            return Preview(rows: rows, additions: additions)
        }

        private func matches(in existing: [ServerConfig], for incoming: Set<NamedIdentity>) -> [NamedIdentity: String] {
            typealias Known = (id: UUID, name: String)
            var exact: [NamedIdentity: Known] = [:]
            var origins: [NamedIdentity: Known] = [:]
            var renamed: [NamedIdentity: Known] = [:]
            for server in existing {
                guard let profile = Profile(server).sanitized, let content = profile.identity else { continue }
                let display = NamedIdentity(content: content, name: profile.name.lowercased())
                let item = (server.id, server.name)
                if let origin = server.profileImportOriginName.flatMap(safeText)?.lowercased(), origin != display.name {
                    let intended = NamedIdentity(content: content, name: origin)
                    if origins[intended] == nil { origins[intended] = item }
                    if renamed[display] == nil { renamed[display] = item }
                } else if exact[display] == nil {
                    exact[display] = item
                }
            }
            // A profile imported under a renamed display can satisfy its original
            // entry or a literal display-name entry, whichever can claim it first.
            var used: Set<UUID> = []
            var matched: [NamedIdentity: String] = [:]
            for candidates in [exact, origins, renamed] {
                for (key, item) in candidates where incoming.contains(key) && matched[key] == nil {
                    if used.insert(item.id).inserted { matched[key] = item.name }
                }
            }
            return matched
        }
    }

    private struct NamedIdentity: Hashable {
        let content: Data
        let name: String
    }

    static func export(_ servers: [ServerConfig]) throws -> Data {
        guard !servers.isEmpty else { throw Error.noProfiles }
        let profiles = try servers.map { server in
            guard let sanitized = Profile(server).sanitized else { throw Error.invalidExport }
            return sanitized
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(ExportFile(format: marker, version: version, profiles: profiles))
        guard data.count <= maximumFileBytes else { throw Error.tooLarge }
        return data
    }

    static func read(from url: URL) throws -> Document {
        let data: Data
        do {
            guard url.isFileURL else { throw Error.unreadable }
            let properties = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard properties.isRegularFile == true else { throw Error.unreadable }
            guard (properties.fileSize ?? 0) <= maximumFileBytes else { throw Error.tooLarge }
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            data = try handle.read(upToCount: maximumFileBytes + 1) ?? Data()
        } catch let error as Error {
            throw error
        } catch {
            throw Error.unreadable
        }
        return try decode(data)
    }

    static func decode(_ data: Data) throws -> Document {
        guard data.count <= maximumFileBytes else { throw Error.tooLarge }
        guard let text = decodeText(data), let first = text.first(where: { !$0.isWhitespace }) else {
            throw Error.unrecognizedFormat
        }
        if first == "{" {
            let bytes = Data(text.utf8)
            let decoder = JSONDecoder()
            guard let header = try? decoder.decode(Header.self, from: bytes) else { throw Error.malformed }
            guard header.format == marker else { throw Error.unrecognizedFormat }
            guard header.version == version else { throw Error.unsupportedVersion(header.version) }
            guard let entries = try? decoder.decode(ImportFile.self, from: bytes).profiles else { throw Error.malformed }
            guard !entries.isEmpty else { throw Error.noProfiles }
            return Document(format: .json, entries: entries)
        }
        return try parseINI(text)
    }

    private struct Header: Decodable {
        let format: String
        let version: Int
    }

    private struct ExportFile: Encodable {
        let format: String
        let version: Int
        let profiles: [Profile]
    }

    private struct ImportFile: Decodable { let profiles: [Entry] }

    fileprivate struct Entry: Decodable, Sendable {
        let name: String
        let profile: Profile?

        init(from decoder: Decoder) {
            let raw = try? Profile(from: decoder)
            let container = try? decoder.container(keyedBy: NameKey.self)
            let name = try? container?.decode(String.self, forKey: .name)
            self.init(name: name ?? "", profile: raw)
        }

        init(name: String, profile: Profile?) {
            self.name = safeText(name) ?? ""
            self.profile = profile?.sanitized
        }

        private enum NameKey: String, CodingKey { case name }
    }

    // Wire types intentionally enumerate the fields that may leave the app.
    fileprivate struct Profile: Codable, Sendable {
        struct Mapping: Codable, Sendable {
            let remote: String
            let local: String
        }

        struct FolderRule: Codable, Sendable {
            let kind: DownloadFolderRule.Kind
            let pattern: String
            let folder: String
        }

        var name: String
        var host: String
        var port: Int?
        var useHTTPS: Bool?
        var rpcPath: String?
        var username: String?
        var pathMappings: [Mapping]?
        var downSpeedPresets: [Int]?
        var upSpeedPresets: [Int]?
        var downloadFolderRules: [FolderRule]?

        init(_ server: ServerConfig) {
            name = server.name
            host = server.host
            port = server.port
            useHTTPS = server.useHTTPS
            rpcPath = server.rpcPath
            username = server.username
            pathMappings = server.pathMappings.map { Mapping(remote: $0.remote, local: $0.local) }
            downSpeedPresets = server.downSpeedPresets
            upSpeedPresets = server.upSpeedPresets
            downloadFolderRules = server.downloadFolderRules.map { FolderRule(kind: $0.kind, pattern: $0.pattern, folder: $0.folder) }
        }

        var sanitized: Profile? {
            let port = port ?? 9091
            let path = rpcPath?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard let name = safeText(name), ServerPort.validRange.contains(port),
                  let host = sanitizedHosts(host), let path = sanitizedRPCPath(path.isEmpty ? defaultRPCPath : path) else {
                return nil
            }
            var result = self
            result.name = name
            result.host = host
            result.port = port
            result.useHTTPS = useHTTPS ?? false
            result.rpcPath = path
            result.username = username.flatMap(safeText).flatMap { $0.contains(":") ? nil : $0 }
            result.pathMappings = (pathMappings ?? []).compactMap { mapping in
                guard RemoteDownloadPath.isAbsolute(mapping.remote), !containsEmbeddedURL(mapping.remote),
                      let local = sanitizedLocalPath(mapping.local) else { return nil }
                return Mapping(remote: mapping.remote, local: local)
            }
            result.downSpeedPresets = sanitizedPresets(downSpeedPresets)
            result.upSpeedPresets = sanitizedPresets(upSpeedPresets)
            result.downloadFolderRules = (downloadFolderRules ?? []).filter { rule in
                !containsEmbeddedURL(rule.folder) &&
                    DownloadFolderRule(kind: rule.kind, pattern: rule.pattern, folder: rule.folder).isValid
            }
            return result
        }

        func server(named name: String, importOriginName: String? = nil) -> ServerConfig {
            ServerConfig(name: name, host: host, port: port ?? 9091, useHTTPS: useHTTPS ?? false,
                         rpcPath: rpcPath ?? defaultRPCPath, username: username,
                         pathMappings: (pathMappings ?? []).map { PathMapping(remote: $0.remote, local: $0.local) },
                         downSpeedPresets: downSpeedPresets ?? SpeedPresets.defaults,
                         upSpeedPresets: upSpeedPresets ?? SpeedPresets.defaults,
                         useCustomHeaders: false, useCloudflareAccess: false,
                         downloadFolderRules: (downloadFolderRules ?? []).map {
                             DownloadFolderRule(kind: $0.kind, pattern: $0.pattern, folder: $0.folder)
                         },
                         profileImportOriginName: importOriginName)
        }

        /// The planner combines portable content with the intended name,
        /// so two distinct named profiles can use the same endpoint/settings.
        var identity: Data? {
            var normalized = self
            normalized.name = ""
            normalized.host = server(named: "").connectionCandidates.map { candidate in
                let host = candidate.host.lowercased()
                let authority = host.contains(":") ? "[\(host)]" : host
                return "\(candidate.useHTTPS ? "https" : "http")://\(authority):\(candidate.port)\(candidate.rpcPath)"
            }.joined(separator: ",")
            normalized.port = nil
            normalized.useHTTPS = nil
            normalized.rpcPath = nil
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            return try? encoder.encode(normalized)
        }
    }

    private static func sanitizedPresets(_ presets: [Int]?) -> [Int] {
        var seen: Set<Int> = []
        return (presets ?? SpeedPresets.defaults).filter { $0 > 0 && seen.insert($0).inserted }
    }

    private static func containsEmbeddedURL(_ text: String) -> Bool { text.contains("://") }

    private static func safeText(_ value: String) -> String? {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.utf8.contains(where: { $0 < 32 || $0 == 127 }),
              !containsEmbeddedURL(text) else { return nil }
        return text
    }

    private static func sanitizedRPCPath(_ value: String) -> String? {
        let path = String(decoding: value.utf8.prefix { $0 != 63 && $0 != 35 }, as: UTF8.self)
        guard path.hasPrefix("/"), !path.hasPrefix("//"), !containsEmbeddedURL(path),
              !path.utf8.contains(where: { $0 < 32 || $0 == 127 || $0 == 92 }) else { return nil }
        return path
    }

    private static func sanitizedHosts(_ list: String) -> String? {
        var tokens: [String] = []
        for line in list.split(whereSeparator: \.isNewline) {
            // A URL query or fragment can contain commas. Its entire suffix
            // must be removed before these become fallback separators.
            let clean = String(decoding: line.utf8.prefix { $0 != 63 && $0 != 35 }, as: UTF8.self)
            // A raw comma before @ may be part of credentials. Require these
            // addresses to be on separate lines rather than exporting a fragment.
            guard !clean.utf8.contains(44) || !clean.utf8.contains(64) else { return nil }
            tokens += clean.split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
        guard !tokens.isEmpty else { return nil }
        var result: [String] = []
        for token in tokens {
            var body = token[...]
            var scheme = ""
            if let delimiter = body.range(of: "://") {
                scheme = body[..<delimiter.lowerBound].lowercased()
                guard scheme == "http" || scheme == "https" else { return nil }
                body = body[delimiter.upperBound...]
            }
            let rawAuthority = body.prefix { $0 != "/" && $0 != "?" && $0 != "#" }
            let authority: Substring
            if let userInfo = rawAuthority.lastIndex(of: "@") {
                authority = rawAuthority[rawAuthority.index(after: userInfo)...]
            } else {
                authority = rawAuthority
            }
            guard !authority.isEmpty, !authority.hasSuffix(":"), !authority.contains("\\"),
                  !authority.utf8.contains(where: { $0 < 33 || $0 == 127 }) else { return nil }
            let rawHost = String(authority)
            let testAuthority = !authority.hasPrefix("[") && authority.filter({ $0 == ":" }).count > 1
                ? "[\(authority)]" : rawHost
            guard let parts = URLComponents(string: "http://\(testAuthority)"), let host = parts.host, !host.isEmpty,
                  parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
                  !host.utf8.contains(where: { [64, 47, 63, 35, 92].contains($0) }), !host.contains(where: \.isWhitespace),
                  parts.port.map(ServerPort.validRange.contains) ?? true else { return nil }
            let suffix = body[rawAuthority.endIndex...]
            let cleanPath: String
            if suffix.first == "/" {
                guard let safe = sanitizedRPCPath(String(suffix)) else { return nil }
                cleanPath = safe
            } else {
                cleanPath = ""
            }
            result.append((scheme.isEmpty ? "" : scheme + "://") + testAuthority + cleanPath)
        }
        return result.joined(separator: ", ")
    }

    private static func sanitizedLocalPath(_ path: String) -> String? {
        guard !path.utf8.contains(0) else { return nil }
        if path.lowercased().hasPrefix("smb://") {
            guard var components = URLComponents(string: path), let host = components.host, !host.isEmpty,
                  !host.contains(where: { $0.isWhitespace || "@/?#\\".contains($0) }),
                  !containsEmbeddedURL(components.path) else { return nil }
            components.scheme = "smb"
            components.user = nil
            components.password = nil
            components.query = nil
            components.fragment = nil
            return components.string
        }
        guard RemoteDownloadPath.isAbsolute(path), !containsEmbeddedURL(path) else { return nil }
        return path
    }

    private static func decodeText(_ data: Data) -> String? {
        if data.starts(with: [0xEF, 0xBB, 0xBF]) { return String(data: data.dropFirst(3), encoding: .utf8) }
        if data.starts(with: [0xFF, 0xFE]) { return String(data: data.dropFirst(2), encoding: .utf16LittleEndian) }
        if data.starts(with: [0xFE, 0xFF]) { return String(data: data.dropFirst(2), encoding: .utf16BigEndian) }
        if !data.contains(0) { return String(data: data, encoding: .utf8) }
        // The ASCII INI syntax identifies UTF-16 byte order even without a BOM.
        let sample = data.prefix(512).enumerated().filter { $0.element == 0 }
        let even = sample.filter { $0.offset.isMultiple(of: 2) }.count
        let odd = sample.count - even
        guard even != odd, data.count.isMultiple(of: 2) else { return nil }
        return String(data: data, encoding: even > odd ? .utf16BigEndian : .utf16LittleEndian)
    }

    private static func parseINI(_ text: String) throws -> Document {
        let connectionKeys: Set<String> = ["host", "port", "usessl", "rpcpath", "username", "pathmap", "downspeeds", "upspeeds"]
        var current = ""
        var sections: [String: [String: String]] = [:]
        var namedConnections: [String] = []
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix(";"), !line.hasPrefix("#") else { continue }
            if line.hasPrefix("[") {
                current = ""
                guard line.hasSuffix("]") else { continue }
                let name = String(line.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
                current = name.lowercased()
                if current == "hosts" || current == "connection" || current.hasPrefix("connection.") {
                    if sections[current] == nil, current.hasPrefix("connection."), name.count > "connection.".count {
                        namedConnections.append(String(name.dropFirst("connection.".count)))
                    }
                    if sections[current] == nil { sections[current] = [:] }
                }
                continue
            }
            guard sections[current] != nil, let equals = line.firstIndex(of: "=") else { continue }
            let key = line[..<equals].trimmingCharacters(in: .whitespaces).lowercased()
            let recognized = current == "hosts"
                ? (key == "count" || hostIndex(key) != nil)
                : connectionKeys.contains(key)
            if recognized, sections[current]?[key] == nil {
                sections[current]?[key] = line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces)
            }
        }
        guard !sections.isEmpty else { throw Error.unrecognizedFormat }
        let hosts = sections["hosts"] ?? [:]
        let declaredCount: Int?
        if let value = hosts["count"] {
            guard let count = Int(value), count >= 0 else { throw Error.malformed }
            declaredCount = count
        } else {
            declaredCount = nil
        }
        let listed = hosts.compactMap { key, value -> (index: Int, name: String)? in
            guard let index = hostIndex(key), index <= (declaredCount ?? Int.max), !value.isEmpty else { return nil }
            return (index, value)
        }.sorted { $0.index < $1.index }.map(\.name)
        let names: [String]
        if declaredCount != nil || !listed.isEmpty {
            names = listed
        } else if !namedConnections.isEmpty {
            names = namedConnections
        } else if let old = sections["connection"] {
            names = [safeText(old["host"] ?? "") ?? "Imported Server"]
        } else {
            names = []
        }
        var seenNames: Set<String> = []
        let uniqueNames = names.filter { seenNames.insert($0.lowercased()).inserted }
        guard !uniqueNames.isEmpty else { throw Error.noProfiles }
        var legacyConnection = sections["connection"]
        return Document(format: .legacyINI, entries: uniqueNames.map { name in
            let fields: [String: String]
            if let named = sections["connection.\(name.lowercased())"] {
                fields = named
            } else {
                fields = legacyConnection ?? [:]
                // An unqualified section represents one old connection. Do
                // not copy all its mappings into every missing named profile.
                legacyConnection = nil
            }
            return Entry(name: name, profile: legacyProfile(named: name, fields: fields))
        })
    }

    private static func hostIndex(_ key: String) -> Int? {
        guard key.hasPrefix("host"), let value = Int(key.dropFirst(4)), value > 0, key == "host\(value)" else { return nil }
        return value
    }

    private static func legacyProfile(named name: String, fields: [String: String]) -> Profile? {
        guard let host = fields["host"], !host.isEmpty else { return nil }
        let port = fields["port"].map { ServerPort.parse($0) } ?? 9091
        guard let port else { return nil }
        let useHTTPS: Bool
        switch fields["usessl"]?.lowercased() {
        case "1", "true", "yes", "on": useHTTPS = true
        case nil, "", "0", "false", "no", "off": useHTTPS = false
        default: return nil
        }
        let mappings = PathMapping.parse((fields["pathmap"] ?? "").replacingOccurrences(of: "|", with: "\n"))
        return Profile(ServerConfig(name: name, host: host, port: port, useHTTPS: useHTTPS,
                                    rpcPath: fields["rpcpath"] ?? defaultRPCPath, username: fields["username"],
                                    pathMappings: mappings,
                                    downSpeedPresets: fields["downspeeds"].map(SpeedPresets.parse) ?? SpeedPresets.defaults,
                                    upSpeedPresets: fields["upspeeds"].map(SpeedPresets.parse) ?? SpeedPresets.defaults))
    }
}
