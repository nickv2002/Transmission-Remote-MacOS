import XCTest

final class ModelsTests: XCTestCase {
    func testStatusFallbackForUnknownRaw() {
        let t = TorrentFactory.make(["status": 99])
        XCTAssertEqual(t.status, .stopped)
    }

    func testIsTransferring() {
        XCTAssertTrue(TorrentFactory.make(["rateDownload": 1]).isTransferring)
        XCTAssertTrue(TorrentFactory.make(["rateUpload": 1]).isTransferring)
        XCTAssertFalse(TorrentFactory.make(["rateDownload": 0, "rateUpload": 0]).isTransferring)
    }

    func testHasError() {
        XCTAssertTrue(TorrentFactory.make(["errorString": "x"]).hasError)
        XCTAssertFalse(TorrentFactory.make(["errorString": ""]).hasError)
    }

    func testSortsBeforeByErrorPutsErroredTorrentsFirst() {
        let errored = TorrentFactory.make(["errorString": "tracker down"])
        let clean = TorrentFactory.make(["errorString": ""])
        XCTAssertTrue(errored.sortsBeforeByError(clean))
        XCTAssertFalse(clean.sortsBeforeByError(errored))
    }

    func testSortsBeforeByErrorOrdersMessagesCaseInsensitively() {
        let lower = TorrentFactory.make(["errorString": "bad piece"])
        let upper = TorrentFactory.make(["errorString": "Tracker down"])
        XCTAssertTrue(lower.sortsBeforeByError(upper))
        XCTAssertFalse(upper.sortsBeforeByError(lower))
    }

    func testSortsBeforeByErrorTiesNeitherWay() {
        let a = TorrentFactory.make(["id": 1, "errorString": ""])
        let b = TorrentFactory.make(["id": 2, "errorString": ""])
        XCTAssertFalse(a.sortsBeforeByError(b))
        XCTAssertFalse(b.sortsBeforeByError(a))
    }

    func testOrderedDescendingReversesKeyOrder() {
        let torrents = [1, 3, 2].map { TorrentFactory.make(["id": $0, "queuePosition": $0]) }
        let byQueue: (Torrent, Torrent) -> Bool = { $0.queuePosition < $1.queuePosition }
        XCTAssertEqual(Torrent.ordered(torrents, ascending: true, by: byQueue).map(\.id), [1, 2, 3])
        XCTAssertEqual(Torrent.ordered(torrents, ascending: false, by: byQueue).map(\.id), [3, 2, 1])
    }

    func testOrderedDescendingPutsCleanRowsFirstForErrorKey() {
        let errored = TorrentFactory.make(["id": 1, "errorString": "tracker down"])
        let clean = TorrentFactory.make(["id": 2, "errorString": ""])
        let byError: (Torrent, Torrent) -> Bool = { $0.sortsBeforeByError($1) }
        XCTAssertEqual(Torrent.ordered([errored, clean], ascending: true, by: byError).map(\.id), [1, 2])
        XCTAssertEqual(Torrent.ordered([errored, clean], ascending: false, by: byError).map(\.id), [2, 1])
    }

    func testOrderedAllTiedRowsBreakByIdInBothDirections() {
        let torrents = [3, 1, 2].map { TorrentFactory.make(["id": $0, "errorString": ""]) }
        let byError: (Torrent, Torrent) -> Bool = { $0.sortsBeforeByError($1) }
        XCTAssertEqual(Torrent.ordered(torrents, ascending: true, by: byError).map(\.id), [1, 2, 3])
        XCTAssertEqual(Torrent.ordered(torrents, ascending: false, by: byError).map(\.id), [1, 2, 3])
    }

    func testEtaDisplayDashWhenComplete() {
        let seeding = TorrentFactory.make([
            "status": TorrentStatus.seeding.rawValue, "percentDone": 1.0, "eta": -1])
        XCTAssertEqual(seeding.etaDisplay, "—")
    }

    func testEtaDisplayInfinityWhileDownloading() {
        let downloading = TorrentFactory.make([
            "status": TorrentStatus.downloading.rawValue, "percentDone": 0.2, "eta": -1])
        XCTAssertEqual(downloading.etaDisplay, "∞")
    }

