import Foundation
import Synchronization
import Testing

private actor WatchTestClient: WatchFolderClient {
    struct Call: Sendable {
        let metainfo: Data
        let hash: String
        let directory: String
    }

    private(set) var calls: [Call] = []
    private let rejected: Data?
    private let rejection: TransmissionError
    private let gate: WatchTestGate?

    init(rejected: Data? = nil, rejection: TransmissionError = .rpcError("rejected"), gate: WatchTestGate? = nil) {
        self.rejected = rejected
        self.rejection = rejection
        self.gate = gate
    }

    func addWatchedTorrent(_ metainfo: Data, infoHash: String, downloadDir: String) async throws {
        calls.append(Call(metainfo: metainfo, hash: infoHash, directory: downloadDir))
        if calls.count == 1 { await gate?.hold() }
        if metainfo == rejected { throw rejection }
    }
}

private final class WatchReceiptStatusLog: Sendable {
    private let events = Mutex<[Bool]>([])
    var values: [Bool] { events.withLock { $0 } }
    func record(_ available: Bool) { events.withLock { $0.append(available) } }
}

private actor WatchTestGate {
    private var entered = false
    private var waiting: CheckedContinuation<Void, Never>?
    private var release: CheckedContinuation<Void, Never>?

    func hold() async {
        await withCheckedContinuation { continuation in
            release = continuation
            entered = true
            waiting?.resume()
            waiting = nil
        }
    }

    func waitUntilEntered() async {
        if !entered { await withCheckedContinuation { waiting = $0 } }
    }

    func unblock() {
        release?.resume()
        release = nil
    }
}

private actor WatchTestConnections {
    private let clients: [UUID: WatchTestClient]
    private let gate: WatchTestGate?
    private(set) var requested: [UUID] = []
    var unavailable = false

    init(_ clients: [UUID: WatchTestClient], gate: WatchTestGate? = nil) {
        self.clients = clients
        self.gate = gate
    }

    func connect(_ server: ServerConfig) async throws -> any WatchFolderClient {
        requested.append(server.id)
        if requested.count == 1 { await gate?.hold() }
        guard !unavailable, let client = clients[server.id] else { throw TransmissionError.connectionFailed("offline") }
        return client
    }

    func setUnavailable(_ unavailable: Bool) { self.unavailable = unavailable }
}

private struct WatchFixture {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    let a = ServerConfig(name: "Watch A", host: "a.invalid", port: 9091, useHTTPS: false, rpcPath: "/rpc")
    let b = ServerConfig(name: "Current B", host: "b.invalid", port: 9091, useHTTPS: false, rpcPath: "/rpc")
    var folder: URL { root.appendingPathComponent("Queue", isDirectory: true) }
    var receipts: URL { root.appendingPathComponent("watch-folder-receipts.json") }

    init() throws { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }

    func config(watch id: UUID? = nil, enabled: Bool = true, destination: String = "/srv/Сериал ") -> AppConfig {
        AppConfig(servers: [a, b], refreshSeconds: 60, currentServer: b.name,
                  watchFolder: WatchFolderSettings(enabled: enabled, localFolder: folder.path,
                                                   serverID: id ?? a.id, downloadDir: destination))
    }

    @discardableResult
    func put(_ data: Data, as name: String) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    func remove() { try? FileManager.default.removeItem(at: root) }
}

private func watchMetainfo(name: String) -> Data {
    let info = Data("d6:lengthi1e4:name\(name.utf8.count):\(name)12:piece lengthi16384e6:pieces20:".utf8)
        + Data(repeating: 0, count: 20) + Data("e".utf8)
    return Data("d4:info".utf8) + info + Data("e".utf8)
}

