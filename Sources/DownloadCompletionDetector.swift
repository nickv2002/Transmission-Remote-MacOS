import Foundation

/// Observes successive snapshots for the active profile only. Unobservable
/// torrents and connection gaps break the baseline.
struct DownloadCompletionDetector {
    private var profileID: UUID?
    private var previous: [String: TorrentCompletionSample] = [:]

    mutating func observe(_ samples: [TorrentCompletionSample], profileID: UUID) -> [String] {
        if self.profileID != profileID {
            previous.removeAll()
            self.profileID = profileID
        }

        var next: [String: TorrentCompletionSample] = [:]
        next.reserveCapacity(samples.count)
        var completed: [String] = []
        for sample in samples {
            let hash = sample.hashString.lowercased()
            guard !hash.isEmpty, next[hash] == nil,
                  let metadata = sample.metadataPercentComplete, (0...1).contains(metadata),
                  sample.status != TorrentStatus.checkWait.rawValue, sample.status != TorrentStatus.checking.rawValue,
                  let downloaded = sample.downloadedEver, downloaded >= 0 else { continue }
            if metadata == 1 {
                guard sample.sizeWhenDone > 0, sample.leftUntilDone >= 0,
                      sample.leftUntilDone <= sample.sizeWhenDone else { continue }
            }
            next[hash] = sample
            guard metadata == 1, sample.leftUntilDone == 0,
                  let prior = previous[hash], let priorDownloaded = prior.downloadedEver,
                  downloaded > priorDownloaded else { continue }
            // A selection edit can make leftUntilDone zero without a download.
            // A known magnet can finish both metadata and payload between polls.
            if prior.metadataPercentComplete != 1 ||
                (prior.leftUntilDone > 0 && sample.sizeWhenDone >= prior.sizeWhenDone) {
                completed.append(sample.name)
            }
        }
        previous = next
        return completed
    }
}
