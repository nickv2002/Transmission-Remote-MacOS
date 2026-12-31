import Foundation
import Synchronization
import Testing

/// Launch starts connecting before the UI exists (`RefreshController.connectEarly`).
@Suite @MainActor struct EarlyConnectTests {
    /// Answers any of the launch requests, since the first two race each other.
    nonisolated private static let any = StubURLProtocol.Reply(
        body: #"{"jsonrpc":"2.0","result":{"version":"4.1.3","rpc_version":18,"download_dir":"/d","torrents":[],"path":"/d","size_bytes":42},"id":1}"#,
        echoRPCID: true)
    nonisolated private static let modernRejected = StubURLProtocol.Reply(body: #"{"result":"method name not recognized","arguments":{}}"#)
    nonisolated private static let anyLegacy = StubURLProtocol.Reply(
        body: #"{"result":"success","arguments":{"version":"4.0.6","rpc-version":17,"download-dir":"/d","torrents":[],"path":"/d","size-bytes":42}}"#)

    private func makeRefresh(_ host: String) -> RefreshController {
        let server = ServerConfig(name: host, host: host, port: 9091, useHTTPS: false, rpcPath: "/r")
        return RefreshController(config: AppConfig(servers: [server], refreshSeconds: 60, currentServer: host),
                                 sessionConfiguration: { StubURLProtocol.configuration() })
    }

    private func methods(_ host: String) -> [String] {
        StubURLProtocol.requests(for: host).compactMap {
            ($0.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any])?["method"] as? String
        }
    }

    private func wait(until done: () -> Bool) async throws {
        for _ in 0..<500 where !done() { try await Task.sleep(for: .milliseconds(10)) }
        #expect(done())
    }

    @Test func startTakesOverTheEarlyAttempt() async throws {
        let host = StubURLProtocol.uniqueHost()
        StubURLProtocol.setByRequest(for: host) { _ in Self.any }
        let refresh = makeRefresh(host)
        defer { refresh.stop(); LastGoodHostStore.forget(refresh.activeServerConfig) }
        refresh.connectEarly()
        try await wait { methods(host).count == 2 }
        #expect(methods(host).sorted() == ["session_get", "torrent_get"], "the list is asked for before start()")
        #expect(refresh.state == .idle, "nothing is published before start()")

        var lists = 0
        refresh.onTorrents = { _ in lists += 1 }
        refresh.start()
        try await wait { refresh.freeSpace == 42 }
        try await wait { lists == 2 }
        #expect(refresh.state == .connected(version: "4.1.3"))
        // Refreshing every 60 s, so the second pass came straight after the first.
        #expect(methods(host).sorted() == ["free_space", "session_get", "torrent_get", "torrent_get"])
        let fields = StubURLProtocol.requests(for: host).compactMap { $0.httpBody.map { String(decoding: $0, as: UTF8.self) } }
            .filter { $0.contains("torrent_get") }.map { [$0.contains("hash_string"), $0.contains("\"name\"")] }
        #expect(fields == [[false, true], [true, false]], "the second pass doesn't repeat the first")
    }

    @Test func aChangedServerDropsTheEarlyAttempt() async throws {
        let old = StubURLProtocol.uniqueHost(), new = StubURLProtocol.uniqueHost()
        StubURLProtocol.set([Self.any, Self.any], for: old)
        StubURLProtocol.setByRequest(for: new) { _ in Self.any }
        let refresh = makeRefresh(old)
        defer { refresh.stop(); LastGoodHostStore.forget(refresh.activeServerConfig) }
        refresh.connectEarly()
        var moved = refresh.activeServerConfig
        moved.host = new
        refresh.updateConfig(AppConfig(servers: [moved], refreshSeconds: 60, currentServer: moved.name))
        try await wait { refresh.freeSpace == 42 }
        #expect(refresh.resolvedServer?.host == new)
    }

    /// Transmission before 4.1 rejects the list sent ahead of the handshake.
    @Test func anOlderDaemonIsAskedAgainInItsOwnDialect() async throws {
        let host = StubURLProtocol.uniqueHost()
        StubURLProtocol.setByRequest(for: host) { body in
            body.contains(#""jsonrpc""#) ? Self.modernRejected : Self.anyLegacy
        }
        let refresh = makeRefresh(host)
        defer { refresh.stop(); LastGoodHostStore.forget(refresh.activeServerConfig) }
        var lists = 0
        refresh.onTorrents = { _ in lists += 1 }
        refresh.connectEarly()
        refresh.start()
        try await wait { refresh.freeSpace == 42 }
        try await wait { lists == 2 }
        #expect(refresh.state == .connected(version: "4.0.6"))
        #expect(methods(host).filter { $0 == "torrent-get" }.count == 2, "the slim list, then the rest")
    }

    /// A weak daemon builds the list before it gets to the handshake, which can
    /// then outlast a probe. It answered with its session id, so it's still there.
    @Test func aSlowDaemonIsNotGivenUpOn() async throws {
        let host = StubURLProtocol.uniqueHost()
        let handshakes = Mutex(0)
        StubURLProtocol.setByRequest(for: host) { body in
            guard body.contains("session_get") else { return Self.any }
            return switch handshakes.withLock({ $0 += 1; return $0 }) {
            case 1: StubURLProtocol.Reply(status: 409, headers: ["X-Transmission-Session-Id": "s"])
            case 2: StubURLProtocol.Reply(failure: .timedOut)
            default: Self.any
            }
        }
        let refresh = makeRefresh(host)
        defer { refresh.stop(); LastGoodHostStore.forget(refresh.activeServerConfig) }
        refresh.connectEarly()
        refresh.start()
        try await wait { refresh.freeSpace == 42 }
        #expect(methods(host).sorted() == ["free_space"] + Array(repeating: "session_get", count: 3) + ["torrent_get", "torrent_get"],
                "the list already on its way is kept")
    }

    @Test func aFailedFirstListReconnects() async throws {
        let host = StubURLProtocol.uniqueHost()
        StubURLProtocol.setByRequest(for: host) { body in
            body.contains("session_get") ? Self.any : StubURLProtocol.Reply(status: 599)
        }
        let refresh = makeRefresh(host)
        defer { refresh.stop(); LastGoodHostStore.forget(refresh.activeServerConfig) }
        var fetching = false, finished = false
        refresh.onFetchingChanged = { if fetching, !$0 { finished = true }; fetching = $0 }
        refresh.connectEarly()
        refresh.start()
        try await wait { finished }
        #expect(refresh.activeClient == nil, "a failed poll re-resolves")
        if case .failed = refresh.state {} else { Issue.record("expected .failed, got \(refresh.state)") }
    }
}

private extension LastGoodHostStore {
    /// These servers connect, so the controller remembers their host in the test
    /// runner's own defaults.
    static func forget(_ server: ServerConfig) {
        UserDefaults.standard.removeObject(forKey: key(for: server.id))
    }
}
