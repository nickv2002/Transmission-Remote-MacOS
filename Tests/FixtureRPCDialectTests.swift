import CryptoKit
import XCTest

/// Run only through the pinned loopback fixture. A random RPC path, password,
/// and verified scratch download directory bind mutations to its daemon.
final class FixtureRPCDialectTests: XCTestCase {
    func testReadWriteAndRemovalOnTheNegotiatedProtocol() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let version = environment["RPC_MATRIX_VERSION"] else {
            throw XCTSkip("Run scripts/fixture/run-tests.sh with a versioned daemon path.")
        }
        let password = try XCTUnwrap(environment["RPC_MATRIX_PASSWORD"])
        let path = try XCTUnwrap(environment["RPC_MATRIX_PATH"])
        let directory = try XCTUnwrap(environment["RPC_MATRIX_DOWNLOADS"])
        _ = try XCTUnwrap(UUID(uuidString: password))
        XCTAssertEqual(path, "/rpc-matrix-\(password)/rpc")
        let scratch = URL(fileURLWithPath: directory).resolvingSymlinksInPath()
        let isolated = scratch.lastPathComponent == "downloads" &&
            scratch.deletingLastPathComponent().lastPathComponent == password &&
            scratch.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent
                .hasPrefix("transmission-rpc-matrix.")
        guard isolated, path == "/rpc-matrix-\(password)/rpc" else {
            return XCTFail("The RPC fixture sandbox could not be identified.")
        }

        let server = ServerConfig(name: "RPC matrix", host: "127.0.0.1", port: 19093,
                                  useHTTPS: false, rpcPath: path, username: "fixture", password: password)
        let client = try TransmissionClient(server: server, timeout: 5)
        let expected: TransmissionRPCWire.Dialect = version.hasPrefix("4.1.") ? .modern : .legacy
        try await exercise(client, version: version, expected: expected, downloads: scratch)
        if version == "4.1.4" {
            let legacy = try TransmissionClient(server: server, timeout: 5, negotiatedDialect: .legacy)
            try await exercise(legacy, version: version, expected: .legacy, downloads: scratch)
        }
    }

    private func exercise(_ client: TransmissionClient, version: String,
                          expected: TransmissionRPCWire.Dialect, downloads: URL) async throws {
        let info = try await client.fetchSession()
        let dialect = await client.negotiatedDialect
        XCTAssertEqual(dialect, expected)
        let serverDownloads = try XCTUnwrap(info.downloadDir)
        guard info.version.split(separator: " ").first.map({ String($0) }) == version,
              URL(fileURLWithPath: serverDownloads).resolvingSymlinksInPath().path == downloads.path else {
            return XCTFail("Refusing to modify a daemon outside the pinned fixture.")
        }
        let options = try await client.fetchServerOptions()
        XCTAssertEqual(options.values[.downloadDir], .string(serverDownloads))
        let statistics = try await client.fetchServerStatistics()
        XCTAssertNotNil(statistics.current)
        XCTAssertNotNil(statistics.cumulative)
        let freeBytes = try await client.freeSpace(path: serverDownloads)
        XCTAssertGreaterThan(try XCTUnwrap(freeBytes), 0)
        try await client.setServerOptions([.up: .int(42), .encryption: .string("tolerated")])
        let updatedOptions = try await client.fetchServerOptions()
        XCTAssertEqual(updatedOptions.values[.up], .int(42))
        XCTAssertEqual(updatedOptions.values[.encryption], .string("tolerated"))

        let data = Data(repeating: 7, count: 1024)
        let name = "stage-\(UUID().uuidString).bin"
        try data.write(to: downloads.appendingPathComponent(name))
        let metainfo = makeMetainfo(name: name, data: data)
        let added = try await client.addTorrent(metainfoBase64: metainfo, filename: nil,
                                                downloadDir: serverDownloads, paused: true)
        let duplicate = try await client.addTorrent(metainfoBase64: metainfo, filename: nil,
                                                    downloadDir: serverDownloads, paused: true)
        XCTAssertEqual(added.name, name)
        XCTAssertFalse(added.duplicate)
        XCTAssertTrue(duplicate.duplicate)
        let torrents = try await client.fetchTorrents()
        let torrent = try XCTUnwrap(torrents.first { $0.name == name })
        let hash = torrent.hashString
        let id = torrent.id
        let files = try await client.fetchFiles(hash: hash)
        XCTAssertEqual(files.map(\.name), [name])
        try await client.setFilesWanted(id: id, fileIndices: [0], wanted: false)
        let unwanted = try await client.fetchFiles(id: id)
        XCTAssertEqual(unwanted.first?.wanted, false)
        try await client.setFilesWanted(id: id, fileIndices: [0], wanted: true)
        try await client.setFilePriority(id: id, fileIndices: [0], priority: .high)
        let prioritized = try await client.fetchFiles(id: id)
        XCTAssertEqual(prioritized.first?.priority, .high)
        try await client.setTorrentProperties(hashes: [hash], arguments: [.peerLimit: .int(37)])
        let properties = try await client.fetchTorrentProperties(hashes: [hash])
        XCTAssertEqual(properties.first?.maxConnectedPeers, 37)

        try await client.startNow(ids: [id])
        try await client.stop(ids: [id])
        try await client.queueMove(ids: [id], to: .top)
        try await client.setBandwidthPriority(ids: [id], priority: .high)
        try await client.setLocation(ids: [id], location: serverDownloads, move: false)
        let renamed = "renamed-\(name)"
        try await client.rename(id: id, path: name, name: renamed)
        let renamedFiles = try await client.fetchFiles(hash: hash)
        XCTAssertEqual(renamedFiles.map(\.name), [renamed])
        let samples = try await client.fetchTorrentCompletionSamples()
        XCTAssertTrue(samples.contains { $0.hashString == hash })
        _ = try await client.fetchPeers(hash: hash)

        let label = TorrentLabel("fixture-скорость")
        try await client.setTorrentLabels([label], hashes: [hash])
        let labels = try await client.fetchTorrentLabels(hashes: [hash])
        XCTAssertEqual(labels.first?.labels, [label])
        if version != "3.00" {
            let tracker = "http://127.0.0.1:1/announce"
            try await client.setTorrentProperties(hashes: [hash], arguments: [.trackerList: .string(tracker)])
            let trackers = try await client.fetchTrackers(hash: hash, includeTrackerList: true)
            XCTAssertEqual(TrackerListText.tiers(trackers?.trackerList ?? ""), [[tracker]])
            let group = "matrix-\(UUID().uuidString)"
            try await client.setBandwidthGroup(name: group, changes: [.down: .int(82), .downEnabled: .bool(true)])
            let groups = try await client.fetchBandwidthGroups()
            XCTAssertEqual(groups.first { $0.name == group }?.down, 82)
        }

        let payload = downloads.appendingPathComponent(renamed)
        XCTAssertTrue(FileManager.default.fileExists(atPath: payload.path))
        try await client.remove(hashes: [hash], deleteLocalData: true) {}
        let remaining = try await client.fetchTorrents()
        XCTAssertFalse(remaining.contains { $0.hashString == hash })
        XCTAssertFalse(FileManager.default.fileExists(atPath: payload.path))
    }

    private func makeMetainfo(name: String, data: Data) -> String {
        var result = Data("d4:infod6:lengthi\(data.count)e4:name\(name.utf8.count):\(name)12:piece lengthi16384e6:pieces20:".utf8)
        result.append(contentsOf: Insecure.SHA1.hash(data: data))
        result.append(contentsOf: "ee".utf8)
        return result.base64EncodedString()
    }
}
