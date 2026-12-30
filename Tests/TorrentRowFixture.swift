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
            "addedDate": 1_600_000_000 + index, "doneDate": 1_600_000_500, "activityDate": 1_600_001_000, "secondsSeeding": 7200,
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

    /// The same rows in the daemon's table format: one header row, then arrays.
    static func table(_ rows: [[String: Any]], columns: [String], dialect: TransmissionRPCWire.Dialect) throws -> Data {
        let rows = dialect == .modern ? rows.map(modern) : rows
        let columns = dialect == .modern ? columns.map { modernNames[$0] ?? $0 } : columns
        let torrents: [[Any]] = [columns] + rows.map { row in columns.map { row[$0] ?? NSNull() } }
        let object: [String: Any] = switch dialect {
        case .legacy: ["result": "success", "arguments": ["torrents": torrents]]
        case .modern: ["jsonrpc": "2.0", "id": requestID, "result": ["torrents": torrents]]
        }
        return try JSONSerialization.data(withJSONObject: object)
    }

    static func decode(_ data: Data, dialect: TransmissionRPCWire.Dialect) throws -> [Torrent] {
        let reply = try TransmissionRPCWire.decode(TorrentListArguments.self, from: data, dialect: dialect,
                                                   method: "torrent-get", id: requestID)
        return reply.arguments?.torrents ?? []
    }

    /// The daemon's JSON-RPC 2.0 spellings, written out here rather than read
    /// from the app's table so that a wrong entry there fails a test.
    private static let modernNames = [
        "activityDate": "activity_date", "addedDate": "added_date", "bandwidthPriority": "bandwidth_priority",
        "doneDate": "done_date", "downloadDir": "download_dir", "downloadedEver": "downloaded_ever",
        "errorString": "error_string", "hashString": "hash_string", "isFinished": "is_finished",
        "leftUntilDone": "left_until_done", "peersConnected": "peers_connected",
        "peersGettingFromUs": "peers_getting_from_us", "peersSendingToUs": "peers_sending_to_us",
        "percentDone": "percent_done", "queuePosition": "queue_position", "rateDownload": "rate_download",
        "rateUpload": "rate_upload", "recheckProgress": "recheck_progress", "secondsSeeding": "seconds_seeding", "seedRatioLimit": "seed_ratio_limit",
        "seedRatioMode": "seed_ratio_mode", "sizeWhenDone": "size_when_done", "totalSize": "total_size",
        "trackerStats": "tracker_stats", "uploadRatio": "upload_ratio", "uploadedEver": "uploaded_ever",
        "announceState": "announce_state", "hasAnnounced": "has_announced", "hasScraped": "has_scraped",
        "lastAnnounceResult": "last_announce_result", "lastAnnounceSucceeded": "last_announce_succeeded",
        "lastScrapeResult": "last_scrape_result", "lastScrapeSucceeded": "last_scrape_succeeded",
        "leecherCount": "leecher_count", "nextAnnounceTime": "next_announce_time", "seederCount": "seeder_count",
    ]

    /// Respells a legacy row's keys, including those of its nested arrays.
    static func modern(_ row: [String: Any]) -> [String: Any] {
        Dictionary(uniqueKeysWithValues: row.map { key, value in
            (modernNames[key] ?? key, (value as? [[String: Any]]).map { $0.map(modern) } ?? value)
        })
    }
}