@Suite("Watch Folder processing")
struct WatchFolderTests {
    @Test func preferencesDefaultOffAndRoundTripExactDestinations() throws {
        let decoder = JSONDecoder()
        let legacy = try decoder.decode(AppConfig.self, from: Data("{}".utf8))
        #expect(legacy.watchFolder == .init())
        let fixture = try WatchFixture()
        defer { fixture.remove() }
        let config = fixture.config(destination: #"D:\Remote Folder "#)
        #expect(config.watchFolder.hasValidPaths)
        #expect(try decoder.decode(AppConfig.self, from: JSONEncoder().encode(config)).watchFolder == config.watchFolder)
        #expect(!fixture.config(destination: "relative/folder").watchFolder.hasValidPaths)
    }

    @Test func completeFileMustBeStableAndRegularInsideTheChosenFolder() async throws {
        let fixture = try WatchFixture()
        defer { fixture.remove() }
        let bytes = watchMetainfo(name: "Video.mkv")
        let copying = try fixture.put(Data(bytes.dropLast()), as: "copying.torrent")
        let stable = try fixture.put(bytes, as: "ready.ToRrEnT")
        try FileManager.default.createSymbolicLink(at: fixture.folder.appendingPathComponent("alias.torrent"), withDestinationURL: stable)
        let nested = fixture.folder.appendingPathComponent("nested", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: false)
        try watchMetainfo(name: "Nested").write(to: nested.appendingPathComponent("other.torrent"))
        try fixture.put(watchMetainfo(name: "Not a torrent"), as: "media.txt")

        let client = WatchTestClient()
        let connections = WatchTestConnections([fixture.a.id: client])
        let processor = WatchFolderProcessor(receiptURL: fixture.receipts, pollInterval: nil, connect: connections.connect)
        await processor.update(config: fixture.config(), revision: 1)
        await processor.scanOnce()
        #expect(await client.calls.isEmpty)
        await processor.scanOnce()
        let first = await client.calls
        #expect(first.count == 1)
        #expect(first.first?.metainfo == bytes)
        #expect(first.first?.directory == "/srv/Сериал ")
        #expect(await connections.requested == [fixture.a.id])
        #expect(try Data(contentsOf: copying) == bytes.dropLast())
        #expect(try Data(contentsOf: stable) == bytes)
        let repaired = watchMetainfo(name: "Second.mkv")
        try repaired.write(to: copying)
        await processor.scanOnce()
        #expect(await client.calls.count == 1)
        await processor.scanOnce()
        #expect(await client.calls.count == 2)
    }

    @Test(arguments: [false, true])
    func offlineRetriesAndServerRejectionDoesNotStarveOtherFiles(httpPayloadLimit: Bool) async throws {
        let fixture = try WatchFixture()
        defer { fixture.remove() }
        let rejected = watchMetainfo(name: "Rejected")
        let valid = watchMetainfo(name: "Accepted")
        let badFile = try fixture.put(rejected, as: "a.torrent")
        let goodFile = try fixture.put(valid, as: "z.torrent")
        let client = WatchTestClient(rejected: rejected, rejection: httpPayloadLimit ? .httpError(413) : .rpcError("rejected"))
        let connections = WatchTestConnections([fixture.a.id: client])
        await connections.setUnavailable(true)
        let processor = WatchFolderProcessor(receiptURL: fixture.receipts, pollInterval: nil, connect: connections.connect)
        await processor.update(config: fixture.config(), revision: 1)
        await processor.scanOnce()
        await processor.scanOnce()
        #expect(await client.calls.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: fixture.receipts.path))

        await connections.setUnavailable(false)
        await processor.scanOnce()
        await processor.scanOnce()
        #expect(await client.calls.map(\.metainfo) == [rejected, valid, rejected])
        let records = try JSONDecoder().decode([[String: String]].self, from: Data(contentsOf: fixture.receipts))
        #expect(records.count == 1)
        #expect(try Data(contentsOf: goodFile) == valid)
        #expect(try Data(contentsOf: badFile) == rejected)
    }

    @Test func receiptPersistsAcrossProcessorsAndUsesContentAndProfile() async throws {
        let fixture = try WatchFixture()
        defer { fixture.remove() }
        let bytes = watchMetainfo(name: "Identical")
        let file = try fixture.put(bytes, as: "first.torrent")
        try fixture.put(bytes, as: "copy.torrent")
        let a = WatchTestClient()
        let b = WatchTestClient()
        let connections = WatchTestConnections([fixture.a.id: a, fixture.b.id: b])
        let processor = WatchFolderProcessor(receiptURL: fixture.receipts, pollInterval: nil, connect: connections.connect)
        await processor.update(config: fixture.config(), revision: 1)
        await processor.scanOnce()
        await processor.scanOnce()
        await processor.stop(revision: 2)
        #expect(await a.calls.count == 1)

        let resumed = WatchFolderProcessor(receiptURL: fixture.receipts, pollInterval: nil, connect: connections.connect)
        await resumed.update(config: fixture.config(), revision: 1)
        await resumed.scanOnce()
        await resumed.scanOnce()
        #expect(await a.calls.count == 1)
        await resumed.update(config: fixture.config(watch: fixture.b.id), revision: 2)
        await resumed.scanOnce()
        await resumed.scanOnce()
        #expect(await b.calls.count == 1)
        #expect(try Data(contentsOf: file) == bytes)
        let saved = try JSONDecoder().decode([[String: String]].self, from: Data(contentsOf: fixture.receipts))
        #expect(Set(saved.compactMap { $0["serverID"] }) == Set([fixture.a.id.uuidString, fixture.b.id.uuidString]))
        #expect(saved.allSatisfy { $0["digest"]?.count == 64 })
    }

    @Test func oldConnectCannotSendAfterConfigChangesOrArriveOutOfOrder() async throws {
        let fixture = try WatchFixture()
        defer { fixture.remove() }
        try fixture.put(watchMetainfo(name: "Move while connecting"), as: "file.torrent")
        let gate = WatchTestGate()
        let a = WatchTestClient()
        let b = WatchTestClient()
        let connections = WatchTestConnections([fixture.a.id: a, fixture.b.id: b], gate: gate)
        let processor = WatchFolderProcessor(receiptURL: fixture.receipts, pollInterval: nil, connect: connections.connect)
        await processor.update(config: fixture.config(), revision: 1)
        await processor.scanOnce()
        let scanning = Task { await processor.scanOnce() }
        await gate.waitUntilEntered()
        await processor.update(config: fixture.config(watch: fixture.b.id, destination: "/new "), revision: 3)
        await processor.update(config: fixture.config(), revision: 2)
        await gate.unblock()
        await scanning.value
        #expect(await a.calls.isEmpty)
        await processor.scanOnce()
        await processor.scanOnce()
        #expect(await b.calls.map(\.directory) == ["/new "])
    }

    @Test func replacedDirectoryCannotSendAFileReadFromTheOldRoot() async throws {
        let fixture = try WatchFixture()
        defer { fixture.remove() }
        let old = watchMetainfo(name: "Old source")
        let replacement = watchMetainfo(name: "New source")
        try fixture.put(old, as: "file.torrent")
        let gate = WatchTestGate()
        let client = WatchTestClient()
        let connections = WatchTestConnections([fixture.a.id: client], gate: gate)
        let processor = WatchFolderProcessor(receiptURL: fixture.receipts, pollInterval: nil, connect: connections.connect)
        await processor.update(config: fixture.config(), revision: 1)
        await processor.scanOnce()
        let scanning = Task { await processor.scanOnce() }
        await gate.waitUntilEntered()

        let moved = fixture.root.appendingPathComponent("Moved")
        try FileManager.default.moveItem(at: fixture.folder, to: moved)
        try FileManager.default.createDirectory(at: fixture.folder, withIntermediateDirectories: false)
        try fixture.put(replacement, as: "file.torrent")
        await gate.unblock()
        await scanning.value
        #expect(await client.calls.isEmpty)
        await processor.scanOnce()
        #expect(await client.calls.isEmpty)
        await processor.scanOnce()
        #expect(await client.calls.map(\.metainfo) == [replacement])
        #expect(try Data(contentsOf: moved.appendingPathComponent("file.torrent")) == old)
    }

    @Test func terminalDirectorySymlinkIsRejectedEvenWithTrailingSlashOrDot() async throws {
        let fixture = try WatchFixture()
        defer { fixture.remove() }
        let existing = fixture.root.appendingPathComponent("Existing")
        try FileManager.default.moveItem(at: fixture.folder, to: existing)
        try watchMetainfo(name: "Outside").write(to: existing.appendingPathComponent("file.torrent"))
        try FileManager.default.createSymbolicLink(at: fixture.folder, withDestinationURL: existing)
        let client = WatchTestClient()
        let connections = WatchTestConnections([fixture.a.id: client])
        let processor = WatchFolderProcessor(receiptURL: fixture.receipts, pollInterval: nil, connect: connections.connect)
        for (revision, suffix) in ["", "/", "/."].enumerated() {
            var config = fixture.config()
            config.watchFolder.localFolder += suffix
            await processor.update(config: config, revision: UInt64(revision + 1))
            await processor.scanOnce()
            await processor.scanOnce()
        }
        #expect(await connections.requested.isEmpty)
        #expect(await client.calls.isEmpty)
    }

    @Test func preservesCorruptReceiptAndReportsRecoveryBeforeSending() async throws {
        let fixture = try WatchFixture()
        defer { fixture.remove() }
        let input = watchMetainfo(name: "Wait for history")
        try fixture.put(input, as: "file.torrent")
        let invalidHistory = Data("{invalid".utf8)
        try invalidHistory.write(to: fixture.receipts)
        let client = WatchTestClient()
        let connections = WatchTestConnections([fixture.a.id: client])
        let status = WatchReceiptStatusLog()
        let processor = WatchFolderProcessor(receiptURL: fixture.receipts, pollInterval: nil,
                                             connect: connections.connect, onReceiptAvailabilityChanged: status.record)
        await processor.update(config: fixture.config(), revision: 1)
        await processor.scanOnce()
        await processor.scanOnce()
        #expect(status.values == [false])
        #expect(await connections.requested.isEmpty)
        #expect(try Data(contentsOf: fixture.receipts) == invalidHistory)

        try Data("[]".utf8).write(to: fixture.receipts, options: .atomic)
        await processor.scanOnce()
        #expect(status.values == [false, true])
        #expect(await client.calls.isEmpty)
        await processor.scanOnce()
        #expect(await client.calls.map(\.metainfo) == [input])
    }

    @Test func inFlightAddCanAcknowledgeOnlyItsOriginalProfile() async throws {
        let fixture = try WatchFixture()
        defer { fixture.remove() }
        try fixture.put(watchMetainfo(name: "In flight"), as: "file.torrent")
        let gate = WatchTestGate()
        let a = WatchTestClient(gate: gate)
        let b = WatchTestClient()
        let connections = WatchTestConnections([fixture.a.id: a, fixture.b.id: b])
        let processor = WatchFolderProcessor(receiptURL: fixture.receipts, pollInterval: nil, connect: connections.connect)
        await processor.update(config: fixture.config(), revision: 1)
        await processor.scanOnce()
        let first = Task { await processor.scanOnce() }
        await gate.waitUntilEntered()
        await processor.update(config: fixture.config(watch: fixture.b.id, destination: "/new"), revision: 2)
        await processor.scanOnce()
        await processor.scanOnce()
        #expect(await b.calls.isEmpty)
        await gate.unblock()
        await first.value
        #expect(await a.calls.map(\.directory) == ["/srv/Сериал "])
        let record = try JSONDecoder().decode([[String: String]].self, from: Data(contentsOf: fixture.receipts))
        #expect(record.first?["serverID"] == fixture.a.id.uuidString)
        await processor.scanOnce()
        await processor.scanOnce()
        #expect(await b.calls.map(\.directory) == ["/new"])
    }

    @Test func stoppingWaitsForReceiptAndStartsNoMoreAdds() async throws {
        let fixture = try WatchFixture()
        defer { fixture.remove() }
        try fixture.put(watchMetainfo(name: "First"), as: "a.torrent")
        try fixture.put(watchMetainfo(name: "Still queued"), as: "b.torrent")
        let gate = WatchTestGate()
        let client = WatchTestClient(gate: gate)
        let connections = WatchTestConnections([fixture.a.id: client])
        let processor = WatchFolderProcessor(receiptURL: fixture.receipts, pollInterval: nil, connect: connections.connect)
        await processor.update(config: fixture.config(), revision: 1)
        await processor.scanOnce()
        let first = Task { await processor.scanOnce() }
        await gate.waitUntilEntered()
        let stopping = Task {
            await processor.stop(revision: 2)
            return FileManager.default.fileExists(atPath: fixture.receipts.path)
        }
        let deadline = ContinuousClock.now + .seconds(2)
        while await processor.isWatching, ContinuousClock.now < deadline { await Task.yield() }
        #expect(await processor.isWatching == false)
        #expect(!FileManager.default.fileExists(atPath: fixture.receipts.path))
        await gate.unblock()
        await first.value
        #expect(await stopping.value)
        #expect(await client.calls.count == 1)
    }

    @Test func disabledAndUnavailablePinnedProfilesDoNotReadOrSend() async throws {
        let fixture = try WatchFixture()
        defer { fixture.remove() }
        try fixture.put(watchMetainfo(name: "Still queued"), as: "file.torrent")
        let client = WatchTestClient()
        let connections = WatchTestConnections([fixture.b.id: client])
        let processor = WatchFolderProcessor(receiptURL: fixture.receipts, pollInterval: nil, connect: connections.connect)
        for (revision, config) in [fixture.config(enabled: false), fixture.config(watch: UUID())].enumerated() {
            await processor.update(config: config, revision: UInt64(revision))
            await processor.scanOnce()
            await processor.scanOnce()
        }
        #expect(await connections.requested.isEmpty)
        #expect(await client.calls.isEmpty)
    }

    @Test func validatedMetainfoRejectsTruncationAndNonWhitespaceTrailingData() throws {
        let data = watchMetainfo(name: "A")
        let hash = try TorrentMetainfo.automaticAddInfoHash(data)
        #expect(hash.count == 40)
        #expect(try TorrentMetainfo.automaticAddInfoHash(data + Data("\r\n ".utf8)) == hash)
        for invalid in [Data(data.dropLast()), data + Data("a".utf8), Data("d4:infodee".utf8)] {
            #expect(throws: TorrentMetainfo.ParseError.self) { try TorrentMetainfo.automaticAddInfoHash(invalid) }
        }
    }
}

@Suite("Watch Folder add acknowledgement and wire contract")
struct WatchFolderRPCTests {
    @Test func keepsDaemonStartDefaultAndRejectsMissingWrongOrAmbiguousReplies() async throws {
        let data = watchMetainfo(name: "Video")
        let hash = try TorrentMetainfo.automaticAddInfoHash(data)
        let proof = #"{"id":1,"name":"Video","hashString":"\#(hash)"}"#
        let host = StubURLProtocol.uniqueHost()
        StubURLProtocol.set([
            .init(body: #"{"result":"success","arguments":{"torrent-added":\#(proof)}}"#),
            .init(body: #"{"result":"success","arguments":{"torrent-duplicate":\#(proof)}}"#),
            .init(body: #"{"result":"success","arguments":{}}"#),
            .init(body: #"{"result":"success","arguments":{"torrent-added":{"id":1,"hashString":"wrong"}}}"#),
            .init(body: #"{"result":"success","arguments":{"torrent-added":\#(proof),"torrent-duplicate":\#(proof)}}"#),
        ], for: host)
        let profile = ServerConfig(name: "Watch", host: host, port: 9091, useHTTPS: false, rpcPath: "/rpc")
        let client = try TransmissionClient(server: profile, configuration: StubURLProtocol.configuration(), negotiatedDialect: .legacy)
        let destination = "/srv/Сериал "
        try await client.addWatchedTorrent(data, infoHash: hash, downloadDir: destination)
        try await client.addWatchedTorrent(data, infoHash: hash, downloadDir: destination)
        for _ in 0..<3 {
            await #expect(throws: TransmissionError.self) {
                try await client.addWatchedTorrent(data, infoHash: hash, downloadDir: destination)
            }
        }
        let request = try #require(StubURLProtocol.requests(for: host).first)
        let body: Data
        if let data = request.httpBody {
            body = data
        } else {
            let stream = try #require(request.httpBodyStream)
            stream.open()
            defer { stream.close() }
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                guard count > 0 else { break }
                data.append(contentsOf: buffer.prefix(count))
            }
            body = data
        }
        let decoded = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(decoded["method"] as? String == "torrent-add")
        let arguments = try #require(decoded["arguments"] as? [String: String])
        #expect(arguments == ["download-dir": destination, "metainfo": data.base64EncodedString()])
    }
}
