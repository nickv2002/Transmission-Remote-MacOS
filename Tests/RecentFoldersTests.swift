import XCTest

final class RecentFoldersTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suiteName: String!

    override func setUpWithError() throws {
        suiteName = "RecentFoldersTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDownWithError() throws {
        defaults.removePersistentDomain(forName: suiteName)
    }

    func testLoadIsEmptyByDefault() {
        XCTAssertEqual(RecentFolders.load(from: defaults), [])
    }

    func testRecordInsertsAtFront() {
        RecentFolders.record("/downloads/a", in: defaults)
        RecentFolders.record("/downloads/b", in: defaults)
        XCTAssertEqual(RecentFolders.load(from: defaults), ["/downloads/b", "/downloads/a"])
    }

    func testRecordMovesExistingEntryToFrontInsteadOfDuplicating() {
        RecentFolders.record("/downloads/a", in: defaults)
        RecentFolders.record("/downloads/b", in: defaults)
        RecentFolders.record("/downloads/a", in: defaults)
        XCTAssertEqual(RecentFolders.load(from: defaults), ["/downloads/a", "/downloads/b"])
    }

    func testRecordCapsAtMaxEntries() {
        for i in 0..<(RecentFolders.maxEntries + 2) {
            RecentFolders.record("/downloads/\(i)", in: defaults)
        }
        let list = RecentFolders.load(from: defaults)
        XCTAssertEqual(list.count, RecentFolders.maxEntries)
        XCTAssertEqual(list.first, "/downloads/\(RecentFolders.maxEntries + 1)")
    }

    func testRecordIgnoresBlankFolder() {
        RecentFolders.record("   ", in: defaults)
        XCTAssertEqual(RecentFolders.load(from: defaults), [])
    }

    func testRecordTrimsWhitespace() {
        RecentFolders.record("  /downloads/a  ", in: defaults)
        XCTAssertEqual(RecentFolders.load(from: defaults), ["/downloads/a"])
    }

    func testRecordNormalizesDuplicateSlashesAsTheSameEntry() {
        RecentFolders.record("/downloads/a", in: defaults)
        RecentFolders.record("/downloads//a/", in: defaults)
        XCTAssertEqual(RecentFolders.load(from: defaults), ["/downloads/a"])
    }

    func testCandidatesMergesHistoryAndExtraSortedAndDeduped() {
        RecentFolders.record("/downloads/movies", in: defaults)
        RecentFolders.record("/downloads/books", in: defaults)
        let candidates = RecentFolders.candidates(
            extra: ["/downloads/tv", "/downloads/movies"], from: defaults)
        XCTAssertEqual(candidates, ["/downloads/books", "/downloads/movies", "/downloads/tv"])
    }

    func testCandidatesWithNoHistoryReturnsJustExtra() {
        let candidates = RecentFolders.candidates(extra: ["/downloads/tv"], from: defaults)
        XCTAssertEqual(candidates, ["/downloads/tv"])
    }

    func testCandidatesWithNoHistoryOrExtraIsEmpty() {
        XCTAssertEqual(RecentFolders.candidates(from: defaults), [])
    }

    func testCandidatesDedupesWithinExtraItself() {
        let candidates = RecentFolders.candidates(
            extra: ["/downloads/tv", "/downloads/tv"], from: defaults)
        XCTAssertEqual(candidates, ["/downloads/tv"])
    }

    func testCandidatesNormalizesExtraEntriesBeforeDeduping() {
        RecentFolders.record("/downloads/movies", in: defaults)
        let candidates = RecentFolders.candidates(extra: ["/downloads//movies/"], from: defaults)
        XCTAssertEqual(candidates, ["/downloads/movies"])
    }

    func testCandidatesIgnoresBlankExtraEntries() {
        let candidates = RecentFolders.candidates(extra: ["", "   ", "/downloads/tv"], from: defaults)
        XCTAssertEqual(candidates, ["/downloads/tv"])
    }

    func testRecordDoesNotGrowListWhenReRecordingSameFolderRepeatedly() {
        for _ in 0..<(RecentFolders.maxEntries + 5) {
            RecentFolders.record("/downloads/a", in: defaults)
        }
        XCTAssertEqual(RecentFolders.load(from: defaults), ["/downloads/a"])
    }

    func testRecordCapAtExactlyMaxEntriesKeepsAllOfThem() {
        for i in 0..<RecentFolders.maxEntries {
            RecentFolders.record("/downloads/\(i)", in: defaults)
        }
        XCTAssertEqual(RecentFolders.load(from: defaults).count, RecentFolders.maxEntries)
    }

    func testMostRecentReturnsNewestKnownFolder() {
        RecentFolders.record("/downloads/a", in: defaults)
        RecentFolders.record("/downloads/b", in: defaults)
        XCTAssertEqual(RecentFolders.mostRecent(among: ["/downloads/a", "/downloads/b"], from: defaults),
                       "/downloads/b")
    }

    func testMostRecentSkipsFoldersThisServerDoesNotUse() {
        RecentFolders.record("/downloads/a", in: defaults)
        RecentFolders.record("/other-server/x", in: defaults)
        XCTAssertEqual(RecentFolders.mostRecent(among: ["/downloads/a"], from: defaults), "/downloads/a")
    }

    func testMostRecentIsNilWhenNothingMatches() {
        RecentFolders.record("/other-server/x", in: defaults)
        XCTAssertNil(RecentFolders.mostRecent(among: ["/downloads/a"], from: defaults))
        XCTAssertNil(RecentFolders.mostRecent(among: [], from: defaults))
    }

    func testMostRecentMatchesIgnoringSlashDifferences() {
        defaults.set(["/downloads//a/"], forKey: RecentFolders.defaultsKey)
        XCTAssertEqual(RecentFolders.mostRecent(among: ["/downloads/a"], from: defaults), "/downloads/a")
    }

    func testAddDestinationPersistsSeparatelyForEachServer() {
        let first = UUID()
        let second = UUID()
        var preferences = AddDestinationPreferences(defaults: defaults)
        XCTAssertNil(preferences.folder(for: first))
        preferences.record("/first", for: first)
        XCTAssertNil(preferences.folder(for: second))
        preferences.record("/second", for: second)
        preferences.record("/new", for: first)
        RecentFolders.record("/recent-move", in: defaults)

        let reopened = AddDestinationPreferences(defaults: UserDefaults(suiteName: suiteName))
        XCTAssertEqual(reopened.folder(for: first), "/new")
        XCTAssertEqual(reopened.folder(for: second), "/second")
    }

    func testAddDestinationTrimsInputAndPreservesTheRemotePath() {
        let server = UUID()
        var preferences = AddDestinationPreferences(defaults: defaults)
        preferences.record("  //network/share/\n", for: server)
        preferences.record(" \n ", for: server)
        XCTAssertEqual(preferences.folder(for: server), "//network/share/")
    }

    func testIsolatedAddDestinationStaysInMemory() {
        let server = UUID()
        var persisted = AddDestinationPreferences(defaults: defaults)
        persisted.record("/normal", for: server)

        var isolated = AddDestinationPreferences(defaults: nil)
        XCTAssertNil(isolated.folder(for: server))
        isolated.record("/isolated", for: server)
        XCTAssertEqual(isolated.folder(for: server), "/isolated")
        XCTAssertEqual(persisted.folder(for: server), "/normal")
        XCTAssertNil(AddDestinationPreferences(defaults: nil).folder(for: server))
    }
}
