import Foundation

/// The Down/Up speeds the torrent list shows. Off (the default) it passes the
/// daemon's rates through untouched; on, each torrent shows the average of its
/// last three list refreshes, so the numbers and the speed sort jump around less.
struct TorrentSpeedHistory {
    struct Rates: Equatable {
        let down: Int64
        let up: Int64
    }

    static let sampleCount = 3

    let isEnabled: Bool
    /// Newest last, at most `sampleCount`, keyed by info hash.
    private var samples: [String: [Rates]] = [:]
    /// The mean of each torrent's `samples`, worked out once per refresh because
    /// sorting and drawing read it many times.
    private var averages: [String: Rates] = [:]

    init(isEnabled: Bool = false) {
        self.isEnabled = isEnabled
    }

    /// Records one refresh. Torrents missing from it are forgotten, so the
    /// history follows the list (and an empty list clears it).
    mutating func observe(_ torrents: [Torrent]) {
        guard isEnabled else { return }
        var next: [String: [Rates]] = [:]
        var means: [String: Rates] = [:]
        next.reserveCapacity(torrents.count)
        means.reserveCapacity(torrents.count)
        for torrent in torrents where !torrent.hashString.isEmpty {
            let history = Array((samples[torrent.hashString] ?? []).suffix(Self.sampleCount - 1)) + [Self.raw(torrent)]
            next[torrent.hashString] = history
            means[torrent.hashString] = Self.mean(history)
        }
        samples = next
        averages = means
    }

    /// Forgets every sample, after a gap in refreshes (paused, reconnecting) that
    /// would otherwise average old speeds into new ones.
    mutating func reset() {
        samples = [:]
        averages = [:]
    }

    func rates(for torrent: Torrent) -> Rates {
        guard isEnabled, let average = averages[torrent.hashString] else { return Self.raw(torrent) }
        return average
    }

    private static func mean(_ history: [Rates]) -> Rates {
        // Widen before adding: a decoded rate can be any Int64.
        let count = Int128(history.count)
        let down = history.reduce(Int128(0)) { $0 + Int128($1.down) } / count
        let up = history.reduce(Int128(0)) { $0 + Int128($1.up) } / count
        return Rates(down: Int64(down), up: Int64(up))
    }

    private static func raw(_ torrent: Torrent) -> Rates {
        Rates(down: torrent.rateDownload, up: torrent.rateUpload)
    }
}
