import Foundation
import Testing

@Suite("Transmission RPC negotiation")
struct TransmissionRPCNegotiationTests {
    private static let challenge = StubURLProtocol.Reply(
        status: 409, headers: ["X-Transmission-Session-Id": "test-session"])
    private static let legacyRejection = StubURLProtocol.Reply(
        body: #"{"result":"method name not recognized","arguments":{}}"#)
    private static let legacySession = StubURLProtocol.Reply(
        body: #"{"result":"success","arguments":{"version":"4.0.6","rpc-version":17}}"#)
    private static let modernSession = modern(#"{"version":"4.1.4","rpc_version_semver":"6.0.1"}"#)

    private static func modern(_ result: String = "{}") -> StubURLProtocol.Reply {
        .init(body: #"{"jsonrpc":"2.0","result":\#(result)}"#, echoRPCID: true)
    }

    private func client(_ replies: [StubURLProtocol.Reply]) throws -> (TransmissionClient, String) {
        let host = StubURLProtocol.uniqueHost()
        StubURLProtocol.set(replies, for: host)
        let server = ServerConfig(name: "Protocol stub", host: host, port: 19091, useHTTPS: false,
                                  rpcPath: "/rpc", username: "fixture", password: "fixture")
        return (try TransmissionClient(server: server, configuration: StubURLProtocol.configuration()), host)
    }

    private func payloads(_ host: String) throws -> [[String: Any]] {
        try StubURLProtocol.requests(for: host).map { request in
            let data = try #require(request.httpBody)
            return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        }
    }

    @Test func modernWorksWithAProxyStrippingTheVersionHeader() async throws {
        let stats = Self.modern(#"{"current_stats":{"downloaded_bytes":9000000000,"files_added":2}}"#)
        let (client, host) = try client([Self.challenge, Self.modernSession, stats, Self.modern()])
        #expect(try await client.fetchSession().version == "4.1.4")
        let statistics = try await client.fetchServerStatistics()
        #expect(statistics.current?.downloadedBytes == 9_000_000_000)
        #expect(statistics.current?.filesAdded == 2)
        try await client.setAltSpeedEnabled(true)

        let sent = try payloads(host)
        try #require(sent.count == 4)
        #expect(sent.compactMap { $0["method"] as? String } == [
            "session_get", "session_get", "session_stats", "session_set",
        ])
        #expect(sent.allSatisfy { $0["jsonrpc"] as? String == "2.0" && $0["arguments"] == nil })
        #expect(sent[0]["id"] as? Int == sent[1]["id"] as? Int)
        #expect(Set(sent.compactMap { $0["id"] as? Int }).count == 3)
        #expect((sent.last?["params"] as? [String: Bool]) == ["alt_speed_enabled": true])
        let requests = StubURLProtocol.requests(for: host)
        #expect(requests[0].value(forHTTPHeaderField: "X-Transmission-Session-Id") == nil)
        #expect(requests.dropFirst().allSatisfy { $0.value(forHTTPHeaderField: "X-Transmission-Session-Id") == "test-session" })
        #expect(requests.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == "Basic Zml4dHVyZTpmaXh0dXJl" })
    }

    @Test func onlyARecognizedRejectionAndValidatedSessionSelectLegacy() async throws {
        let (client, host) = try client([
            Self.challenge, Self.legacyRejection, Self.legacySession, .init(), .init(),
        ])
        #expect(try await client.fetchSession().version == "4.0.6")
        try await client.setAltSpeedEnabled(true)
        try await client.stop(ids: [6])
        let sent = try payloads(host)
        try #require(sent.count == 5)
        #expect(sent.compactMap { $0["method"] as? String } == [
            "session_get", "session_get", "session-get", "session-set", "torrent-stop",
        ])
        #expect(sent.dropFirst(2).allSatisfy { $0["arguments"] != nil && $0["jsonrpc"] == nil && $0["params"] == nil })
        #expect((sent[3]["arguments"] as? [String: Bool]) == ["alt-speed-enabled": true])
    }

    @Test func aLegacyRejectionAloneNeverReleasesAWrite() async throws {
        let (client, host) = try client([Self.legacyRejection, .init()])
        await #expect(throws: TransmissionError.self) { try await client.stop(ids: [6]) }
        #expect(try payloads(host).compactMap { $0["method"] as? String } == ["session_get", "session-get"])
    }

    @Test(arguments: [
        StubURLProtocol.Reply(status: 401),
        .init(status: 403),
        .init(status: 502),
        .init(failure: .timedOut),
        .init(status: 409, headers: ["X-Transmission-Rpc-Version": "6.0.1"]),
        .init(body: "<html>Sign in</html>"),
        .init(body: #"{"result":"method name not recognized","arguments":[]}"#),
        .init(body: #"{"result":"method name not recognized","arguments":{"version":"4.0.6"}}"#),
        .init(body: #"{"jsonrpc":"2.0","id":null,"result":{"version":"4.1.4"}}"#),
        .init(body: #"{"jsonrpc":"2.0","result":{"version":"4.1.4"},"error":{"code":-32601,"message":"Method not found"}}"#,
              echoRPCID: true),
        .init(body: #"{"jsonrpc":"2.0","error":{"code":-32601,"message":"Method not found"}}"#, echoRPCID: true),
        modern(),
    ])
    func failedModernEvidenceDoesNotDowngrade(_ reply: StubURLProtocol.Reply) async throws {
        let (client, host) = try client([reply])
        await #expect(throws: TransmissionError.self) { _ = try await client.fetchSession() }
        #expect(try payloads(host).compactMap { $0["method"] as? String } == ["session_get"])
    }

    @Test func concurrentCallsShareOneSessionProbeAndOtherEndpointsStayIndependent() async throws {
        let modernStats = Self.modern(#"{"current_stats":{"files_added":2}}"#)
        let (modern, modernHost) = try client([Self.modernSession, modernStats, modernStats])
        let legacyStats = StubURLProtocol.Reply(body: #"{"result":"success","arguments":{"current-stats":{"filesAdded":1}}}"#)
        let (legacy, legacyHost) = try client([Self.legacyRejection, Self.legacySession, legacyStats])
        async let first = modern.fetchServerStatistics()
        async let second = modern.fetchServerStatistics()
        async let old = legacy.fetchServerStatistics()
        let counts = try await [first.current?.filesAdded, second.current?.filesAdded, old.current?.filesAdded]
        #expect(counts == [2, 2, 1])
        #expect(try payloads(modernHost).compactMap { $0["method"] as? String } == [
            "session_get", "session_stats", "session_stats",
        ])
        #expect(try payloads(legacyHost).compactMap { $0["method"] as? String } == [
            "session_get", "session-get", "session-stats",
        ])
    }

    @Test func noWriteReplayAfterAnUncertainResponse() async throws {
        let (client, host) = try client([Self.modernSession, .init(failure: .timedOut), Self.legacyRejection])
        await #expect(throws: TransmissionError.self) {
            try await client.remove(hashes: [String(repeating: "a", count: 40)], deleteLocalData: true) {}
        }
        let sent = try payloads(host)
        #expect(sent.compactMap { $0["method"] as? String } == ["session_get", "torrent_remove"])
        let arguments = try #require(sent.last?["params"] as? [String: Any])
        #expect(arguments["ids"] as? [String] == [String(repeating: "a", count: 40)])
        #expect(arguments["delete_local_data"] as? Bool == true)
    }

    @Test func modernRejectionKeepsAnActionableCategoryWithoutEchoingServerText() async throws {
        let error = StubURLProtocol.Reply(
            body: #"{"jsonrpc":"2.0","error":{"code":3,"message":"fixture-private-message","data":{"error_string":"fixture-private-data"}}}"#,
            echoRPCID: true)
        let (client, host) = try client([Self.modernSession, error])
        do {
            try await client.setLocation(ids: [6], location: "relative", move: false)
            Issue.record("Expected the daemon to reject the path")
        } catch TransmissionError.rpcError(let detail) {
            #expect(detail == String(localized: "an absolute path on the server is required"))
            #expect(!detail.contains("fixture-private"))
        }
        #expect(try payloads(host).compactMap { $0["method"] as? String } == [
            "session_get", "torrent_set_location",
        ])
    }

