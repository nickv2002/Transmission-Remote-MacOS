import Foundation

/// The last list seen from each server, so launch can show rows before the server
/// answers. Lives in Caches: losing it costs nothing. Isolated runs keep theirs
/// next to their preferences file.
struct TorrentListCache: Sendable {
    let directory: URL

    static var standard: TorrentListCache? {
        if let override = PreferencesStore.overrideStoreURL {
            return TorrentListCache(directory: override.deletingPathExtension().appendingPathExtension("lists"))
        }
        guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first,
              let id = Bundle.main.bundleIdentifier else { return nil }
        return TorrentListCache(directory: caches.appendingPathComponent("\(id)/Lists", isDirectory: true))
    }

    private struct Saved: Codable {
        /// The Host field and port the list came from; an edited server starts over.
        let endpoint: String
        let torrents: [Torrent]
    }

    private func file(for id: UUID) -> URL { directory.appendingPathComponent("\(id.uuidString).json") }

    func load(for server: ServerConfig) -> [Torrent] {
        guard let data = try? Data(contentsOf: file(for: server.id)),
              let saved = try? JSONDecoder().decode(Saved.self, from: data),
              saved.endpoint == server.connectionKey else { return [] }
        return saved.torrents
    }

    func save(_ torrents: [Torrent], for server: ServerConfig) {
        guard let data = try? JSONEncoder().encode(
            Saved(endpoint: server.connectionKey, torrents: torrents.map(\.savedCopy))) else { return }
        let manager = FileManager.default
        try? manager.createDirectory(at: directory, withIntermediateDirectories: true,
                                     attributes: [.posixPermissions: 0o700])
        try? data.write(to: file(for: server.id), options: .atomic)
    }

    /// Deletes the lists of servers that are no longer configured.
    func prune(keeping servers: [ServerConfig]) {
        let keep = Set(servers.map { file(for: $0.id).lastPathComponent })
        for url in (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        where url.pathExtension == "json" && !keep.contains(url.lastPathComponent) {
            try? FileManager.default.removeItem(at: url)
        }
    }
}

private extension Torrent {
    /// Without tracker URLs, which carry passkeys, or anything that is wrong by the
    /// next launch. No hash either, so nothing can act on a saved row.
    var savedCopy: Torrent {
        var copy = self
        copy.hashString = ""
        copy.trackers = []
        copy.trackerStats = []
        copy.comment = ""
        copy.rateDownload = 0
        copy.rateUpload = 0
        copy.eta = -1
        return copy
    }
}
