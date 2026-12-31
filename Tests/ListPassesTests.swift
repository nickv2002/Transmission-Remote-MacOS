import AppKit
import Synchronization
import Testing

/// The list loads in three passes (critical fields, the others, everything again),
/// then refreshes ask only for what changed.
@Suite(.serialized) @MainActor struct ListPassesTests {
    /// A daemon with two torrents that answers with just the fields asked for.
    private final class Daemon: Sendable {
        struct State {
            var rows = [1, 2].map(Daemon.row)
            var removed: [Int] = []
            var active: Set<Int> = []
            var log: [String] = []
        }
        let state = Mutex(State())

        static func row(_ id: Int) -> [String: any Sendable] {
            ["id": id, "name": "T\(id)", "status": 0, "percent_done": 1.0, "total_size": 10, "size_when_done": 10,
             "left_until_done": 0, "rate_download": 0, "rate_upload": 0, "eta": -1, "upload_ratio": 0.5,
             "download_dir": "/d", "hash_string": "hash\(id)", "is_finished": true, "error": 2, "error_string": "e\(id)",
             "added_date": 5, "queue_position": id, "bandwidth_priority": 1, "recheck_progress": 0.5]
        }

        func reply(_ body: String) -> StubURLProtocol.Reply {
            let request = (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any] ?? [:]
            let params = request["params"] as? [String: Any] ?? [:]
            guard request["method"] as? String == "torrent_get", let fields = params["fields"] as? [String] else {
                return .init(body: #"{"jsonrpc":"2.0","result":{"version":"4.1.3","rpc_version":18,"download_dir":"/d","size_bytes":1},"id":1}"#, echoRPCID: true)
            }
            return state.withLock { state in
                let recent = params["ids"] as? String == "recently_active"
                state.log.append(recent ? "changes" : !fields.contains("hash_string") ? "critical"
                                 : !fields.contains("name") ? "rest" : "full")
                let rows = state.rows.filter { !recent || state.active.contains($0["id"] as! Int) }
                var result: [String: Any] = ["torrents": [fields] + rows.map { row in fields.map { row[$0] ?? NSNull() } }]
                if recent { result["removed"] = state.removed }
                let data = try! JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": 1, "result": result])
                return .init(body: String(decoding: data, as: UTF8.self), echoRPCID: true)
            }
        }
    }

    private func connect(_ daemon: Daemon, cache: TorrentListCache? = nil, refreshSeconds: Double = 0.05) -> (RefreshController, String) {
        let host = StubURLProtocol.uniqueHost()
        StubURLProtocol.setByRequest(for: host) { daemon.reply($0) }
        return (StubbedRefresh.make(host: host, listCache: cache, refreshSeconds: refreshSeconds), host)
    }

    @Test func threePassesThenChangesOnly() async throws {
        let daemon = Daemon()
        let (refresh, _) = connect(daemon)
        defer { StubbedRefresh.finish(refresh) }
        var lists: [[Torrent]] = []
        refresh.onTorrents = { lists.append($0) }
        refresh.connectEarly()
        refresh.start()
        try await StubbedRefresh.wait { lists.count >= 4 }
        #expect(daemon.state.withLock { Array($0.log.prefix(4)) } == ["critical", "rest", "full", "changes"])
        #expect(lists[0].map(\.name) == ["T1", "T2"] && lists[0].allSatisfy { !$0.isIdentified })
        #expect(lists[1] == lists[2], "the second pass completes the first to what a full list says")
        #expect(lists[1].map(\.hashString) == ["hash1", "hash2"])
        #expect(lists[3] == lists[2], "no changes leaves the list alone")

        daemon.state.withLock {
            $0.rows = [Daemon.row(2).merging(["name": "New name"]) { $1 }, Daemon.row(3)]
            $0.active = [2, 3]
            $0.removed = [1]
        }
        try await StubbedRefresh.wait { lists.last?.map(\.name) == ["New name", "T3"] }
        #expect(daemon.state.withLock { $0.log.filter { $0 == "full" }.count } == 1)

        // After an action, everything is asked for.
        refresh.refreshNow()
        try await StubbedRefresh.wait { daemon.state.withLock { $0.log.filter { $0 == "full" }.count } == 2 }
    }

    /// Every critical field has a non-default value above, so none can be lost silently.
    @Test func theStubCoversEveryCriticalField() {
        #expect(Daemon.row(1).count == Torrent.firstFetchFields.count + 1, "and the hash")
    }

    /// An action during a running poll: that poll's answer may predate it.
    @Test func aRefreshAskedForDuringAPollStillFetchesEverything() async throws {
        let daemon = Daemon()
        let (refresh, _) = connect(daemon)
        defer { StubbedRefresh.finish(refresh) }
        refresh.connectEarly()
        refresh.start()
        try await StubbedRefresh.wait { daemon.state.withLock { $0.log.last } == "changes" }
        var asked = false
        refresh.onFetchingChanged = { if $0, !asked { asked = true; Task { refresh.refreshNow() } } }
        try await StubbedRefresh.wait { daemon.state.withLock { $0.log.filter { $0 == "full" }.count } >= 2 }
    }

