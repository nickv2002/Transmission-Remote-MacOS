import XCTest
import AppKit

final class FilteringTests: XCTestCase {
    func testAllMatchesEverything() {
        XCTAssertTrue(StatusFilter.all.matches(TorrentFactory.make()))
    }

    func testDownloading() {
        let t = TorrentFactory.make(["status": TorrentStatus.downloading.rawValue])
        XCTAssertTrue(StatusFilter.downloading.matches(t))
        let stopped = TorrentFactory.make(["status": TorrentStatus.stopped.rawValue])
        XCTAssertFalse(StatusFilter.downloading.matches(stopped))
    }

    func testCompletedByPercentOrSeeding() {
        XCTAssertTrue(StatusFilter.completed.matches(TorrentFactory.make(["percentDone": 1.0])))
        XCTAssertTrue(StatusFilter.completed.matches(
            TorrentFactory.make(["status": TorrentStatus.seeding.rawValue, "percentDone": 1.0])))
        XCTAssertFalse(StatusFilter.completed.matches(TorrentFactory.make(["percentDone": 0.3])))
    }

    func testActiveRequiresTransfer() {
        let active = TorrentFactory.make([
            "status": TorrentStatus.downloading.rawValue, "rateDownload": 500])
        XCTAssertTrue(StatusFilter.active.matches(active))
        // Running but idle (no throughput) is not "active".
        let idle = TorrentFactory.make([
            "status": TorrentStatus.downloading.rawValue, "rateDownload": 0, "rateUpload": 0])
        XCTAssertFalse(StatusFilter.active.matches(idle))
        // Stopped is never active.
        let stopped = TorrentFactory.make([
            "status": TorrentStatus.stopped.rawValue, "rateDownload": 500])
        XCTAssertFalse(StatusFilter.active.matches(stopped))
    }

    func testInactive() {
        // Running, no throughput, incomplete → inactive.
        let idle = TorrentFactory.make([
            "status": TorrentStatus.downloading.rawValue,
            "rateDownload": 0, "rateUpload": 0, "percentDone": 0.4])
        XCTAssertTrue(StatusFilter.inactive.matches(idle))
        // Stopped is excluded from inactive.
        let stopped = TorrentFactory.make(["status": TorrentStatus.stopped.rawValue])
        XCTAssertFalse(StatusFilter.inactive.matches(stopped))
    }

    func testStopped() {
        XCTAssertTrue(StatusFilter.stopped.matches(
            TorrentFactory.make(["status": TorrentStatus.stopped.rawValue])))
    }

    func testError() {
        XCTAssertTrue(StatusFilter.error.matches(TorrentFactory.make(["errorString": "tracker down"])))
        XCTAssertFalse(StatusFilter.error.matches(TorrentFactory.make(["errorString": ""])))
    }

    func testWaiting() {
        for status: TorrentStatus in [.checkWait, .checking, .downloadWait, .seedWait] {
            XCTAssertTrue(StatusFilter.waiting.matches(
                TorrentFactory.make(["status": status.rawValue])), "expected waiting for \(status)")
        }
        XCTAssertFalse(StatusFilter.waiting.matches(
            TorrentFactory.make(["status": TorrentStatus.downloading.rawValue])))
    }

    func testStatusColors() {
        // Tints documented in 07-resize-tints-window-frame.md.
        XCTAssertEqual(StatusFilter.active.color, .systemPurple)
        XCTAssertEqual(StatusFilter.stopped.color, .systemYellow)
        XCTAssertEqual(StatusFilter.completed.color, .systemGreen)
        XCTAssertEqual(StatusFilter.inactive.color, .systemGray)
    }

    func testAllFiltersHaveSymbols() {
        for f in StatusFilter.allCases {
            XCTAssertFalse(f.symbol.isEmpty)
            XCTAssertFalse(f.displayName.isEmpty)
        }
    }

    func testSidebarTrackerFilter() {
        let t = TorrentFactory.make([
            "trackers": [["announce": "https://tracker.example.org/announce"]]])
        XCTAssertTrue(SidebarFilter.tracker("tracker.example.org").matches(t))
        XCTAssertFalse(SidebarFilter.tracker("other.org").matches(t))
    }

    func testSidebarFolderFilterNormalizes() {
        let t = TorrentFactory.make(["downloadDir": "/data/movies"])
        XCTAssertTrue(SidebarFilter.folder("/data//movies/").matches(t))
        XCTAssertFalse(SidebarFilter.folder("/data/tv").matches(t))
    }

    func testSidebarAllIsStatusAll() {
        XCTAssertEqual(SidebarFilter.all, .status(.all))
        XCTAssertTrue(SidebarFilter.all.isAll)
    }

    func testMultiTrackerMatchesAnyCheckedTracker() {
        let a = TorrentFactory.make(["trackers": [["announce": "https://a.example/announce"]]])
        let b = TorrentFactory.make(["trackers": [["announce": "https://b.example/announce"]]])
        let c = TorrentFactory.make(["trackers": [["announce": "https://c.example/announce"]]])
        let none = TorrentFactory.make(["trackers": []])

        let filter = SidebarFilter(trackers: ["a.example", "b.example"])
        XCTAssertTrue(filter.matches(a))
        XCTAssertTrue(filter.matches(b))
        XCTAssertFalse(filter.matches(c))
        XCTAssertFalse(filter.matches(none))
    }