    func testEtaDisplayDurationWhileDownloading() {
        let downloading = TorrentFactory.make([
            "status": TorrentStatus.downloading.rawValue, "percentDone": 0.2, "eta": 90])
        XCTAssertEqual(downloading.etaDisplay, "1m 30s")
    }

    func testSeedsAndPeersConnectedComeFromPeerCounts() {
        let t = TorrentFactory.make(["peersSendingToUs": 3, "peersGettingFromUs": 2])
        XCTAssertEqual(t.seedsConnected, 3)
        XCTAssertEqual(t.peersConnectedForUpload, 2)
    }

    func testSeedsAndPeersTotalsDefaultToUnknownWithoutTrackerStats() {
        let t = TorrentFactory.make([:])
        XCTAssertEqual(t.seedsTotal, -1)
        XCTAssertEqual(t.leechersTotal, -1)
    }

    func testSeedsAndPeersTotalsComeFromFirstTrackerStats() {
        let t = TorrentFactory.make([
            "trackerStats": [["seederCount": 12, "leecherCount": 8]] as [[String: Any]],
        ])
        XCTAssertEqual(t.seedsTotal, 12)
        XCTAssertEqual(t.leechersTotal, 8)
    }

    func testDisplayProgressDefaultsToZero() {
        let t = TorrentFactory.make([:])
        XCTAssertEqual(t.recheckProgress, 0)
    }

    func testDisplayProgressUsesRecheckProgressWhileChecking() {
        let checking = TorrentFactory.make([
            "status": TorrentStatus.checking.rawValue, "percentDone": 1.0, "recheckProgress": 0.466,
        ])
        XCTAssertEqual(checking.displayProgress, 0.466)
    }

    func testDisplayProgressUsesPercentDoneOtherwise() {
        let downloading = TorrentFactory.make([
            "status": TorrentStatus.downloading.rawValue, "percentDone": 0.3, "recheckProgress": 0.9,
        ])
        XCTAssertEqual(downloading.displayProgress, 0.3)
    }

    func testNormalizeDownloadDir() {
        XCTAssertEqual(Torrent.normalizeDownloadDir("/data//movies/"), "/data/movies")
        XCTAssertEqual(Torrent.normalizeDownloadDir("/data/movies"), "/data/movies")
        XCTAssertEqual(Torrent.normalizeDownloadDir("/"), "/")
        XCTAssertEqual(Torrent.normalizeDownloadDir("/a///b///c/"), "/a/b/c")
    }

    /// The formula shared by Reveal in Finder, Open, and drag-out-to-Finder:
    /// normalized download dir + the torrent's top-level name.
    func testRemotePathForTorrent() {
        let t = TorrentFactory.make(["name": "Example Torrent", "downloadDir": "/data//movies/"])
        XCTAssertEqual(t.remotePath(), "/data/movies/Example Torrent")
    }

    /// Same formula, but for a file inside the torrent — the dir is normalized,
    /// the file's relative name is not altered.
    func testRemotePathForFileInTorrent() {
        let t = TorrentFactory.make(["downloadDir": "/data/movies"])
        XCTAssertEqual(t.remotePath(fileName: "Example Torrent/sub/episode01.mkv"),
                       "/data/movies/Example Torrent/sub/episode01.mkv")
    }

    func testRemotePathAtRootPreservesOriginalUnicodeAndUsesOneSeparator() {
        let torrent = TorrentFactory.make(["downloadDir": "/"])
        let file = "Папка/e\u{301} 中文.mkv"
        XCTAssertEqual(Array(torrent.remotePath(fileName: file).utf8), Array(("/" + file).utf8))
    }

    func testTrackerHostStripsWww() {
        let t = TorrentFactory.make([
            "trackers": [["announce": "https://www.tracker.example.org:443/announce"]]])
        XCTAssertEqual(t.trackerHost, "tracker.example.org")
    }

    func testTrackerHostNilWhenNoTrackers() {
        XCTAssertNil(TorrentFactory.make(["trackers": []]).trackerHost)
    }

