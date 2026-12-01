import Foundation
import Testing

private actor LabelServiceFixture: TorrentLabelService {
    enum WriteMode: Sendable {
        case store, failBefore(String), failAfter(String), replace([TorrentLabel])
    }

    struct Write: Equatable {
        var hashes: [String]
        var labels: [TorrentLabel]
    }

    let rpcVersion: Int?
    var entries: [TorrentLabelEntry]
    var writeMode: WriteMode
    let remoteEdits: [Int: (hash: String, labels: [String])]
    let onRead: (@Sendable () async -> Void)?
    let onWrite: (@Sendable () async -> Void)?
    private(set) var sessionReads = 0
    private(set) var reads: [[String]] = []
    private(set) var writes: [Write] = []

    init(_ values: [String: [String]], rpcVersion: Int? = 16, missingLabels: [String] = [],
         writeMode: WriteMode = .store, remoteEdits: [Int: (hash: String, labels: [String])] = [:],
         onRead: (@Sendable () async -> Void)? = nil,
         onWrite: (@Sendable () async -> Void)? = nil) {
        self.rpcVersion = rpcVersion
        self.entries = values.map { .init(hashString: $0.key, labels: $0.value.map(TorrentLabel.init)) }
            + missingLabels.map { .init(hashString: $0, labels: nil) }
        self.writeMode = writeMode
        self.remoteEdits = remoteEdits
        self.onRead = onRead
        self.onWrite = onWrite
    }

    func fetchSession() async throws -> SessionInfo {
        sessionReads += 1
        return SessionInfo(version: "test", rpcVersion: rpcVersion)
    }

    func fetchTorrentLabels(hashes: [String]) async throws -> [TorrentLabelEntry] {
        reads.append(hashes)
        await onRead?()
        if let remoteEdit = remoteEdits[reads.count],
           let index = entries.firstIndex(where: { $0.hashString == remoteEdit.hash }) {
            entries[index] = .init(hashString: remoteEdit.hash, labels: remoteEdit.labels.map(TorrentLabel.init))
        }
        return entries.filter { hashes.contains($0.hashString) }
    }

    func setTorrentLabels(_ labels: [TorrentLabel], hashes: [String]) async throws {
        writes.append(Write(hashes: hashes, labels: labels))
        await onWrite?()
        if case .failBefore(let hash) = writeMode, hashes.contains(hash) { throw TestError.rejected }
        for index in entries.indices where hashes.contains(entries[index].hashString) {
            let stored: [TorrentLabel]
            if case .replace(let replacement) = writeMode { stored = replacement }
            else { stored = labels }
            entries[index] = TorrentLabelEntry(hashString: entries[index].hashString, labels: stored)
        }
        if case .failAfter(let hash) = writeMode, hashes.contains(hash) { throw TestError.rejected }
    }

    private enum TestError: Error { case rejected }

    func allowWrites() { writeMode = .store }
}

@Suite("Exact torrent labels")
struct TorrentLabelModelTests {
    @Test func filtersWholeTokensByByteIdentity() {
        let torrent = TorrentFactory.make(["labels": ["Archive", "episode 1", "e\u{0301}", "| / :"]])
        for label in ["Archive", "episode 1", "e\u{0301}", "| / :"] {
            #expect(SidebarFilter.label(TorrentLabel(label)).matches(torrent))
        }
        for label in ["archive", "episode", "é", "|"] {
            #expect(!SidebarFilter.label(TorrentLabel(label)).matches(torrent))
        }
        #expect(Set([TorrentLabel("é"), TorrentLabel("e\u{0301}")]).count == 2)
        #expect(SidebarFilter.label(TorrentLabel("é")) != .label(TorrentLabel("e\u{0301}")))
    }

    @Test func omissionEmptyAndOptInFieldsRemainDistinct() throws {
        let omitted = TorrentFactory.make()
        let empty = TorrentFactory.make(["labels": [String]()])
        #expect(omitted.labels == nil)
        #expect(empty.labels == [])
        #expect(!Torrent.requestedFields.contains("labels"))
        #expect(!Torrent.fields(for: .all, firstFetch: true).contains("labels"))
        #expect(Torrent.fields(for: .labels, firstFetch: true).contains("labels"))
        #expect(Torrent.fields(for: .labels).contains("labels"))
        let labels = [TorrentLabel("é"), TorrentLabel("e\u{0301}"), TorrentLabel("δ: / |")]
        #expect(try JSONDecoder().decode([TorrentLabel].self, from: JSONEncoder().encode(labels)) == labels)
    }

