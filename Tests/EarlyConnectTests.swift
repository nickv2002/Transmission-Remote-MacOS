import Foundation
import Testing

/// Launch starts connecting before the UI exists (`RefreshController.connectEarly`).
@Suite @MainActor struct EarlyConnectTests {
    private static let session = StubURLProtocol.Reply(
        body: #"{"jsonrpc":"2.0","result":{"version":"4.1.3","rpc_version":18,"download_dir":"/d"},"id":1}"#, echoRPCID: true)
    private static let emptyList = StubURLProtocol.Reply(
        body: #"{"jsonrpc":"2.0","result":{"torrents":[]},"id":1}"#, echoRPCID: true)
    private static let freeSpace = StubURLProtocol.Reply(
        body: #"{"jsonrpc":"2.0","result":{"path":"/d","size_bytes":42},"id":1}"#, echoRPCID: true)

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
        StubURLProtocol.set([Self.session, Self.emptyList, Self.freeSpace], for: host)
        let refresh = makeRefresh(host)
        defer { refresh.stop(); LastGoodHostStore.forget(refresh.activeServerConfig) }
        refresh.connectEarly()
        try await wait { methods(host).count == 2 }
        #expect(methods(host) == ["session_get", "torrent_get"], "the list is asked for before start()")
        #expect(refresh.state == .idle, "nothing is published before start()")

        var lists = 0
        refresh.onTorrents = { _ in lists += 1 }
        refresh.start()
        try await wait { refresh.freeSpace == 42 }
        #expect(lists == 1)
        #expect(refresh.state == .connected(version: "4.1.3"))
        #expect(methods(host) == ["session_get", "torrent_get", "free_space"])
    }

    @Test func aChangedServerDropsTheEarlyAttempt() async throws {
        let old = StubURLProtocol.uniqueHost(), new = StubURLProtocol.uniqueHost()
        StubURLProtocol.set([Self.session, Self.emptyList], for: old)
        StubURLProtocol.set([Self.session, Self.emptyList, Self.freeSpace], for: new)
        let refresh = makeRefresh(old)
        defer { refresh.stop(); LastGoodHostStore.forget(refresh.activeServerConfig) }
        refresh.connectEarly()
        var moved = refresh.activeServerConfig
        moved.host = new
        refresh.updateConfig(AppConfig(servers: [moved], refreshSeconds: 60, currentServer: moved.name))
        try await wait { refresh.freeSpace == 42 }
        #expect(refresh.resolvedServer?.host == new)
    }

    @Test func aFailedFirstListKeepsConnecting() async throws {
        let host = StubURLProtocol.uniqueHost()
        StubURLProtocol.set([Self.session], for: host)   // the list request gets a 599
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