    func testBandwidthPriority() {
        XCTAssertEqual(TorrentFactory.make(["bandwidthPriority": -1]).bandwidthPriority, .low)
        XCTAssertEqual(TorrentFactory.make(["bandwidthPriority": 0]).bandwidthPriority, .normal)
        XCTAssertEqual(TorrentFactory.make(["bandwidthPriority": 1]).bandwidthPriority, .high)
        // Unknown raw → normal.
        XCTAssertEqual(TorrentFactory.make(["bandwidthPriority": 7]).bandwidthPriority, .normal)
    }

    func testSeedRatioDisplayAndSorting() {
        let global = TorrentFactory.make(["seedRatioMode": 0, "seedRatioLimit": 2.0])
        XCTAssertEqual(global.seedRatioDisplay, "Default")

        let single = TorrentFactory.make(["seedRatioMode": 1, "seedRatioLimit": 1.5])
        XCTAssertEqual(single.seedRatioDisplay, "1.50")
        XCTAssertEqual(single.effectiveRatioLimit, 1.5)

        let unlimited = TorrentFactory.make(["seedRatioMode": 2, "seedRatioLimit": 1.0])
        XCTAssertEqual(unlimited.seedRatioDisplay, "∞")
        XCTAssertEqual(unlimited.effectiveRatioLimit, .infinity)
    }

    func testMagnetLinkTrackerless() {
        let link = Torrent.buildMagnetLink(hashString: "abc123", name: "My Torrent", trackerURLs: [])
        XCTAssertEqual(link, "magnet:?xt=urn:btih:abc123&dn=My%20Torrent")
    }

    func testMagnetLinkIncludesTrackers() {
        let link = Torrent.buildMagnetLink(
            hashString: "abc123", name: "My Torrent",
            trackerURLs: ["udp://tracker.example.org:80/announce", "https://tracker2.example.org/announce"])
        XCTAssertEqual(
            link,
            "magnet:?xt=urn:btih:abc123&dn=My%20Torrent"
                + "&tr=udp%3A%2F%2Ftracker.example.org%3A80%2Fannounce"
                + "&tr=https%3A%2F%2Ftracker2.example.org%2Fannounce")
    }

    func testMagnetLinkEncodesSpecialCharactersInName() {
        let link = Torrent.buildMagnetLink(hashString: "abc123", name: "A & B = C+D", trackerURLs: [])
        XCTAssertEqual(link, "magnet:?xt=urn:btih:abc123&dn=A%20%26%20B%20%3D%20C%2BD")
    }

    func testTorrentMagnetLinkPropertyUsesHashNameAndTrackers() {
        let t = TorrentFactory.make([
            "hashString": "deadbeef", "name": "Foo",
            "trackers": [["announce": "https://tracker.example.org/announce"]],
        ])
        XCTAssertEqual(t.magnetLink, "magnet:?xt=urn:btih:deadbeef&dn=Foo&tr=https%3A%2F%2Ftracker.example.org%2Fannounce")
    }

    func testTorrentListDecoding() {
        let json = """
        {"result":"success","arguments":{"torrents":[
          {"id":7,"name":"A","status":4,"percentDone":0.1,"totalSize":10,"sizeWhenDone":10,
           "leftUntilDone":9,"rateDownload":1,"rateUpload":2,"eta":100,"uploadRatio":0.0,
           "downloadDir":"/d","errorString":"","peersConnected":0,"peersSendingToUs":0,
           "peersGettingFromUs":0,"addedDate":0,"hashString":"h","queuePosition":0,
           "bandwidthPriority":0,"trackers":[],"comment":"","error":0,"doneDate":0,
           "activityDate":0,"downloadedEver":0,"uploadedEver":0,"seedRatioLimit":0.0,"seedRatioMode":0}
        ]}}
        """
        let resp = try! JSONDecoder().decode(
            RPCResponse<TorrentListArguments>.self, from: Data(json.utf8))
        XCTAssertEqual(resp.result, "success")
        XCTAssertEqual(resp.arguments?.torrents.count, 1)
        XCTAssertEqual(resp.arguments?.torrents.first?.id, 7)
        XCTAssertEqual(resp.arguments?.torrents.first?.name, "A")
    }

