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
        let freeSpace = Self.modern(#"{"path":"/tmp","size_bytes":9000000000}"#)
        let (client, host) = try client([Self.challenge, Self.modernSession, freeSpace, Self.modern()])
        #expect(try await client.fetchSession().version == "4.1.4")
        #expect(try await client.freeSpace(path: "/tmp") == 9_000_000_000)
        try await client.setAltSpeedEnabled(true)

        let sent = try payloads(host)
        try #require(sent.count == 4)
        #expect(sent.compactMap { $0["method"] as? String } == [
            "session_get", "session_get", "free_space", "session_set",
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

    @Test func serverStatisticsDecodeInBothDialects() async throws {
        let modernStats = Self.modern(#"{"current_stats":{"downloaded_bytes":9000000000,"uploaded_bytes":5,"files_added":2,"seconds_active":60},"cumulative_stats":{"files_added":7}}"#)
        let (modern, modernHost) = try client([Self.modernSession, modernStats])
        let legacyStats = StubURLProtocol.Reply(body: #"{"result":"success","arguments":{"current-stats":{"filesAdded":1,"secondsActive":3}}}"#)
        let (legacy, legacyHost) = try client([Self.legacyRejection, Self.legacySession, legacyStats])

        let new = try await modern.fetchServerStatistics()
        #expect(new.current == .init(downloadedBytes: 9_000_000_000, uploadedBytes: 5, filesAdded: 2, secondsActive: 60))
        // A counter or period the daemon leaves out stays nil (shown as "—").
        #expect(new.cumulative == .init(downloadedBytes: nil, uploadedBytes: nil, filesAdded: 7, secondsActive: nil))
        let old = try await legacy.fetchServerStatistics()
        #expect(old.current?.filesAdded == 1)
        #expect(old.current?.secondsActive == 3)
        #expect(old.cumulative == nil)

        #expect(try payloads(modernHost).compactMap { $0["method"] as? String } == ["session_get", "session_stats"])
        #expect(try payloads(legacyHost).compactMap { $0["method"] as? String } == ["session_get", "session-get", "session-stats"])
    }

    @Test func peersAreFetchedByHashAndOnlyThatTorrentsAreKept() async throws {
        let modernPeers = Self.modern(#"{"torrents":[{"hash_string":"bbb","peers":[{"address":"10.0.0.9","port":9}]},{"hash_string":"AAA","peers":[{"address":"10.0.0.1","port":1}]}]}"#)
        let (modern, modernHost) = try client([Self.modernSession, modernPeers])
        let legacyPeers = StubURLProtocol.Reply(body: #"{"result":"success","arguments":{"torrents":[{"hashString":"bbb","peers":[{"address":"10.0.0.9","port":9}]}]}}"#)
        let (legacy, legacyHost) = try client([Self.legacyRejection, Self.legacySession, legacyPeers])

        #expect(try await modern.fetchPeers(hash: "aaa").map(\.id) == ["10.0.0.1:1"])
        #expect(try await legacy.fetchPeers(hash: "aaa").isEmpty)

        let sentModern = try #require(try payloads(modernHost).last?["params"] as? [String: Any])
        #expect(sentModern["ids"] as? [String] == ["aaa"])
        #expect(sentModern["fields"] as? [String] == ["hash_string", "peers"])
        let sentLegacy = try #require(try payloads(legacyHost).last?["arguments"] as? [String: Any])
        #expect(sentLegacy["ids"] as? [String] == ["aaa"])
        #expect(sentLegacy["fields"] as? [String] == ["hashString", "peers"])
    }

    @Test func concurrentCallsShareOneSessionProbeAndOtherEndpointsStayIndependent() async throws {
        let modernSpace = Self.modern(#"{"path":"/tmp","size_bytes":2}"#)
        let (modern, modernHost) = try client([Self.modernSession, modernSpace, modernSpace])
        let legacySpace = StubURLProtocol.Reply(body: #"{"result":"success","arguments":{"path":"/tmp","size-bytes":1}}"#)
        let (legacy, legacyHost) = try client([Self.legacyRejection, Self.legacySession, legacySpace])
        async let first = modern.freeSpace(path: "/tmp")
        async let second = modern.freeSpace(path: "/tmp")
        async let old = legacy.freeSpace(path: "/tmp")
        let sizes = try await [first, second, old]
        #expect(sizes == [2, 2, 1])
        #expect(try payloads(modernHost).compactMap { $0["method"] as? String } == [
            "session_get", "free_space", "free_space",
        ])
        #expect(try payloads(legacyHost).compactMap { $0["method"] as? String } == [
            "session_get", "session-get", "free-space",
        ])
    }

    @Test func noWriteReplayAfterAnUncertainResponse() async throws {
        let (client, host) = try client([Self.modernSession, .init(failure: .timedOut), Self.legacyRejection])
        await #expect(throws: TransmissionError.self) {
            try await client.remove(ids: [6], deleteLocalData: true)
        }
        let sent = try payloads(host)
        #expect(sent.compactMap { $0["method"] as? String } == ["session_get", "torrent_remove"])
        let arguments = try #require(sent.last?["params"] as? [String: Any])
        #expect(arguments["ids"] as? [Int] == [6])
        #expect(arguments["delete_local_data"] as? Bool == true)
    }

    @Test func removalByHashSendsHashesAndNeverAnEmptyList() async throws {
        let (client, host) = try client([Self.modernSession, Self.modern()])
        try await client.remove(hashes: [], deleteLocalData: true)
        try await client.remove(hashes: ["abc"], deleteLocalData: false)
        let sent = try payloads(host)
        #expect(sent.compactMap { $0["method"] as? String } == ["session_get", "torrent_remove"])
        let arguments = try #require(sent.last?["params"] as? [String: Any])
        #expect(arguments["ids"] as? [String] == ["abc"])
        #expect(arguments["delete_local_data"] as? Bool == false)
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

    @Test func aModernWrite409RetainsItsIDAndParameters() async throws {
        let versionHint = StubURLProtocol.Reply(status: 409, headers: [
            "X-Transmission-Session-Id": "new-id", "X-Transmission-Rpc-Version": "6.0.1",
        ])
        let (client, host) = try client([Self.modernSession, versionHint, Self.modern()])
        try await client.remove(ids: [6], deleteLocalData: true)
        let sent = try payloads(host)
        try #require(sent.count == 3)
        #expect(sent.compactMap { $0["method"] as? String } == [
            "session_get", "torrent_remove", "torrent_remove",
        ])
        #expect(sent[1]["id"] as? Int == sent[2]["id"] as? Int)
        let params = try #require(sent[2]["params"] as? [String: Any])
        #expect(params["ids"] as? [Int] == [6])
        #expect(params["delete_local_data"] as? Bool == true)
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
        let decoded = try #require(try await client.fetchFiles(id: 7).first)
        #expect(decoded.name == name && decoded.bytesCompleted == 4 && !decoded.wanted)
        let result = try await client.addTorrent(metainfoBase64: Data([1, 2, 3]).base64EncodedString(),
                                                 filename: nil, downloadDir: directory, paused: true)
        #expect(result.duplicate && result.name == name)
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
        #expect(fetch["fields"] as? [String] == ["id", "files", "file_stats"])
        let add = try #require(sent[4]["params"] as? [String: Any])
        #expect(add["download_dir"] as? String == directory && add["paused"] as? Bool == true)
    }

    /// The list is decoded in one pass with its own field spelling, so every
    /// requested field has to survive it.
    @Test func aModernTorrentListDecodesLikeTheLegacyOne() throws {
        // Index 4 keeps every value away from the decoder's defaults.
        let row = TorrentRowFixture.legacy(4)
        #expect(Set(row.keys) == Set(Torrent.requestedFields))
        let legacy = try TorrentRowFixture.decode(TorrentRowFixture.response([row], dialect: .legacy), dialect: .legacy)
        let modern = try TorrentRowFixture.decode(TorrentRowFixture.response([row], dialect: .modern), dialect: .modern)
        #expect(modern == legacy)
        #expect(modern.first?.trackerStats.first?.seederCount == 12)
        // The general path would rescue a broken single pass, only slower.
        #expect(TransmissionRPCWire.decodeInOnePass(
            TorrentListArguments.self, from: try TorrentRowFixture.response([row], dialect: .modern),
            id: TorrentRowFixture.requestID) != nil)
    }

    /// The poll asks for the table format, which has to read like objects do, in
    /// whatever column order the daemon answers.
    @Test(arguments: [TransmissionRPCWire.Dialect.legacy, .modern])
    func aTableDecodesLikeObjects(_ dialect: TransmissionRPCWire.Dialect) throws {
        let rows = [4, 5].map(TorrentRowFixture.legacy)
        let expected = try TorrentRowFixture.decode(TorrentRowFixture.response(rows, dialect: dialect), dialect: dialect)
        let ordered = Torrent.inDecodeOrder(Torrent.requestedFields)
        #expect(Set(ordered) == Set(Torrent.requestedFields))
        for columns in [ordered, ordered.reversed()] {
            let table = try TorrentRowFixture.table(rows, columns: columns, dialect: dialect)
            #expect(try TorrentRowFixture.decode(table, dialect: dialect) == expected)
        }
        let slim = Torrent.inDecodeOrder(Torrent.firstFetchFields)
        let first = try TorrentRowFixture.decode(TorrentRowFixture.table(rows, columns: slim, dialect: dialect), dialect: dialect)
        #expect(first.map(\.id) == expected.map(\.id) && first.allSatisfy { !$0.isIdentified })
        #expect(first.allSatisfy { $0.trackers.isEmpty && $0.seedRatioModeRaw == nil })
        #expect(try TorrentRowFixture.decode(TorrentRowFixture.table([], columns: slim, dialect: dialect), dialect: dialect).isEmpty)
        #expect(throws: TransmissionError.self) {
            try TorrentRowFixture.decode(TorrentRowFixture.table(rows, columns: ["id"], dialect: dialect), dialect: dialect)
        }
    }

    @Test func listsAreAskedForAsATable() async throws {
        let table = Self.modern(#"{"torrents":[["name","status","size_when_done","left_until_done","hash_string"],["a",6,5,0,"abc"]]}"#)
        let (client, host) = try client([Self.modernSession, table])
        let sample = try #require(try await client.fetchTorrentCompletionSamples().first)
        #expect(sample.hashString == "abc" && sample.sizeWhenDone == 5 && sample.downloadedEver == nil)
        let sent = try #require(try payloads(host).last?["params"] as? [String: Any])
        #expect(sent["format"] as? String == "table")
    }

    @Test(arguments: [
        #"{"jsonrpc":"2.0","id":8,"result":{"torrents":[]}}"#,
        #"{"jsonrpc":"2.0","id":true,"result":{"torrents":[]}}"#,
        #"{"jsonrpc":"1.0","id":7,"result":{"torrents":[]}}"#,
        #"{"id":7,"result":{"torrents":[]}}"#,
        #"{"jsonrpc":"2.0","id":7,"result":{"torrents":[]},"error":{"code":1,"message":"no"}}"#,
        #"{"jsonrpc":"2.0","id":7,"result":{"torrents":[]},"error":null}"#,
        #"{"jsonrpc":"2.0","id":7,"result":{}}"#,
    ])
    func aBadTorrentListReplyIsRejected(_ body: String) {
        #expect(throws: TransmissionError.self) { try TorrentRowFixture.decode(Data(body.utf8), dialect: .modern) }
    }

    @Test func aTorrentListErrorKeepsItsCategoryWithoutEchoingServerText() {
        let body = #"{"jsonrpc":"2.0","id":7,"error":{"code":3,"message":"fixture-private-message"}}"#
        do {
            _ = try TorrentRowFixture.decode(Data(body.utf8), dialect: .modern)
            Issue.record("Expected the daemon's error")
        } catch TransmissionError.rpcError(let detail) {
            #expect(detail == "an absolute path on the server is required")
        } catch {
            Issue.record("Unexpected \(error)")
        }
    }
}
