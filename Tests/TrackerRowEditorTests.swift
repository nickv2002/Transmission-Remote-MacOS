import Foundation
import Testing

private actor TrackerRowService: TorrentPropertiesService {
    enum BaselineChange: Sendable {
        case none, missingList, lostTorrent, changed(String)
    }

    enum Write: Sendable {
        case store, reject, replaceReadback(String)
    }

    private let rpcVersion: Int
    private let baselineChange: BaselineChange
    private let write: Write
    private let beforePreflight: (@Sendable () async -> Void)?
    private var list: String?
    private(set) var reads: [[String]] = []
    private(set) var writes: [[TorrentProperty: ServerOptionValue]] = []
    private(set) var writeHashes: [[String]] = []

    init(_ list: String?, rpcVersion: Int = 17, baselineChange: BaselineChange = .none,
         write: Write = .store, beforePreflight: (@Sendable () async -> Void)? = nil) {
        self.list = list
        self.rpcVersion = rpcVersion
        self.baselineChange = baselineChange
        self.write = write
        self.beforePreflight = beforePreflight
    }

    func fetchServerOptions() async throws -> ServerOptionsSnapshot {
        ServerOptionsSnapshot(version: "Transmission", values: [:], rpcVersion: rpcVersion)
    }

    func fetchTorrentProperties(hashes: [String]) async throws -> [TorrentProperties] {
        reads.append(hashes)
        if reads.count == 2 {
            await beforePreflight?()
            switch baselineChange {
            case .none: break
            case .missingList: list = nil
            case .lostTorrent: return []
            case .changed(let value): list = value
            }
        }
        return [TorrentProperties(hashString: "torrent", name: "Fixture", trackerList: list)]
    }

    func setTorrentProperties(hashes: [String], arguments: [TorrentProperty: ServerOptionValue]) async throws {
        writeHashes.append(hashes)
        writes.append(arguments)
        switch write {
        case .store:
            if case .string(let text) = arguments[.trackerList] { list = text + "\r\n" }
        case .reject:
            throw ServerOptionsError(message: "RPC rejected the write.")
        case .replaceReadback(let result):
            list = result
        }
    }
}

@MainActor
@Suite("Tracker row editing")
struct TrackerRowEditorTests {
    private let a = "https://z.example/announce?passkey=abc%2Fdef"
    private let b = "udp://a.example:80/announce"
    private let c = "https://c.example/announce"
    private let d = "https://d.example/announce"
    private var list: String { "\(a)\n\(b)\n\n\(c)\n\n\(d)" }

    @Test func addAppendsATierAndWritesOnlyTrackerListByHash() async throws {
        let service = TrackerRowService(list)
        let added = "https://new.example/announce?token=ABC%2fDEF"
        try await TrackerRowEditor.apply(.add(" \(added) "), service: service, hash: "torrent") { true }
        #expect(await service.reads == [["torrent"], ["torrent"], ["torrent"]])
        #expect(await service.writeHashes == [["torrent"]])
        #expect(await service.writes == [[.trackerList: .string("\(list)\n\n\(added)")]])
    }

    @Test func addUsesTheSiblingTierAndAcceptsOnlyTheNewTrackerMovingInsideIt() async throws {
        let sibling = "https://a.example:1443/announce?path=alternate#fragment"
        let service = TrackerRowService(list, write: .replaceReadback("\(sibling)\n\(a)\n\(b)\n\n\(c)\n\n\(d)"))
        try await TrackerRowEditor.apply(.add(sibling), service: service, hash: "torrent") { true }
        #expect(await service.writes == [[.trackerList: .string("\(a)\n\(b)\n\(sibling)\n\n\(c)\n\n\(d)")]])
    }

    @Test func siblingComparisonUsesRawHostCaseAndPathEscapeSpelling() async throws {
        let original = "https://Aa.example/ann%2Founce"
        for url in ["http://aa.example/ann%2Founce", "http://Aa.example/ann%2founce", "http://Aa.example/ann/ounce"] {
            let service = TrackerRowService(original)
            try await TrackerRowEditor.apply(.add(url), service: service, hash: "torrent") { true }
            #expect(await service.writes == [[.trackerList: .string("\(original)\n\n\(url)")]])
        }
        let sibling = "http://Aa.example/ann%2Founce?token=other"
        let service = TrackerRowService(original)
        try await TrackerRowEditor.apply(.add(sibling), service: service, hash: "torrent") { true }
        #expect(await service.writes == [[.trackerList: .string("\(original)\n\(sibling)")]])
    }