    @Test func unsupportedTrackerListPlaceholderKeepsLegacyPropertiesReadable() throws {
        func properties(_ field: String) throws -> TorrentProperties {
            try JSONDecoder().decode(TorrentProperties.self, from: Data(
                #"{"hashString":"legacy","name":"Legacy","downloadLimit":12,"trackerList":\#(field)}"#.utf8))
        }
        let legacy = try properties("0")
        #expect(legacy.trackerList == nil && legacy.downloadLimit == 12)
        #expect(try properties(#""""#).trackerList == "")
        #expect(throws: DecodingError.self) { try properties("false") }
        #expect(throws: DecodingError.self) { try properties("1") }
    }

    @Test func aModernWrite409RetainsItsIDAndRechecksTargetScope() async throws {
        let versionHint = StubURLProtocol.Reply(status: 409, headers: [
            "X-Transmission-Session-Id": "new-id", "X-Transmission-Rpc-Version": "6.0.1",
        ])
        let rotation = StubURLProtocol.Reply(status: 409, headers: ["X-Transmission-Session-Id": "newer-id"])
        let (client, host) = try client([Self.modernSession, versionHint, Self.modern(), rotation])
        let hash = String(repeating: "c", count: 40)
        try await client.remove(hashes: [hash], deleteLocalData: true) {}
        await #expect(throws: CancellationError.self) {
            try await client.remove(hashes: [hash], deleteLocalData: true) {
                if StubURLProtocol.requests(for: host).count > 3 { throw CancellationError() }
            }
        }
        let sent = try payloads(host)
        try #require(sent.count == 4)
        #expect(sent.compactMap { $0["method"] as? String } == [
            "session_get", "torrent_remove", "torrent_remove", "torrent_remove",
        ])
        #expect(sent[1]["id"] as? Int == sent[2]["id"] as? Int)
        #expect((sent[2]["params"] as? [String: Any])?["ids"] as? [String] == [hash])
    }

    @Test func readAndWriteMappingsPreserveNestedValuesAndUserText() async throws {
        let hash = String(repeating: "b", count: 40)
        let name = "wanted"
        let options = Self.modern(#"{"version":"4.1.4","rpc_version_semver":"6.0.1","cache_size_mib":12,"encryption":"allowed"}"#)
        let files = Self.modern(#"{"torrents":[{"id":7,"hash_string":"\#(hash)","files":[{"name":"\#(name)","length":12,"bytes_completed":4}],"file_stats":[{"wanted":false,"priority":0}]}]}"#)
        let duplicate = Self.modern(#"{"torrent_duplicate":{"id":7,"name":"\#(name)","hash_string":"\#(hash)"}}"#)
        let (client, host) = try client([Self.modernSession, options, Self.modern(), files, duplicate])
        let state = try await client.fetchServerOptions()
        let encryption = try #require(state.values[.encryption])
        #expect(state.values[.cacheSize] == .int(12))
        #expect(encryption == .string("tolerated"))
        let directory = "/Volumes/Файлы/allowed"
        try await client.setServerOptions([.encryption: encryption, .cacheSize: .int(24), .downloadDir: .string(directory)])
        let decoded = try #require(try await client.fetchFiles(hash: hash).first)
        #expect(decoded.name == name && decoded.bytesCompleted == 4 && !decoded.wanted)
        try await client.addWatchedTorrent(Data([1, 2, 3]), infoHash: hash, downloadDir: directory)
        let sent = try payloads(host)
        try #require(sent.count == 5)
        #expect(sent.compactMap { $0["method"] as? String } == [
            "session_get", "session_get", "session_set", "torrent_get", "torrent_add",
        ])
        let settings = try #require(sent[2]["params"] as? [String: Any])
        #expect(settings["encryption"] as? String == "allowed")
        #expect(settings["cache_size_mib"] as? Int == 24)
        #expect(settings["download_dir"] as? String == directory)
        let fetch = try #require(sent[3]["params"] as? [String: Any])
        #expect(fetch["fields"] as? [String] == ["id", "hash_string", "files", "file_stats"])
        let add = try #require(sent[4]["params"] as? [String: Any])
        #expect(add["download_dir"] as? String == directory && add["paused"] == nil)
    }
}
