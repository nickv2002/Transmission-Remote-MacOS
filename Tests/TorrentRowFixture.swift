import Foundation

/// Generated `torrent-get` rows covering every field the app reads, in either
/// dialect's spelling.
enum TorrentRowFixture {
    static let requestID = 7

    static func legacy(_ index: Int) -> [String: Any] {
        let host = "tracker\(index % 20).example.org"
        let trackerStats: [[String: Any]] = (0..<3).map { tier in
            ["id": tier, "announce": "https://\(host)/\(tier)/announce", "announceState": 1,
             "hasAnnounced": true, "hasScraped": true, "lastAnnounceSucceeded": true,
             "lastAnnounceResult": "Success", "lastScrapeSucceeded": true, "lastScrapeResult": "",
             "nextAnnounceTime": 1_700_000_000 + index, "seederCount": 12, "leecherCount": 3]
        }
        return [
            "id": index + 1, "name": "A reasonably long torrent name, release \(index) [1080p]",
            "status": index % 7, "isFinished": index % 2 == 0, "percentDone": 0.5, "totalSize": 4_000_000_000,
            "sizeWhenDone": 3_900_000_000, "leftUntilDone": 1_000, "rateDownload": 1234, "rateUpload": 4321,
            "eta": 600, "uploadRatio": 1.25, "downloadDir": "/downloads/complete/folder\(index % 10)",
            "errorString": "tracker warning", "error": 1, "hashString": String(format: "%040x", index),
            "queuePosition": index, "bandwidthPriority": 1, "recheckProgress": 0.25,
            "trackers": (0..<3).map { ["announce": "https://\(host)/\($0)/announce"] },
            "trackerStats": trackerStats, "peersSendingToUs": 2, "peersGettingFromUs": 4, "peersConnected": 6,
            "uploadedEver": 5_000_000, "downloadedEver": 6_000_000, "seedRatioLimit": 2.5, "seedRatioMode": 1,
            "addedDate": 1_600_000_000 + index, "doneDate": 1_600_000_500, "activityDate": 1_600_001_000,
            "comment": "Created for testing; see https://example.org/details/\(index)",
        ]
    }

    static func response(_ rows: [[String: Any]], dialect: TransmissionRPCWire.Dialect) throws -> Data {
        let object: [String: Any]
        switch dialect {
        case .legacy: object = ["result": "success", "arguments": ["torrents": rows]]
        case .modern: object = ["jsonrpc": "2.0", "id": requestID, "result": ["torrents": rows.map(modern)]]
        }
        return try JSONSerialization.data(withJSONObject: object)
    }

    /// Respells a legacy row's keys, including those of its nested arrays.
    static func modern(_ row: [String: Any]) -> [String: Any] {
        Dictionary(uniqueKeysWithValues: row.map { key, value in
            (TransmissionRPCWire.modernRowNames[key] ?? key, (value as? [[String: Any]]).map { $0.map(modern) } ?? value)
        })
    }
}