    /// A torrent added since the first pass has no critical fields.
    @Test func aTorrentAddedBetweenPassesFetchesEverything() async throws {
        let daemon = Daemon()
        let (refresh, _) = connect(daemon, refreshSeconds: 60)
        defer { StubbedRefresh.finish(refresh) }
        var lists: [[Torrent]] = []
        refresh.onTorrents = {
            if lists.isEmpty { daemon.state.withLock { $0.rows.append(Daemon.row(3)) } }
            lists.append($0)
        }
        refresh.connectEarly()
        refresh.start()
        try await StubbedRefresh.wait { lists.count == 2 }
        #expect(lists[1].map(\.name) == ["T1", "T2", "T3"])
        #expect(daemon.state.withLock { $0.log } == ["critical", "rest", "full"])
    }

    /// A restarted daemon hands out ids afresh, so the passes can't be put together.
    @Test func aRestartBetweenPassesFetchesEverything() async throws {
        let daemon = Daemon()
        let (refresh, host) = connect(daemon, refreshSeconds: 60)
        defer { StubbedRefresh.finish(refresh) }
        let restarted = Mutex(false)
        StubURLProtocol.setByRequest(for: host) { body in
            let isRest = body.contains("hash_string") && !body.contains("\"name\"")
            if isRest, restarted.withLock({ let was = $0; $0 = true; return !was }) {
                daemon.state.withLock { $0.rows = [Daemon.row(2).merging(["id": 1]) { $1 }, Daemon.row(1).merging(["id": 2]) { $1 }] }
                return .init(status: 409, headers: ["X-Transmission-Session-Id": "two"])
            }
            return daemon.reply(body)
        }
        var lists: [[Torrent]] = []
        refresh.onTorrents = { lists.append($0) }
        refresh.connectEarly()
        refresh.start()
        try await StubbedRefresh.wait { lists.count == 2 }
        #expect(lists[1].map(\.name) == ["T2", "T1"])
        #expect(lists[1].map(\.hashString) == ["hash2", "hash1"], "a name never gets another torrent's hash")
    }

    @Test func theSavedListComesBackWithoutSecrets() throws {
        let cache = TorrentListCache(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: cache.directory) }
        var server = ServerConfig(name: "a", host: "a.invalid", port: 9091, useHTTPS: false, rpcPath: "/r")
        let torrent = TorrentFactory.make(["name": "A", "hashString": "secrethash", "rateDownload": 5, "comment": "secretcomment",
                                           "trackers": [["announce": "https://t.invalid/secretkey/announce"]]])
        #expect(cache.load(for: server).isEmpty)
        cache.save([torrent], for: server)
        let row = try #require(cache.load(for: server).first)
        #expect(row.name == "A" && !row.isIdentified && row.rateDownload == 0)
        let file = try #require(FileManager.default.contentsOfDirectory(at: cache.directory, includingPropertiesForKeys: nil).first)
        #expect(!String(decoding: try Data(contentsOf: file), as: UTF8.self).contains("secret"))

        cache.prune(keeping: [server])
        #expect(!cache.load(for: server).isEmpty)
        server.port = 1
        #expect(cache.load(for: server).isEmpty, "saved from another endpoint")
        server.port = 9091
        cache.prune(keeping: [])
        #expect(cache.load(for: server).isEmpty)
    }

    @Test func theSavedListShowsUntilTheServerAnswers() async throws {
        let cache = TorrentListCache(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: cache.directory) }
        let daemon = Daemon()
        let (refresh, host) = connect(daemon, cache: cache, refreshSeconds: 60)
        defer { StubbedRefresh.finish(refresh) }
        cache.save([TorrentFactory.make(["name": "Old"])], for: refresh.activeServerConfig)
        let up = Mutex(false)
        StubURLProtocol.setByRequest(for: host) { body in
            up.withLock { $0 } ? daemon.reply(body) : .init(failure: .cannotConnectToHost)
        }
        var saved: [Torrent] = [], live = 0
        refresh.onSavedTorrents = { saved = $0 }
        refresh.onTorrents = { _ in live += 1 }
        refresh.connectEarly()
        refresh.start()
        try await StubbedRefresh.wait { !saved.isEmpty }
        #expect(saved.map(\.name) == ["Old"] && live == 0)
    }

    @Test func savedRowsCannotBeActedOn() throws {
        let c = MainWindowController(config: .default)
        defer { c.window?.close() }
        c.refresh.onSavedTorrents?([TorrentFactory.make(["id": 1, "name": "Old", "hashString": ""])])
        #expect(c.displayed.map(\.name) == ["Old"] && c.showsSavedList && c.tableView.alphaValue < 1)
        c.tableView.selectAll(nil)
        #expect(c.selectedTorrents.isEmpty && c.torrentAt(row: 0) == nil)

        c.refresh.onTorrents?([TorrentFactory.make(["id": 1, "name": "New", "hashString": ""])])
        #expect(c.displayed.map(\.name) == ["New"] && !c.showsSavedList && c.tableView.alphaValue == 1)
        c.tableView.selectAll(nil)
        #expect(c.selectedTorrents.map(\.name) == ["New"])
    }
}
