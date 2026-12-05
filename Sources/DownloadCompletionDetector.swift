import Foundation

/// The fields `DownloadCompletionDetector` reads, from either the regular list
/// poll (`Torrent.completionSample`) or the small poll that runs while the main
/// window is minimized (`TransmissionClient.fetchTorrentCompletionSamples`).
struct TorrentCompletionSample: Decodable, Sendable, Equatable {
    let name: String
    let hashString: String
    let status: Int
    let metadataPercentComplete: Double?
    let sizeWhenDone: Int64
    let leftUntilDone: Int64
    let downloadedEver: Int64?

    fileprivate enum CodingKeys: String, CodingKey, CaseIterable {
        case name, hashString, status, metadataPercentComplete, sizeWhenDone, leftUntilDone, downloadedEver
    }

    static let fields = CodingKeys.allCases.map(\.rawValue)

    struct Arguments: RowSpelledResult, Sendable {
        let torrents: [TorrentCompletionSample]
    }
}

extension TorrentCompletionSample {
    init(from decoder: Decoder) throws {
        let c = try decoder.rowContainer(keyedBy: CodingKeys.self)
        self.init(name: try c.decode(String.self, forKey: .name),
                  hashString: try c.decodeIfPresent(String.self, forKey: .hashString) ?? "",
                  status: try c.decode(Int.self, forKey: .status),
                  metadataPercentComplete: try c.decodeIfPresent(Double.self, forKey: .metadataPercentComplete),
                  sizeWhenDone: try c.decode(Int64.self, forKey: .sizeWhenDone),
                  leftUntilDone: try c.decode(Int64.self, forKey: .leftUntilDone),
                  downloadedEver: try c.decodeIfPresent(Int64.self, forKey: .downloadedEver))
    }
}

extension Torrent {
    var completionSample: TorrentCompletionSample {
        TorrentCompletionSample(name: name, hashString: hashString, status: statusRaw,
                                metadataPercentComplete: metadataPercentComplete, sizeWhenDone: sizeWhenDone,
                                leftUntilDone: leftUntilDone, downloadedEver: downloadedEver)
    }
}

/// Finds torrents that just finished downloading, by comparing each refresh with
/// the one before. Only a real download counts: verifying data already on disk,
/// unticking the files still missing, or a torrent that was already complete when
/// first seen never does. A torrent it couldn't read last time (missing fields,
/// checking) has no baseline, so it can't fire until it's been seen twice.
struct DownloadCompletionDetector {
    struct Completion: Equatable, Sendable {
        let name: String
        let hashString: String
    }

    private var serverID: UUID?
    /// Last refresh's unfinished torrents, by lowercased hash: only they can
    /// finish next time, and on a big seeding server they're a handful.
    private var previous: [String: TorrentCompletionSample] = [:]

    /// Records one refresh of `serverID` and returns what finished since the last
    /// one. A different server starts over.
    mutating func observe(_ samples: [TorrentCompletionSample], serverID: UUID) -> [Completion] {
        if self.serverID != serverID {
            previous.removeAll()
            self.serverID = serverID
        }
        var next: [String: TorrentCompletionSample] = [:]
        var completed: [Completion] = []
        var reported = Set<String>()
        for sample in samples {
            guard !sample.hashString.isEmpty,
                  let metadata = sample.metadataPercentComplete, (0...1).contains(metadata),
                  sample.status != TorrentStatus.checkWait.rawValue, sample.status != TorrentStatus.checking.rawValue,
                  let downloaded = sample.downloadedEver, downloaded >= 0 else { continue }
            // Until a magnet has its metadata, its sizes mean nothing.
            if metadata == 1 {
                guard sample.sizeWhenDone > 0, (0...sample.sizeWhenDone).contains(sample.leftUntilDone) else { continue }
            }
            guard metadata == 1, sample.leftUntilDone == 0 else {
                next[sample.hashString.lowercased()] = sample
                continue
            }
            guard !previous.isEmpty else { continue }
            let hash = sample.hashString.lowercased()
            guard let prior = previous[hash], let priorDownloaded = prior.downloadedEver,
                  downloaded > priorDownloaded, reported.insert(hash).inserted else { continue }
            // Unticking the missing files also zeroes leftUntilDone, but shrinks
            // sizeWhenDone. A magnet can get its metadata and finish between polls.
            if prior.metadataPercentComplete != 1 || sample.sizeWhenDone >= prior.sizeWhenDone {
                completed.append(Completion(name: sample.name, hashString: sample.hashString))
            }
        }
        previous = next
        return completed
    }
}