    @Test func replacingWithASiblingFromAnotherTierNeverWrites() async {
        let sibling = "udp://c.example:1337/announce?token=other"
        let service = TrackerRowService(list)
        await #expect(throws: TrackerRowEditError.tierConflict) {
            try await TrackerRowEditor.apply(.replace(announce: b, with: sibling), service: service, hash: "torrent") { true }
        }
        #expect(await service.writes.isEmpty)
    }

    @Test func replaceAndRemoveRetainNeighborTiersAndOrder() async throws {
        let service = TrackerRowService(list)
        let replacement = "https://new.example/announce"
        try await TrackerRowEditor.apply(.replace(announce: b, with: replacement), service: service, hash: "torrent") { true }
        try await TrackerRowEditor.apply(.remove(announce: c), service: service, hash: "torrent") { true }
        #expect(await service.writes == [
            [.trackerList: .string("\(a)\n\(replacement)\n\n\(c)\n\n\(d)")],
            [.trackerList: .string("\(a)\n\(replacement)\n\n\(d)")],
        ])
    }

    @Test func deleteLastAndAddToEmptyList() async throws {
        let service = TrackerRowService(a)
        try await TrackerRowEditor.apply(.remove(announce: a), service: service, hash: "torrent") { true }
        try await TrackerRowEditor.apply(.add(b), service: service, hash: "torrent") { true }
        #expect(await service.writes == [[.trackerList: .string("")], [.trackerList: .string(b)]])
    }

    @Test func invalidDuplicateAndStaleRowsDoNotWrite() async throws {
        let service = TrackerRowService(list)
        await #expect(throws: TrackerRowEditError.invalidURL) {
            try await TrackerRowEditor.apply(.add("\(a)\n\(b)"), service: service, hash: "torrent") { true }
        }
        await #expect(throws: TrackerRowEditError.duplicateURL) {
            try await TrackerRowEditor.apply(.replace(announce: a, with: b), service: service, hash: "torrent") { true }
        }
        await #expect(throws: TrackerRowEditError.staleTracker) {
            try await TrackerRowEditor.apply(.remove(announce: "https://gone.example"), service: service, hash: "torrent") { true }
        }
        try await TrackerRowEditor.apply(.replace(announce: b, with: b), service: service, hash: "torrent") { true }
        #expect(await service.writes.isEmpty)
    }

    @Test func rpcVersionAndActualFieldMustBothSupportEditing() async {
        let old = TrackerRowService(list, rpcVersion: 16)
        let missing = TrackerRowService(nil)
        let erased = TrackerRowService(list, baselineChange: .missingList)
        for service in [old, missing, erased] {
            await #expect(throws: TrackerRowEditError.unsupported) {
                try await TrackerRowEditor.apply(.remove(announce: a), service: service, hash: "torrent") { true }
            }
            #expect(await service.writes.isEmpty)
        }
        #expect(await old.reads.isEmpty)
    }

    @Test func remoteChangeOrDisappearingTorrentBlocksWrite() async {
        let conflict = TrackerRowService(list, baselineChange: .changed("\(list)\n\n\(a)"))
        await #expect(throws: TrackerRowEditError.conflict) {
            try await TrackerRowEditor.apply(.remove(announce: c), service: conflict, hash: "torrent") { true }
        }
        let removed = TrackerRowService(list, baselineChange: .lostTorrent)
        await #expect(throws: TrackerRowEditError.staleTracker) {
            try await TrackerRowEditor.apply(.remove(announce: c), service: removed, hash: "torrent") { true }
        }
        #expect(await conflict.writes.isEmpty)
        #expect(await removed.writes.isEmpty)
    }

    @Test func readbackChecksOrderAndWriteErrorsCannotReportSuccess() async {
        let reordered = TrackerRowService(list, write: .replaceReadback("\(b)\n\(a)\n\n\(d)"))
        let rejected = TrackerRowService(list, write: .reject)
        for service in [reordered, rejected] {
            await #expect(throws: TrackerRowEditError.unverified) {
                try await TrackerRowEditor.apply(.remove(announce: c), service: service, hash: "torrent") { true }
            }
            #expect(await service.writes.count == 1)
        }
        #expect(await reordered.reads.count == 3)
        #expect(await rejected.reads.count == 2)
    }

    @Test func replacedURLMayMoveInsideItsTierButUntouchedRowsMustMatch() async throws {
        let replacement = "https://new.example/announce"
        let starting = "\(a)\n\(b)\n\(c)\n\n\(d)"
        let reordered = TrackerRowService(starting, write: .replaceReadback("\(b)\n\(c)\n\(replacement)\n\n\(d)"))
        let action = TrackerRowAction.replace(announce: a, with: replacement)
        try await TrackerRowEditor.apply(action, service: reordered, hash: "torrent") { true }
        #expect(await reordered.writes == [[.trackerList: .string("\(replacement)\n\(b)\n\(c)\n\n\(d)")]])

        let invalidReadbacks = [
            "\(c)\n\(b)\n\(replacement)\n\n\(d)", // untouched rows reordered
            "\(b)\n\(c)\n\n\(d)\n\(replacement)", // replacement moved tiers
            "\(replacement)\n\(b)\n\(replacement)\n\n\(d)", // duplicate and a missing row
            "\(a)\n\(b)\n\(c)\n\n\(d)", // old URL kept
            "\(d)\n\n\(replacement)\n\(b)\n\(c)", // tiers reordered
        ]
        for readback in invalidReadbacks {
            let service = TrackerRowService(starting, write: .replaceReadback(readback))
            await #expect(throws: TrackerRowEditError.unverified) {
                try await TrackerRowEditor.apply(action, service: service, hash: "torrent") { true }
            }
        }
    }

    @Test func propertiesReadbackStillRequiresStrictWithinTierOrdering() async throws {
        let replacement = "https://new.example/announce"
        let daemon = TrackerRowService(list, write: .replaceReadback("\(b)\n\(replacement)\n\n\(c)\n\n\(d)"))
        let session = TorrentPropertiesSession(service: daemon, hashes: ["torrent"])
        try await session.load()
        session.set(.trackerList, text: "\(replacement)\n\(b)\n\n\(c)\n\n\(d)")
        await #expect(throws: ServerOptionsError.self) { try await session.apply() }
        #expect(session.needsReload)
    }

    @Test func retargetDuringPreflightBlocksWrite() async {
        @MainActor final class Target { var isCurrent = true }
        let target = Target()
        let service = TrackerRowService(list, beforePreflight: {
            await MainActor.run { target.isCurrent = false }
        })
        await #expect(throws: TrackerRowEditError.targetChanged) {
            try await TrackerRowEditor.apply(.remove(announce: a), service: service, hash: "torrent") { target.isCurrent }
        }
        #expect(await service.reads.count == 2)
        #expect(await service.writes.isEmpty)
    }

    @Test func decodesReadOnlyAndEditableStatsAndSessionCapability() throws {
        let decoder = JSONDecoder()
        let unsupported = try decoder.decode(SessionInfo.self, from: Data(#"{"version":"3.00","rpc-version":16}"#.utf8))
        let supported = try decoder.decode(SessionInfo.self, from: Data(#"{"version":"4.0.6","rpc-version":17}"#.utf8))
        let missing = try decoder.decode(TorrentTrackersEntry.self, from: Data(#"{"hashString":"torrent","trackerStats":[]}"#.utf8))
        let editable = try decoder.decode(TorrentTrackersEntry.self,
                                         from: Data(#"{"hashString":"torrent","trackerStats":[],"trackerList":""}"#.utf8))
        #expect(!unsupported.supportsTrackerList)
        #expect(supported.supportsTrackerList)
        #expect(missing.trackerList == nil)
        #expect(editable.trackerList == "")
    }
}