    @Test func malformedPollLabelsAreUnavailableButMutationReadsStayStrict() {
        let torrent = TorrentFactory.make(["labels": ["A", 7] as [Any]])
        #expect(torrent.name == "Example Torrent")
        #expect(torrent.labels == nil)
        let response = Data(#"{"hashString":"a","labels":["A",7]}"#.utf8)
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(TorrentLabelEntry.self, from: response)
        }
    }
}

@Suite("Torrent label mutations")
@MainActor
struct TorrentLabelEditorTests {
    private func labels(_ names: [String]) -> [TorrentLabel] { names.map(TorrentLabel.init) }

    @Test func appendPreservesEachTorrentAndGroupsOnlyExactMatchingWrites() async throws {
        let service = LabelServiceFixture([
            "a": ["Z", "a"], "b": ["Z", "a"], "c": ["a", "Z"], "d": ["New", "Keep"],
        ])
        let changed = try await TorrentLabelEditor.apply(.add(" New "), service: service, hashes: ["d", "c", "b", "a", "a"]) { true }
        #expect(changed == 3)
        #expect(await service.writes == [
            .init(hashes: ["a", "b"], labels: labels(["Z", "a", "New"])),
            .init(hashes: ["c"], labels: labels(["a", "Z", "New"])),
        ])
        #expect(await service.reads == [["a", "b", "c", "d"], ["a", "b"], ["c"], ["a", "b", "c"]])
    }

    @Test func removingUsesExactBytesAndCanClearTheLastLabel() async throws {
        let service = LabelServiceFixture(["a": ["é", "keep", "É", "e\u{0301}"], "b": ["é"], "c": ["éx"]])
        try await TorrentLabelEditor.apply(.remove(TorrentLabel("é")), service: service, hashes: ["a", "b", "c"]) { true }
        #expect(await service.writes == [
            .init(hashes: ["a"], labels: labels(["keep", "É", "e\u{0301}"])),
            .init(hashes: ["b"], labels: []),
        ])
    }

    @Test func reportsNoChangeForAlreadySatisfiedAddOrRemove() async throws {
        let service = LabelServiceFixture(["a": ["Existing"]])
        let add = try await TorrentLabelEditor.apply(.add("Existing"), service: service, hashes: ["a"]) { true }
        let remove = try await TorrentLabelEditor.apply(.remove(TorrentLabel("Other")), service: service, hashes: ["a"]) { true }
        #expect(add == 0 && remove == 0)
        #expect(await service.writes.isEmpty)
    }

    @Test func invalidNewLabelsAndEmptySelectionsNeverReachRPC() async {
        let service = LabelServiceFixture(["a": []])
        for value in ["", "  ", "A,B", "A,\u{0301}B", "A\tB", "A\0B"] {
            await #expect(throws: TorrentLabelEditError.invalidLabel) {
                try await TorrentLabelEditor.apply(.add(value), service: service, hashes: ["a"]) { true }
            }
        }
        for hashes in [[], ["a", ""]] {
            await #expect(throws: TorrentLabelEditError.selectionChanged) {
                try await TorrentLabelEditor.apply(.add("New"), service: service, hashes: hashes) { true }
            }
        }
        #expect(await service.sessionReads == 0)
    }

    @Test func omittedFieldsAndMissingTorrentsBlockTheInitialOperation() async {
        let old = LabelServiceFixture(["a": ["Keep"]], rpcVersion: 15)
        let omitted = LabelServiceFixture(["a": ["Keep"]], missingLabels: ["b"])
        let unavailable = LabelServiceFixture(["a": ["Keep"]])
        await #expect(throws: TorrentLabelEditError.unsupported) {
            try await TorrentLabelEditor.apply(.add("New"), service: old, hashes: ["a"]) { true }
        }
        await #expect(throws: TorrentLabelEditError.unsupported) {
            try await TorrentLabelEditor.apply(.add("New"), service: omitted, hashes: ["a", "b"]) { true }
        }
        await #expect(throws: TorrentLabelEditError.selectionChanged) {
            try await TorrentLabelEditor.apply(.add("New"), service: unavailable, hashes: ["a", "b"]) { true }
        }
        #expect(await old.reads.isEmpty)
        #expect(await omitted.writes.isEmpty)
        #expect(await unavailable.writes.isEmpty)
    }

    @Test func unusualExistingLabelsAreNeverSilentlyNormalizedByAWrite() async {
        let service = LabelServiceFixture(["a": [" keep "], "b": ["Same", "Same"], "c": ["Unrelated"], "d": ["A,\u{0301}B"]])
        await #expect(throws: TorrentLabelEditError.incomplete(verified: 1, requested: 4)) {
            try await TorrentLabelEditor.apply(.add("New"), service: service, hashes: ["a", "b", "c", "d"]) { true }
        }
        #expect(await service.writes == [.init(hashes: ["c"], labels: labels(["Unrelated", "New"]))])
    }

    @Test func partialFailureConfirmsEarlierWritesAndRetrySkipsThem() async throws {
        let service = LabelServiceFixture(["a": ["A"], "b": ["B"], "c": ["C"]], writeMode: .failBefore("b"))
        await #expect(throws: TorrentLabelEditError.incomplete(verified: 1, requested: 3)) {
            try await TorrentLabelEditor.apply(.add("New"), service: service, hashes: ["a", "b", "c"]) { true }
        }
        #expect(await service.writes.map(\.hashes) == [["a"], ["b"]])
        await service.allowWrites()
        try await TorrentLabelEditor.apply(.add("New"), service: service, hashes: ["a", "b", "c"]) { true }
        #expect(await service.writes.map(\.hashes) == [["a"], ["b"], ["b"], ["c"]])
    }

    @Test func anAmbiguousWriteMayBeConfirmedButReorderedReadbackFails() async throws {
        let committed = LabelServiceFixture(["a": ["A"]], writeMode: .failAfter("a"))
        try await TorrentLabelEditor.apply(.add("New"), service: committed, hashes: ["a"]) { true }
        let changed = LabelServiceFixture(["a": ["A"]], writeMode: .replace(labels(["New", "A"])))
        await #expect(throws: TorrentLabelEditError.incomplete(verified: 0, requested: 1)) {
            try await TorrentLabelEditor.apply(.add("New"), service: changed, hashes: ["a"]) { true }
        }
    }

    @Test func eachGroupReadsFreshAfterThePreviousGroupsWrite() async throws {
        let service = LabelServiceFixture(["a": ["A"], "b": ["B"]], remoteEdits: [3: ("b", ["B", "Remote"])])
        let changed = try await TorrentLabelEditor.apply(.add("New"), service: service, hashes: ["a", "b"]) { true }
        #expect(changed == 2)
        #expect(await service.writes.last == .init(hashes: ["b"], labels: labels(["B", "Remote", "New"])))
    }

    @Test func aGroupThatSplitsIsReadAgainBeforeEachResultingWrite() async throws {
        let service = LabelServiceFixture(["a": ["Base"], "b": ["Base"], "c": ["Base"]],
                                          remoteEdits: [2: ("b", ["Base", "Remote"]), 3: ("b", ["Base", "Remote", "Later"])])
        let changed = try await TorrentLabelEditor.apply(.add("New"), service: service, hashes: ["a", "b", "c"]) { true }
        #expect(changed == 3)
        #expect(await service.writes == [
            .init(hashes: ["a", "c"], labels: labels(["Base", "New"])),
            .init(hashes: ["b"], labels: labels(["Base", "Remote", "Later", "New"])),
        ])
    }

    @Test func retargetDuringReadOrWritePreventsFurtherWrites() async {
        @MainActor final class Target { var current = true }
        let target = Target()
        let first = LabelServiceFixture(["a": []], onRead: { await MainActor.run { target.current = false } })
        await #expect(throws: TorrentLabelEditError.selectionChanged) {
            try await TorrentLabelEditor.apply(.add("New"), service: first, hashes: ["a"]) { target.current }
        }
        #expect(await first.writes.isEmpty)

        target.current = true
        let second = LabelServiceFixture(["a": [], "b": ["B"]], onWrite: { await MainActor.run { target.current = false } })
        await #expect(throws: TorrentLabelEditError.incomplete(verified: 0, requested: 2)) {
            try await TorrentLabelEditor.apply(.add("New"), service: second, hashes: ["a", "b"]) { target.current }
        }
        #expect(await second.writes.map(\.hashes) == [["a"]])
        #expect(await second.reads.count == 2)
    }
}