    func testMultiFolderMatchesAnyCheckedNormalizedFolder() {
        let movies = TorrentFactory.make(["downloadDir": "/data/movies"])
        let tv = TorrentFactory.make(["downloadDir": "/data/tv/"])
        let music = TorrentFactory.make(["downloadDir": "/data/music"])

        let filter = SidebarFilter(folders: ["/data//movies/", "/data/tv"])
        XCTAssertTrue(filter.matches(movies))
        XCTAssertTrue(filter.matches(tv))
        XCTAssertFalse(filter.matches(music))
        XCTAssertNil(filter.singleFolder)
    }

    func testStatusTrackersAndFoldersCombineWithAnd() {
        let match = TorrentFactory.make([
            "status": TorrentStatus.downloading.rawValue,
            "trackers": [["announce": "https://a.example/announce"]],
            "downloadDir": "/data/movies",
        ])
        let wrongStatus = TorrentFactory.make([
            "status": TorrentStatus.stopped.rawValue,
            "trackers": [["announce": "https://a.example/announce"]],
            "downloadDir": "/data/movies",
        ])
        let wrongTracker = TorrentFactory.make([
            "status": TorrentStatus.downloading.rawValue,
            "trackers": [["announce": "https://c.example/announce"]],
            "downloadDir": "/data/movies",
        ])
        let wrongFolder = TorrentFactory.make([
            "status": TorrentStatus.downloading.rawValue,
            "trackers": [["announce": "https://a.example/announce"]],
            "downloadDir": "/data/music",
        ])

        let filter = SidebarFilter(
            status: .downloading,
            trackers: ["a.example", "b.example"],
            folders: ["/data/movies", "/data/tv"]
        )
        XCTAssertTrue(filter.matches(match))
        XCTAssertFalse(filter.matches(wrongStatus))
        XCTAssertFalse(filter.matches(wrongTracker))
        XCTAssertFalse(filter.matches(wrongFolder))
    }

    func testToggleNormalizeAndPrune() {
        var filter = SidebarFilter.all
        filter.toggleTracker("a.example")
        filter.toggleTracker("b.example")
        XCTAssertEqual(filter.trackers, ["a.example", "b.example"])

        filter.toggleTracker("a.example")
        XCTAssertEqual(filter.trackers, ["b.example"])

        filter.toggleFolder("/data//movies/")
        XCTAssertEqual(filter.singleFolder, "/data/movies")
        filter.toggleFolder("/data/movies")
        XCTAssertTrue(filter.folders.isEmpty)
        XCTAssertNil(filter.singleFolder)

        filter.toggleTracker("a.example")
        filter.toggleFolder("/data/movies")
        filter.toggleFolder("/data/tv")
        filter.prune(validTrackers: ["b.example"], validFolders: ["/data/tv"])
        XCTAssertEqual(filter.trackers, ["b.example"])
        XCTAssertEqual(filter.folders, ["/data/tv"])
        XCTAssertEqual(filter.singleFolder, "/data/tv")
    }

    func testExcludeAndInvertTrackersAndFolders() {
        let allTrackers: Set<String> = ["a.example", "b.example", "c.example"]
        var filter = SidebarFilter.all

        // Excluding from an unfiltered category selects every other tracker.
        filter.excludeTracker("a.example", among: allTrackers)
        XCTAssertEqual(filter.trackers, ["b.example", "c.example"])

        // Excluding a second tracker removes it while keeping the first excluded.
        filter.excludeTracker("b.example", among: allTrackers)
        XCTAssertEqual(filter.trackers, ["c.example"])

        // Excluding the sole checked tracker flips to everything except it.
        filter.excludeTracker("c.example", among: allTrackers)
        XCTAssertEqual(filter.trackers, ["a.example", "b.example"])

        // Inverting reverses checked vs unchecked.
        filter.invertTrackers(among: allTrackers)
        XCTAssertEqual(filter.trackers, ["c.example"])

        // Inverting when nothing is checked is a no-op.
        filter.trackers = []
        filter.invertTrackers(among: allTrackers)
        XCTAssertTrue(filter.trackers.isEmpty)

        // Excluding when only one tracker exists is a no-op.
        filter.excludeTracker("only.example", among: ["only.example"])
        XCTAssertTrue(filter.trackers.isEmpty)

        // Folders normalize paths on exclude and invert.
        let allFolders: Set<String> = ["/data/movies/", "/data/tv", "/data/music"]
        filter.excludeFolder("/data//movies/", among: allFolders)
        XCTAssertEqual(filter.folders, ["/data/tv", "/data/music"])
        filter.invertFolders(among: allFolders)
        XCTAssertEqual(filter.folders, ["/data/movies"])
    }
}
