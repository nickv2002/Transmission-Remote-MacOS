import XCTest

final class TorrentSpeedHistoryTests: XCTestCase {
    private func torrent(_ hash: String = "aa", down: Int64, up: Int64 = 0) -> Torrent {
        TorrentFactory.make(["hashString": hash, "rateDownload": down, "rateUpload": up])
    }

    /// Off (the default) must show exactly what the daemon reports, however many
    /// refreshes have been seen.
    func testOffPassesRawRatesThrough() {
        var history = TorrentSpeedHistory()
        XCTAssertFalse(history.isEnabled)
        for (down, up) in [(100, 7), (900, 3), (5, 1_000)] as [(Int64, Int64)] {
            let t = torrent(down: down, up: up)
            history.observe([t])
            XCTAssertEqual(history.rates(for: t), .init(down: down, up: up))
        }
    }

    func testOnAveragesTheLastThreeRefreshes() {
        var history = TorrentSpeedHistory(isEnabled: true)
        let samples: [Int64] = [300, 600, 900, 1_200]
        let expected: [Int64] = [300, 450, 600, 900]   // 1 sample, 2, then the newest 3
        for (down, average) in zip(samples, expected) {
            let t = torrent(down: down, up: down * 2)
            history.observe([t])
            XCTAssertEqual(history.rates(for: t), .init(down: average, up: average * 2))
        }
    }

    func testTorrentsAreTrackedSeparatelyAndDroppedWhenGone() {
        var history = TorrentSpeedHistory(isEnabled: true)
        history.observe([torrent("aa", down: 100), torrent("bb", down: 1_000)])
        history.observe([torrent("aa", down: 300)])
        XCTAssertEqual(history.rates(for: torrent("aa", down: 300)).down, 200)
        // "bb" missed a refresh, so it starts over from its current rate.
        let back = torrent("bb", down: 50)
        history.observe([back])
        XCTAssertEqual(history.rates(for: back).down, 50)
    }

    func testResetStartsOver() {
        var history = TorrentSpeedHistory(isEnabled: true)
        history.observe([torrent(down: 1_000)])
        history.reset()
        XCTAssertEqual(history.rates(for: torrent(down: 10)).down, 10)
        history.observe([torrent(down: 10)])
        XCTAssertEqual(history.rates(for: torrent(down: 10)).down, 10)
    }

    func testExtremeRatesDoNotOverflow() {
        var history = TorrentSpeedHistory(isEnabled: true)
        for _ in 0..<3 { history.observe([torrent(down: .max, up: .max)]) }
        XCTAssertEqual(history.rates(for: torrent(down: .max, up: .max)), .init(down: .max, up: .max))
    }
}