    /// A slim first-poll response omits the heavier fields; decoding must tolerate
    /// their absence with safe defaults (matching `firstFetchFields`).
    func testTorrentDecodesWithSlimFields() {
        // Only the fields in `firstFetchFields` are present (no trackers, comment,
        // peers, ever-totals, dates, or seed ratio).
        let json = """
        {"result":"success","arguments":{"torrents":[
          {"id":7,"name":"A","status":4,"percentDone":0.1,"totalSize":10,"sizeWhenDone":10,
           "leftUntilDone":9,"rateDownload":1,"rateUpload":2,"eta":100,"uploadRatio":0.0,
           "downloadDir":"/d","error":0,"errorString":"","addedDate":0,"hashString":"h",
           "queuePosition":0,"bandwidthPriority":0}
        ]}}
        """
        let resp = try! JSONDecoder().decode(
            RPCResponse<TorrentListArguments>.self, from: Data(json.utf8))
        let t = resp.arguments!.torrents.first!
        XCTAssertEqual(t.id, 7)
        XCTAssertEqual(t.name, "A")
        // Omitted fields default rather than failing to decode.
        XCTAssertEqual(t.trackers, [])
        XCTAssertEqual(t.comment, "")
        XCTAssertNil(t.trackerHost)
        XCTAssertEqual(t.peersConnected, 0)
        XCTAssertEqual(t.downloadedEver, 0)
        XCTAssertEqual(t.uploadedEver, 0)
        XCTAssertEqual(t.seedRatioMode, .global)
        XCTAssertNil(t.secondsSeeding)
        XCTAssertEqual(t.activityDate, 0)
    }

    func testAdditionalColumnValuesDistinguishZeroAndMissing() {
        let inactive = TorrentFactory.make(["leftUntilDone": 0, "secondsSeeding": 0, "activityDate": 0])
        XCTAssertEqual(inactive.leftUntilDone, 0)
        XCTAssertEqual(inactive.secondsSeeding, 0)
        XCTAssertEqual(inactive.activityDate, 0)

        let active = TorrentFactory.make(["leftUntilDone": 2_500_000_000, "secondsSeeding": 100_001,
                                          "activityDate": 1_763_224_800])
        XCTAssertEqual(active.leftUntilDone, 2_500_000_000)
        XCTAssertEqual(active.secondsSeeding, 100_001)
        XCTAssertEqual(active.activityDate, 1_763_224_800)
    }

    /// `firstFetchFields` must be a subset of the full set and must exclude the
    /// heavy fields it exists to drop.
    func testFirstFetchFieldsDropsHeavyFields() {
        let slim = Set(Torrent.firstFetchFields)
        let full = Set(Torrent.requestedFields)
        XCTAssertTrue(slim.isSubset(of: full))
        XCTAssertFalse(slim.contains("trackers"))
        XCTAssertFalse(slim.contains("comment"))
        XCTAssertLessThan(slim.count, full.count)
    }

    /// Every group on: the request contains all display fields, with no duplicates.
    func testAllGroupsRequestEveryPreviouslyRequestedField() {
        let expected: Set<String> = [
            "id", "name", "status", "percentDone", "totalSize", "sizeWhenDone",
            "leftUntilDone", "rateDownload", "rateUpload", "eta", "uploadRatio",
            "downloadDir", "errorString", "peersConnected", "peersSendingToUs",
            "peersGettingFromUs", "addedDate", "hashString", "queuePosition",
            "bandwidthPriority", "trackers", "trackerStats", "comment", "error", "doneDate",
            "activityDate", "downloadedEver", "uploadedEver", "seedRatioLimit",
            "seedRatioMode", "recheckProgress", "isFinished", "secondsSeeding",
        ]
        let fields = Torrent.fields(for: .all)
        XCTAssertEqual(Set(fields), expected)
        XCTAssertEqual(fields.count, expected.count)
    }

