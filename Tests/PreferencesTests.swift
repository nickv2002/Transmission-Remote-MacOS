import XCTest

final class PreferencesTests: XCTestCase {
    private var tmp: URL!

    override func setUpWithError() throws {
        tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("prefs-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tmp)
    }

    // MARK: - Decoding defaults

    func testServerConfigDefaults() throws {
        let s = try JSONDecoder().decode(ServerConfig.self, from: Data("{}".utf8))
        XCTAssertEqual(s.host, "localhost")
        XCTAssertEqual(s.port, 9091)
        XCTAssertEqual(s.name, "localhost:9091")
        XCTAssertFalse(s.useHTTPS)
        XCTAssertEqual(s.rpcPath, "/transmission/rpc")
        XCTAssertNil(s.username)
        XCTAssertNil(s.password)
        // Backward-compatible: configs predating path mappings decode to empty.
        XCTAssertEqual(s.pathMappings, [])
    }

    func testServerConfigDecodesPathMappings() throws {
        let json = #"""
        {"name":"N","host":"h","pathMappings":[{"remote":"/video","local":"/Volumes/Video"}]}
        """#
        let s = try JSONDecoder().decode(ServerConfig.self, from: Data(json.utf8))
        XCTAssertEqual(s.pathMappings, [PathMapping(remote: "/video", local: "/Volumes/Video")])
    }

    func testPathMappingsSurviveEncodeDecodeRoundTrip() throws {
        let server = ServerConfig(
            name: "N", host: "h", port: 9091, useHTTPS: false,
            rpcPath: "/transmission/rpc",
            pathMappings: [PathMapping(remote: "/video", local: "/Volumes/Video"),
                           PathMapping(remote: "/undupe", local: "/Volumes/undupe")])
        let data = try JSONEncoder().encode(server)
        XCTAssertEqual(try JSONDecoder().decode(ServerConfig.self, from: data), server)
    }

    func testAppConfigFallsBackToLocalhostWhenEmpty() throws {
        let cfg = try JSONDecoder().decode(
            AppConfig.self, from: Data(#"{"servers":[]}"#.utf8))
        XCTAssertEqual(cfg.servers, [.localhost])
        XCTAssertEqual(cfg.refreshSeconds, 4)
    }

    func testAppConfigClampsRefresh() throws {
        let cfg = try JSONDecoder().decode(
            AppConfig.self, from: Data(#"{"refreshSeconds":0}"#.utf8))
        XCTAssertEqual(cfg.refreshSeconds, 1)
    }

    func testAppConfigDefaultsAutoCheckForUpdatesToTrue() throws {
        // Backward-compatible: configs written before this feature have no key.
        let cfg = try JSONDecoder().decode(AppConfig.self, from: Data("{}".utf8))
        XCTAssertTrue(cfg.autoCheckForUpdates)
    }

    func testAppConfigDefaultsRemoveTorrentFileSettings() throws {
        // Backward-compatible: configs written before this feature have no key.
        let cfg = try JSONDecoder().decode(AppConfig.self, from: Data("{}".utf8))
        XCTAssertEqual(cfg.removeTorrentFileMethod, .none)
    }

    func testAppConfigDecodesRemoveTorrentFileSettings() throws {
        let json = #"{"removeTorrentFileMethod":"delete"}"#
        let cfg = try JSONDecoder().decode(AppConfig.self, from: Data(json.utf8))
        XCTAssertEqual(cfg.removeTorrentFileMethod, .delete)
    }

    func testAppConfigDecodesLegacyTwoFieldRemoveTorrentFileSettings() throws {
        // Configs written by the pre-collapse (bool + method) shape: the now-gone
        // key is simply ignored, and the method still decodes.
        let json = #"{"removeTorrentFileAfterAdd":true,"removeTorrentFileMethod":"trash"}"#
        let cfg = try JSONDecoder().decode(AppConfig.self, from: Data(json.utf8))
        XCTAssertEqual(cfg.removeTorrentFileMethod, .trash)
    }

    func testAppConfigDefaultsAddSettings() throws {
        // Backward-compatible: configs written before these keys existed keep
        // the legacy behavior (options sheet on) and leave the clipboard alone.
        let cfg = try JSONDecoder().decode(AppConfig.self, from: Data("{}".utf8))
        XCTAssertTrue(cfg.showAddOptions)
        XCTAssertFalse(cfg.addLinksFromClipboard)
    }

    func testAddSettingsRoundTrip() throws {
        let original = AppConfig(servers: [.localhost], refreshSeconds: 4,
                                 showAddOptions: false, addLinksFromClipboard: true)
        let decoded = try PreferencesStore.decode(PreferencesStore.encode(original))
        XCTAssertEqual(decoded, original)
        XCTAssertFalse(decoded.showAddOptions)
        XCTAssertTrue(decoded.addLinksFromClipboard)
    }

    func testShowPieceMapDefaultsOnAndRoundTrips() throws {
        let cfg = try JSONDecoder().decode(AppConfig.self, from: Data("{}".utf8))
        XCTAssertTrue(cfg.showPieceMap)
        let original = AppConfig(servers: [.localhost], refreshSeconds: 4, showPieceMap: false)
        let decoded = try PreferencesStore.decode(PreferencesStore.encode(original))
        XCTAssertEqual(decoded, original)
        XCTAssertFalse(decoded.showPieceMap)
    }

    func testSmoothTorrentSpeedsDefaultsOffAndRoundTrips() throws {
        let cfg = try JSONDecoder().decode(AppConfig.self, from: Data("{}".utf8))
        XCTAssertFalse(cfg.smoothTorrentSpeeds)
        let original = AppConfig(servers: [.localhost], refreshSeconds: 4, smoothTorrentSpeeds: true)
        let decoded = try PreferencesStore.decode(PreferencesStore.encode(original))
        XCTAssertEqual(decoded, original)
        XCTAssertTrue(decoded.smoothTorrentSpeeds)
        var editor = SettingsEditor(AppConfig.default)
        XCTAssertTrue(editor.setSmoothTorrentSpeeds(true).smoothTorrentSpeeds)
        XCTAssertFalse(editor.isDirty)
    }

    func testNotifyOnDownloadCompletionDefaultsOffAndRoundTrips() throws {
        let cfg = try JSONDecoder().decode(AppConfig.self, from: Data("{}".utf8))
        XCTAssertFalse(cfg.notifyOnDownloadCompletion)
        let original = AppConfig(servers: [.localhost], refreshSeconds: 4, notifyOnDownloadCompletion: true)
        let decoded = try PreferencesStore.decode(PreferencesStore.encode(original))
        XCTAssertEqual(decoded, original)
        XCTAssertTrue(decoded.notifyOnDownloadCompletion)
        var editor = SettingsEditor(AppConfig.default)
        XCTAssertTrue(editor.setNotifyOnDownloadCompletion(true).notifyOnDownloadCompletion)
        XCTAssertFalse(editor.isDirty)
    }

    func testToolbarLayoutDefaultsToDefault() throws {
        // Configs from before the setting, and unknown values, get the default.
        let old = try JSONDecoder().decode(AppConfig.self, from: Data("{}".utf8))
        XCTAssertEqual(old.toolbarLayout, .default)
        let unknown = try JSONDecoder().decode(AppConfig.self, from: Data(#"{"toolbarLayout":"huge"}"#.utf8))
        XCTAssertEqual(unknown.toolbarLayout, .default)
    }

    func testToolbarLayoutRoundTrip() throws {
        let layout = ToolbarLayout(titleBar: .full, showsLabels: false)
        let original = AppConfig(servers: [.localhost], refreshSeconds: 4, toolbarLayout: layout)
        let decoded = try PreferencesStore.decode(PreferencesStore.encode(original))
        XCTAssertEqual(decoded.toolbarLayout, layout)
    }

    func testLegacyCompactToolbarLayoutMeansLabelsOffWithDefaultTitleBar() throws {
        let compact = try JSONDecoder().decode(AppConfig.self, from: Data(#"{"toolbarLayout":"compact"}"#.utf8))
        XCTAssertEqual(compact.toolbarLayout, ToolbarLayout(titleBar: .hidden, showsLabels: false))
        let mixed = try JSONDecoder().decode(
            AppConfig.self, from: Data(#"{"toolbarLayout":"compact","titleBar":"full","toolbarLabels":true}"#.utf8))
        XCTAssertEqual(mixed.toolbarLayout, ToolbarLayout(titleBar: .full, showsLabels: true))
    }

    func testServerLookupAndNames() {
        let cfg = AppConfig(
            servers: [.localhost, ServerConfig(name: "Remote", host: "h", port: 1,
                                               useHTTPS: true, rpcPath: "/x")],
            refreshSeconds: 5, currentServer: "Remote")
        XCTAssertEqual(cfg.serverNames, ["localhost", "Remote"])
        XCTAssertEqual(cfg.server(named: "Remote")?.host, "h")
        XCTAssertNil(cfg.server(named: "nope"))
    }

    // MARK: - Round trip

    func testEncodeDecodeRoundTrip() throws {
        let original = AppConfig(
            servers: [
                ServerConfig(name: "A", host: "a.local", port: 9091,
                             useHTTPS: false, rpcPath: "/transmission/rpc",
                             username: "u", password: "p"),
                ServerConfig(name: "B", host: "b.local", port: 8080,
                             useHTTPS: true, rpcPath: "/rpc"),
            ],
            refreshSeconds: 7, currentServer: "B", autoCheckForUpdates: false)
        let data = try PreferencesStore.encode(original)
        let decoded = try PreferencesStore.decode(data)
        XCTAssertEqual(decoded, original)
        XCTAssertFalse(decoded.autoCheckForUpdates)
    }

    func testRemoveTorrentFileSettingsRoundTrip() throws {
        let original = AppConfig(servers: [.localhost], refreshSeconds: 4,
                                 removeTorrentFileMethod: .delete)
        let decoded = try PreferencesStore.decode(PreferencesStore.encode(original))
        XCTAssertEqual(decoded, original)
        XCTAssertEqual(decoded.removeTorrentFileMethod, .delete)
    }

    func testSaveThenLoad() throws {
        let store = tmp.appendingPathComponent("preferences.json")
        let cfg = AppConfig(servers: [ServerConfig(name: "X", host: "x", port: 1,
                                                   useHTTPS: false, rpcPath: "/r")],
                            refreshSeconds: 3, currentServer: "X")
        try PreferencesStore.save(cfg, to: store)
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.path))
        let loaded = try PreferencesStore.load(storeURL: store, legacyURL: nil)
        XCTAssertEqual(loaded, cfg)
    }

    // MARK: - Migration

    func testMigratesFromLegacyJSONC() throws {
        let legacy = tmp.appendingPathComponent("config.jsonc")
        let jsonc = """
        // Legacy config with comments and a trailing comma
        {
            "servers": [
                { "name": "Home", "host": "10.0.0.2", "port": 9091, "username": "me", "password": "secret" },
            ],
            "currentServer": "Home",
            "refreshSeconds": 6,
        }
        """
        try jsonc.write(to: legacy, atomically: true, encoding: .utf8)

        let store = tmp.appendingPathComponent("preferences.json")
        let cfg = try PreferencesStore.load(storeURL: store, legacyURL: legacy)

        XCTAssertEqual(cfg.servers.count, 1)
        XCTAssertEqual(cfg.servers.first?.name, "Home")
        XCTAssertEqual(cfg.servers.first?.host, "10.0.0.2")
        XCTAssertEqual(cfg.servers.first?.username, "me")
        XCTAssertEqual(cfg.currentServer, "Home")
        XCTAssertEqual(cfg.refreshSeconds, 6)
        // Migration writes the native store so the legacy file isn't read again.
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.path))
    }

    func testSeedsDefaultWhenNothingExists() throws {
        let store = tmp.appendingPathComponent("preferences.json")
        let cfg = try PreferencesStore.load(storeURL: store, legacyURL: nil)
        XCTAssertEqual(cfg, .default)
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.path))
    }

    func testFirstRunIsReportedOnlyWhenNothingExistsAndNothingMigrates() throws {
        let store = tmp.appendingPathComponent("preferences.json")
        XCTAssertTrue(try PreferencesStore.loadReportingFirstRun(storeURL: store, legacyURL: nil).isFirstRun)
        // The seeded store now exists, so the next launch isn't a first run.
        XCTAssertFalse(try PreferencesStore.loadReportingFirstRun(storeURL: store, legacyURL: nil).isFirstRun)

        let migratedStore = tmp.appendingPathComponent("migrated.json")
        let legacy = tmp.appendingPathComponent("config.jsonc")
        try #"{"servers":[{"name":"Legacy","host":"l","port":1}]}"#
            .write(to: legacy, atomically: true, encoding: .utf8)
        XCTAssertFalse(try PreferencesStore.loadReportingFirstRun(storeURL: migratedStore, legacyURL: legacy).isFirstRun)
    }

    func testNativeStoreTakesPrecedenceOverLegacy() throws {
        // When both exist, the native store wins (no re-migration).
        let store = tmp.appendingPathComponent("preferences.json")
        let native = AppConfig(servers: [ServerConfig(name: "Native", host: "n", port: 1,
                                                      useHTTPS: false, rpcPath: "/r")],
                               refreshSeconds: 2, currentServer: "Native")
        try PreferencesStore.save(native, to: store)

        let legacy = tmp.appendingPathComponent("config.jsonc")
        try #"{"servers":[{"name":"Legacy","host":"l","port":1}]}"#
            .write(to: legacy, atomically: true, encoding: .utf8)

        let loaded = try PreferencesStore.load(storeURL: store, legacyURL: legacy)
        XCTAssertEqual(loaded.servers.first?.name, "Native")
    }

    // MARK: - Stable server ids

    func testServerWithoutIDDecodesWithAMintedID() throws {
        let a = try JSONDecoder().decode(ServerConfig.self, from: Data(#"{"name":"A"}"#.utf8))
        let b = try JSONDecoder().decode(ServerConfig.self, from: Data(#"{"name":"A"}"#.utf8))
        XCTAssertNotEqual(a.id, b.id, "each entry without an id gets its own")
    }

    func testServerIDSurvivesRoundTripAndHostCandidates() throws {
        let server = ServerConfig(name: "N", host: "10.0.0.1, n.local", port: 9091,
                                  useHTTPS: false, rpcPath: "/transmission/rpc")
        let decoded = try JSONDecoder().decode(ServerConfig.self, from: JSONEncoder().encode(server))
        XCTAssertEqual(decoded.id, server.id)
        XCTAssertEqual(server.connectionCandidates.map(\.id), [server.id, server.id])
    }

    func testMalformedIDIsReplacedWithoutFailingTheDecode() throws {
        let s = try JSONDecoder().decode(ServerConfig.self, from: Data(#"{"id":"not-a-uuid","name":"N"}"#.utf8))
        XCTAssertEqual(s.name, "N")
    }

    func testDecodesExplicitID() throws {
        let id = UUID()
        let json = #"{"id":"\#(id.uuidString)","name":"N"}"#
        XCTAssertEqual(try JSONDecoder().decode(ServerConfig.self, from: Data(json.utf8)).id, id)
    }

    func testLoadingAStoreWithoutIDsWritesStableIDsBack() throws {
        let store = tmp.appendingPathComponent("preferences.json")
        try #"{"servers":[{"name":"A","host":"a"},{"name":"B","host":"b"}],"refreshSeconds":3}"#
            .write(to: store, atomically: true, encoding: .utf8)
        XCTAssertTrue(PreferencesStore.lacksServerIDs(try Data(contentsOf: store)))

        let first = try PreferencesStore.load(storeURL: store, legacyURL: nil)
        XCTAssertFalse(PreferencesStore.lacksServerIDs(try Data(contentsOf: store)))
        let second = try PreferencesStore.load(storeURL: store, legacyURL: nil)
        XCTAssertEqual(first.servers.map(\.id), second.servers.map(\.id))
        XCTAssertEqual(second.serverNames, ["A", "B"])
        XCTAssertEqual(second.refreshSeconds, 3)
        // Unknown keys (e.g. from a newer version) survive the id migration.
        try #"{"servers":[{"name":"C","futureKey":1}],"futureTop":true}"#.write(to: store, atomically: true, encoding: .utf8)
        _ = try PreferencesStore.load(storeURL: store, legacyURL: nil)
        let raw = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: store)) as? [String: Any])
        XCTAssertEqual(raw["futureTop"] as? Bool, true)
        XCTAssertEqual((raw["servers"] as? [[String: Any]])?.first?["futureKey"] as? Int, 1)
        XCTAssertEqual(second.server(id: first.servers[1].id)?.host, "b")
    }

    func testLoadingAStoreWithIDsDoesNotRewriteIt() throws {
        let store = tmp.appendingPathComponent("preferences.json")
        let config = AppConfig(servers: [ServerConfig(name: "A", host: "a", port: 1,
                                                      useHTTPS: false, rpcPath: "/r")],
                               refreshSeconds: 4)
        try PreferencesStore.save(config, to: store)
        let before = try FileManager.default.attributesOfItem(atPath: store.path)[.modificationDate] as? Date
        Thread.sleep(forTimeInterval: 0.02)
        XCTAssertEqual(try PreferencesStore.load(storeURL: store, legacyURL: nil), config)
        let after = try FileManager.default.attributesOfItem(atPath: store.path)[.modificationDate] as? Date
        XCTAssertEqual(before, after)
    }

    // MARK: - Duplicate server ids

    func testDecodeGivesLaterDuplicateIDsAFreshIDAndKeepsTheFirst() throws {
        let shared = UUID()
        let json = #"{"servers":[{"id":"\#(shared.uuidString)","name":"A","host":"a"},{"id":"\#(shared.uuidString)","name":"B","host":"b"}]}"#
        let config = try JSONDecoder().decode(AppConfig.self, from: Data(json.utf8))
        XCTAssertEqual(config.servers.map(\.host), ["a", "b"])
        XCTAssertEqual(config.servers[0].id, shared)
        XCTAssertNotEqual(config.servers[1].id, shared)
        XCTAssertEqual(Set(config.servers.map(\.id)).count, 2)
        // Each row resolves to its own server.
        XCTAssertEqual(config.server(id: config.servers[1].id)?.host, "b")
        XCTAssertEqual(config.server(id: shared)?.host, "a")
    }

    func testInitGivesLaterDuplicateIDsAFreshIDAndKeepsTheFirst() {
        let shared = UUID()
        let config = AppConfig(servers: [
            ServerConfig(id: shared, name: "A", host: "a", port: 9091, useHTTPS: false, rpcPath: "/rpc"),
            ServerConfig(id: shared, name: "B", host: "b", port: 9091, useHTTPS: false, rpcPath: "/rpc"),
        ], refreshSeconds: 4)
        XCTAssertEqual(config.servers.map(\.id).first, shared)
        XCTAssertEqual(Set(config.servers.map(\.id)).count, 2)
    }

    func testLoadingDuplicateIDsWritesFreshIDsBackSoTheyStayStable() throws {
        let store = tmp.appendingPathComponent("preferences.json")
        let shared = UUID().uuidString
        try #"{"servers":[{"id":"\#(shared)","name":"A","host":"a"},{"id":"\#(shared)","name":"B","host":"b"}],"futureTop":1}"#
            .write(to: store, atomically: true, encoding: .utf8)

        let first = try PreferencesStore.load(storeURL: store, legacyURL: nil)
        XCTAssertNotEqual(first.servers[0].id, first.servers[1].id)
        // The fresh id is persisted, so a second launch sees the same two ids.
        let second = try PreferencesStore.load(storeURL: store, legacyURL: nil)
        XCTAssertEqual(first.servers.map(\.id), second.servers.map(\.id))
        let raw = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: store)) as? [String: Any])
        XCTAssertEqual(raw["futureTop"] as? Int, 1)
        XCTAssertEqual((raw["servers"] as? [[String: Any]])?[0]["id"] as? String, shared)
    }

    func testDistinctIDsAreNotRewrittenOnLoad() throws {
        let store = tmp.appendingPathComponent("preferences.json")
        let config = AppConfig(servers: [ServerConfig(name: "A", host: "a", port: 9091, useHTTPS: false, rpcPath: "/rpc")],
                               refreshSeconds: 4)
        try PreferencesStore.save(config, to: store)
        let before = try Data(contentsOf: store)
        XCTAssertNil(PreferencesStore.addingServerIDs(to: before, from: config))
    }
}
