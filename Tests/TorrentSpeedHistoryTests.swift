import XCTest

final class TorrentSpeedHistoryTests: XCTestCase {
    private func torrent(id: Int = 1, hash: String = "first", down: Int64, up: Int64) -> Torrent {
        TorrentFactory.make(["id": id, "hashString": hash, "rateDownload": down, "rateUpload": up])
    }

    func testInitialSampleAndLatestThreePolls() {
        var history = TorrentSpeedHistory()
        for (sample, expected) in [(torrent(down: 30, up: 3), TorrentSpeedHistory.Rates(down: 30, up: 3)),
                                   (torrent(down: 60, up: 9), .init(down: 45, up: 6)),
                                   (torrent(down: 0, up: 0), .init(down: 30, up: 4)),
                                   (torrent(down: 120, up: 15), .init(down: 60, up: 8))] {
            history.observe([sample])
            XCTAssertEqual(history.rates(for: sample), expected)
        }
    }

    func testRemovalAndReusedIDStartNewSamples() {
        var history = TorrentSpeedHistory()
        history.observe([torrent(down: 200, up: 50), torrent(id: 2, hash: "second", down: 15, up: 10)])
        let reusedID = torrent(hash: "new", down: 0, up: 0)
        history.observe([reusedID])
        XCTAssertEqual(history.rates(for: reusedID), .init(down: 0, up: 0))
        let restored = torrent(id: 2, hash: "second", down: 70, up: 40)
        history.observe([reusedID, restored])
        XCTAssertEqual(history.rates(for: restored), .init(down: 70, up: 40))
        history.observe([])
        XCTAssertTrue(history.isEmpty)
    }

    func testMissingHashUsesRawRatesAndDoesNotTrackNumericID() {
        var history = TorrentSpeedHistory()
        let first = torrent(hash: "", down: 300, up: 20)
        let second = torrent(hash: "", down: 2, up: 3)
        history.observe([first])
        history.observe([second])
        XCTAssertTrue(history.isEmpty)
        XCTAssertEqual(history.rates(for: second), .init(down: 2, up: 3))
    }

    func testInt64LimitsDoNotOverflow() {
        var history = TorrentSpeedHistory()
        let high = torrent(down: .max, up: .min)
        history.observe([high])
        history.observe([high])
        XCTAssertEqual(history.rates(for: high), .init(down: .max, up: .min))
        let mixed = torrent(down: .min, up: .max)
        history.observe([mixed])
        XCTAssertEqual(history.rates(for: mixed), .init(down: (Int64.max - 1) / 3, up: Int64.min / 3 - 1))
    }
}
