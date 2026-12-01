/// The three most recent list samples for each torrent in a single connection.
struct TorrentSpeedHistory {
    struct Rates: Equatable {
        let down: Int64
        let up: Int64
    }

    private struct TorrentKey: Hashable {
        let id: Int
        let hash: String

        init(_ torrent: Torrent) {
            id = torrent.id
            hash = torrent.hashString
        }
    }

    private struct Samples {
        let newest: Rates
        let previous: Rates?
        let average: Rates

        init(_ rates: Rates, after last: Samples?) {
            newest = rates
            previous = last?.newest
            guard let last else {
                average = rates
                return
            }
            let oldest = last.previous
            let count: Int128 = oldest == nil ? 2 : 3
            // Widen before adding since decoded rates occupy all of Int64.
            let down = Int128(rates.down) + Int128(last.newest.down) + Int128(oldest?.down ?? 0)
            let up = Int128(rates.up) + Int128(last.newest.up) + Int128(oldest?.up ?? 0)
            average = Rates(down: Int64(down / count), up: Int64(up / count))
        }
    }

    private var samples: [TorrentKey: Samples] = [:]
    var isEmpty: Bool { samples.isEmpty }

    mutating func observe(_ torrents: [Torrent]) {
        var current: [TorrentKey: Samples] = [:]
        current.reserveCapacity(torrents.count)
        for torrent in torrents where !torrent.hashString.isEmpty {
            let key = TorrentKey(torrent)
            let rates = Rates(down: torrent.rateDownload, up: torrent.rateUpload)
            current[key] = Samples(rates, after: samples[key])
        }
        samples = current
    }

    func rates(for torrent: Torrent) -> Rates {
        samples[TorrentKey(torrent)]?.average ?? Rates(down: torrent.rateDownload, up: torrent.rateUpload)
    }
}