    /// No optional group: identity, sidebar/filter inputs and the cheap scalars
    /// stay, while column- and Info-only data is not requested.
    func testBaseRequestOmitsOptionalGroupFields() {
        let base = Set(Torrent.fields(for: []))
        for field in ["id", "name", "trackers", "errorString", "error", "downloadDir", "hashString", "queuePosition",
                      "leftUntilDone"] {
            XCTAssertTrue(base.contains(field), field)
        }
        for field in ["trackerStats", "peersSendingToUs", "peersGettingFromUs", "uploadedEver",
                      "seedRatioLimit", "seedRatioMode", "addedDate", "comment", "peersConnected",
                      "doneDate", "activityDate", "downloadedEver", "secondsSeeding"] {
            XCTAssertFalse(base.contains(field), field)
        }
    }

    /// Each group adds exactly its own fields on top of the base request.
    func testEachFieldGroupAddsOnlyItsFields() {
        let base = Set(Torrent.fields(for: []))
        func added(_ group: Torrent.FieldGroups) -> Set<String> {
            Set(Torrent.fields(for: group)).subtracting(base)
        }
        XCTAssertEqual(added(.seedsAndPeers), ["trackerStats", "peersSendingToUs", "peersGettingFromUs"])
        XCTAssertEqual(added(.uploaded), ["uploadedEver"])
        XCTAssertEqual(added(.ratioLimit), ["seedRatioLimit", "seedRatioMode"])
        XCTAssertEqual(added(.added), ["addedDate"])
        XCTAssertEqual(added(.completed), ["doneDate"])
        XCTAssertEqual(added(.seedingTime), ["secondsSeeding"])
        XCTAssertEqual(added(.lastActivity), ["activityDate"])
        XCTAssertEqual(added(.info), ["peersConnected", "peersSendingToUs", "peersGettingFromUs", "addedDate",
                                      "comment", "doneDate", "activityDate", "downloadedEver", "uploadedEver"])
        XCTAssertEqual(Torrent.fields(for: [.info, .lastActivity]), Torrent.fields(for: .info))
    }

    func testFirstFetchAddsOnlyRequestedAdditionalColumnFields() {
        XCTAssertEqual(Torrent.fields(for: [.info], firstFetch: true), Torrent.firstFetchFields)
        let fields = Torrent.fields(for: [.info, .lastActivity, .seedingTime], firstFetch: true)
        XCTAssertEqual(fields, Torrent.firstFetchFields + ["secondsSeeding", "activityDate"])
        XCTAssertTrue(fields.contains("leftUntilDone"))
    }

    func testFilesEntryMergesFilesAndStats() {
        let json = """
        {"id":1,"files":[
          {"name":"a.mkv","length":100,"bytesCompleted":50},
          {"name":"b.nfo","length":10,"bytesCompleted":10}],
         "fileStats":[
          {"wanted":true,"priority":1},
          {"wanted":false,"priority":-1}]}
        """
        let entry = try! JSONDecoder().decode(TorrentFilesEntry.self, from: Data(json.utf8))
        XCTAssertEqual(entry.files.count, 2)
        XCTAssertEqual(entry.files[0].name, "a.mkv")
        XCTAssertEqual(entry.files[0].percentDone, 0.5)
        XCTAssertEqual(entry.files[0].priority, .high)
        XCTAssertTrue(entry.files[0].wanted)
        XCTAssertEqual(entry.files[1].priority, .low)
        XCTAssertFalse(entry.files[1].wanted)
    }

    func testFilesEntryDefaultsWhenStatsMissing() {
        let json = """
        {"id":1,"files":[{"name":"a","length":0,"bytesCompleted":0}]}
        """
        let entry = try! JSONDecoder().decode(TorrentFilesEntry.self, from: Data(json.utf8))
        XCTAssertEqual(entry.files.count, 1)
        XCTAssertTrue(entry.files[0].wanted)        // defaults to wanted
        XCTAssertEqual(entry.files[0].priority, .normal)
        XCTAssertEqual(entry.files[0].percentDone, 1) // zero-length file is "done"
    }
}
