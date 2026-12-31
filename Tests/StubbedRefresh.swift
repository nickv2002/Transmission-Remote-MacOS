import Foundation
import Testing

/// Helpers for driving a `RefreshController` against `StubURLProtocol`.
@MainActor enum StubbedRefresh {
    static func make(host: String, listCache: TorrentListCache? = nil, refreshSeconds: Double = 60) -> RefreshController {
        let server = ServerConfig(name: host, host: host, port: 9091, useHTTPS: false, rpcPath: "/r")
        return RefreshController(config: AppConfig(servers: [server], refreshSeconds: refreshSeconds, currentServer: host),
                                 listCache: listCache, sessionConfiguration: { StubURLProtocol.configuration() })
    }

    /// Stops it and forgets its host, which a connection leaves in the test runner's
    /// own defaults.
    static func finish(_ refresh: RefreshController) {
        refresh.stop()
        UserDefaults.standard.removeObject(forKey: LastGoodHostStore.key(for: refresh.activeServerConfig.id))
    }

    static func wait(until done: () -> Bool) async throws {
        for _ in 0..<500 where !done() { try await Task.sleep(for: .milliseconds(10)) }
        #expect(done())
    }
}
