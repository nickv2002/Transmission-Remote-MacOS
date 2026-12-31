import CoreFoundation
import Foundation
import Synchronization

/// Converts only documented RPC field names at the boundary. The app's models
/// continue to use the original Transmission names in both dialects.
enum TransmissionRPCWire {
    enum Dialect: Sendable {
        case modern, legacy
    }

    private enum Method: String {
        case sessionGet = "session-get", sessionSet = "session-set", sessionStats = "session-stats"
        case torrentGet = "torrent-get", torrentSet = "torrent-set", torrentAdd = "torrent-add"
        case torrentRemove = "torrent-remove", torrentRename = "torrent-rename-path", torrentLocation = "torrent-set-location"
        case torrentStart = "torrent-start", torrentStartNow = "torrent-start-now", torrentStop = "torrent-stop"
        case torrentVerify = "torrent-verify", torrentReannounce = "torrent-reannounce"
        case queueTop = "queue-move-top", queueUp = "queue-move-up", queueDown = "queue-move-down", queueBottom = "queue-move-bottom"
        case freeSpace = "free-space", portTest = "port-test"
        case blocklistUpdate = "blocklist-update"
        case groupGet = "group-get", groupSet = "group-set"

        // Every supported method uses this spelling rule. Field names have
        // protocol exceptions, so those use the explicitly scoped maps below.
        var modernName: String { rawValue.replacingOccurrences(of: "-", with: "_") }
    }

    private struct ModernResponse {
        enum Payload {
            case result([String: Any])
            case error(code: Int)
        }

        let id: Int
        let payload: Payload

        init(_ object: [String: Any]) throws {
            guard object["jsonrpc"] as? String == "2.0", let id = TransmissionRPCWire.integer(object["id"]),
                  (object["result"] == nil) != (object["error"] == nil) else {
                throw TransmissionError.decodingFailed("invalid JSON-RPC response")
            }
            self.id = id
            if let result = object["result"] as? [String: Any] {
                payload = .result(result)
            } else if let error = object["error"] as? [String: Any],
                      let code = TransmissionRPCWire.integer(error["code"]), error["message"] is String {
                // The message and data can contain URLs, paths or credentials.
                payload = .error(code: code)
            } else {
                throw TransmissionError.decodingFailed("invalid JSON-RPC result or error")
            }
        }
    }

    static func encode(method: String, arguments: [String: Any], dialect: Dialect, id: Int) throws -> Data {
        switch dialect {
        case .legacy:
            return try JSONSerialization.data(withJSONObject: ["method": method, "arguments": arguments])
        case .modern:
            guard let method = Method(rawValue: method) else {
                throw TransmissionError.decodingFailed("unsupported RPC method")
            }
            let params = modernParameters(arguments, method: method)
            return try JSONSerialization.data(withJSONObject: [
                "jsonrpc": "2.0", "id": id, "method": method.modernName, "params": params,
            ])
        }
    }

    static func decode<Arguments: Decodable>(_ type: Arguments.Type, from data: Data, dialect: Dialect,
                                             method: String, id: Int,
                                             userInfo: [CodingUserInfoKey: any Sendable] = [:]) throws -> RPCResponse<Arguments> {
        if case .legacy = dialect {
            let response: RPCResponse<Arguments>
            let decoder = JSONDecoder()
            decoder.userInfo = userInfo
            decoder.userInfo[rowNamesKey] = RowNames([:])
            do { response = try decoder.decode(RPCResponse<Arguments>.self, from: data) }
            catch { throw TransmissionError.decodingFailed(error.localizedDescription) }
            guard response.result == "success" else { throw TransmissionError.rpcError(response.result) }
            return response
        }

        // The poll's list is the one large response, so it skips the rewrite below.
        if method == Method.torrentGet.rawValue, type is any RowSpelledResult.Type,
           let arguments = decodeInOnePass(type, from: data, id: id, userInfo: userInfo) {
            return RPCResponse(result: "success", arguments: arguments)
        }

        guard let method = Method(rawValue: method), let object = object(from: data) else {
            throw TransmissionError.decodingFailed("invalid JSON-RPC response")
        }
        let response = try ModernResponse(object)
        guard response.id == id else { throw TransmissionError.decodingFailed("mismatched JSON-RPC response ID") }
        switch response.payload {
        case .error(let code):
            throw TransmissionError.rpcError(errorDetail(code: code))
        case .result(let result):
            do {
                let normalized = canonicalResult(result, method: method)
                let data = try JSONSerialization.data(withJSONObject: normalized)
                let arguments = try JSONDecoder().decode(type, from: data)
                return RPCResponse(result: "success", arguments: arguments)
            } catch {
                throw TransmissionError.decodingFailed("invalid JSON-RPC result")
            }
        }
    }

    private struct Reply<Result: Decodable>: Decodable {
        let jsonrpc: String
        let id: Int
        let result: Result
        let hasError: Bool

        private enum CodingKeys: CodingKey { case jsonrpc, id, result, error }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            jsonrpc = try c.decode(String.self, forKey: .jsonrpc)
            id = try c.decode(Int.self, forKey: .id)
            result = try c.decode(Result.self, forKey: .result)
            hasError = c.contains(.error)
        }
    }

    /// For a `RowSpelledResult`. Nil on any failure, which then takes the general
    /// path and gets its error there; that path also owns the full envelope
    /// rules (`ModernResponse`), so keep the two in step. Internal so a test can
    /// tell this path from the fallback.
    static func decodeInOnePass<Result: Decodable>(_ type: Result.Type, from data: Data, id: Int,
                                                   userInfo: [CodingUserInfoKey: any Sendable] = [:]) -> Result? {
        let decoder = JSONDecoder()
        decoder.userInfo = userInfo
        decoder.userInfo[rowNamesKey] = RowNames(modernRowNames)
        guard let reply = try? decoder.decode(Reply<Result>.self, from: data),
              reply.jsonrpc == "2.0", reply.id == id, !reply.hasError else { return nil }
        return reply.result
    }

    fileprivate static let rowNamesKey = CodingUserInfoKey(rawValue: "TransmissionRPCWire.rowNames")!

    /// Use only the error code, never the daemon's message or data.
    private static func errorDetail(code: Int) -> String {
        switch code {
        case -32700: String(localized: "invalid JSON in the request")
        case -32600: String(localized: "invalid RPC request")
        case -32601: String(localized: "unsupported RPC method")
        case -32602: String(localized: "invalid request parameters")
        case -32603: String(localized: "internal server error")
        case 1: String(localized: "tracker changes were rejected")
        case 2: String(localized: "invalid tracker list")
        case 3: String(localized: "an absolute path on the server is required")
        case 4: String(localized: "unrecognized torrent data or magnet link")
        case 5: String(localized: "system error on the server")
        case 6: String(localized: "file index out of range")
        case 7: String(localized: "piece index out of range")
        case 8: String(localized: "the server’s HTTP request failed")
        case 9: String(localized: "invalid .torrent data")
        default: "JSON-RPC (\(code))"
        }
    }

    /// The exact response observed when an older daemon receives session_get.
    /// The transport has already verified a successful HTTP status.
    static func isLegacyProbeRejection(_ data: Data) -> Bool {
        guard let reply = object(from: data), reply.count == 2,
              reply["result"] as? String == "method name not recognized",
              let arguments = reply["arguments"] as? [String: Any] else { return false }
        return arguments.isEmpty
    }

    private static func object(from data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    private static func integer(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              !isFloatingPoint(number) else { return nil }
        return Int(number.stringValue)
    }

    private static func isFloatingPoint(_ number: NSNumber) -> Bool {
        ["f", "d"].contains(String(cString: number.objCType))
    }

    // The maps list only different spellings. Unchanged protocol fields and
    // dynamic data (URLs, paths, group names, and labels) never get renamed.
    private static let sessionFields = [
        "alt-speed-down": "alt_speed_down", "alt-speed-up": "alt_speed_up", "alt-speed-enabled": "alt_speed_enabled",
        "alt-speed-time-begin": "alt_speed_time_begin", "alt-speed-time-end": "alt_speed_time_end",
        "alt-speed-time-day": "alt_speed_time_day", "alt-speed-time-enabled": "alt_speed_time_enabled",
        "anti-brute-force-enabled": "anti_brute_force_enabled", "anti-brute-force-threshold": "anti_brute_force_threshold",
        "blocklist-enabled": "blocklist_enabled", "blocklist-url": "blocklist_url", "blocklist-size": "blocklist_size",
        "cache-size-mb": "cache_size_mib", "default-trackers": "default_trackers",
        "dht-enabled": "dht_enabled", "download-dir": "download_dir",
        "download-queue-enabled": "download_queue_enabled", "download-queue-size": "download_queue_size",
        "idle-seeding-limit": "idle_seeding_limit", "idle-seeding-limit-enabled": "idle_seeding_limit_enabled",
        "incomplete-dir": "incomplete_dir", "incomplete-dir-enabled": "incomplete_dir_enabled", "lpd-enabled": "lpd_enabled",
        "peer-limit-global": "peer_limit_global", "peer-limit-per-torrent": "peer_limit_per_torrent",
        "peer-port": "peer_port", "peer-port-random-on-start": "peer_port_random_on_start",
        "pex-enabled": "pex_enabled", "port-forwarding-enabled": "port_forwarding_enabled",
        "queue-stalled-enabled": "queue_stalled_enabled", "queue-stalled-minutes": "queue_stalled_minutes",
        "rename-partial-files": "rename_partial_files",
        "rpc-version": "rpc_version", "rpc-version-semver": "rpc_version_semver", "rpc-version-minimum": "rpc_version_minimum",
        "script-torrent-added-enabled": "script_torrent_added_enabled", "script-torrent-added-filename": "script_torrent_added_filename",
        "script-torrent-done-enabled": "script_torrent_done_enabled", "script-torrent-done-filename": "script_torrent_done_filename",
        "script-torrent-done-seeding-enabled": "script_torrent_done_seeding_enabled",
        "script-torrent-done-seeding-filename": "script_torrent_done_seeding_filename",
        "seed-queue-enabled": "seed_queue_enabled", "seed-queue-size": "seed_queue_size",
        "seedRatioLimit": "seed_ratio_limit", "seedRatioLimited": "seed_ratio_limited",
        "speed-limit-down": "speed_limit_down", "speed-limit-down-enabled": "speed_limit_down_enabled",
        "speed-limit-up": "speed_limit_up", "speed-limit-up-enabled": "speed_limit_up_enabled",
        "start-added-torrents": "start_added_torrents", "trash-original-torrent-files": "trash_original_torrent_files",
        "utp-enabled": "utp_enabled",
    ]

    private static let torrentFields = [
        "activityDate": "activity_date", "addedDate": "added_date", "bandwidthPriority": "bandwidth_priority",
        "doneDate": "done_date", "downloadDir": "download_dir", "downloadLimit": "download_limit",
        "downloadLimited": "download_limited", "downloadedEver": "downloaded_ever", "errorString": "error_string",
        "fileStats": "file_stats", "hashString": "hash_string", "honorsSessionLimits": "honors_session_limits",
        "isFinished": "is_finished", "leftUntilDone": "left_until_done", "maxConnectedPeers": "max_connected_peers",
        "metadataPercentComplete": "metadata_percent_complete", "peersConnected": "peers_connected",
        "peersGettingFromUs": "peers_getting_from_us", "peersSendingToUs": "peers_sending_to_us",
        "percentDone": "percent_done", "pieceCount": "piece_count", "pieceSize": "piece_size",
        "queuePosition": "queue_position", "rateDownload": "rate_download", "rateUpload": "rate_upload",
        "recheckProgress": "recheck_progress", "secondsSeeding": "seconds_seeding",
        "seedIdleLimit": "seed_idle_limit", "seedIdleMode": "seed_idle_mode", "seedRatioLimit": "seed_ratio_limit",
        "seedRatioMode": "seed_ratio_mode", "sizeWhenDone": "size_when_done", "totalSize": "total_size",
        "trackerList": "tracker_list", "trackerStats": "tracker_stats", "uploadLimit": "upload_limit",
        "uploadLimited": "upload_limited", "uploadRatio": "upload_ratio", "uploadedEver": "uploaded_ever",
    ]

    private static let fileFields = ["bytesCompleted": "bytes_completed"]

    private static let peerFields = [
        "clientName": "client_name", "flagStr": "flag_str", "isDownloadingFrom": "is_downloading_from",
        "isEncrypted": "is_encrypted", "isIncoming": "is_incoming", "isUTP": "is_utp",
        "isUploadingTo": "is_uploading_to", "rateToClient": "rate_to_client", "rateToPeer": "rate_to_peer",
    ]

    private static let trackerFields = [
        "announceState": "announce_state", "hasAnnounced": "has_announced", "hasScraped": "has_scraped",
        "lastAnnounceResult": "last_announce_result", "lastAnnounceSucceeded": "last_announce_succeeded",
        "lastScrapeResult": "last_scrape_result", "lastScrapeSucceeded": "last_scrape_succeeded",
        "leecherCount": "leecher_count", "nextAnnounceTime": "next_announce_time", "seederCount": "seeder_count",
    ]

    private static let limitFields = [
        "honorsSessionLimits": "honors_session_limits",
        "speed-limit-down": "speed_limit_down", "speed-limit-down-enabled": "speed_limit_down_enabled",
        "speed-limit-up": "speed_limit_up", "speed-limit-up-enabled": "speed_limit_up_enabled",
    ]

    private static let addFields = [
        "download-dir": "download_dir", "files-wanted": "files_wanted", "files-unwanted": "files_unwanted",
        "priority-low": "priority_low", "priority-normal": "priority_normal", "priority-high": "priority_high",
        "bandwidthPriority": "bandwidth_priority",
    ]

    private static let torrentSetFields = [
        "peer-limit": "peer_limit", "files-wanted": "files_wanted", "files-unwanted": "files_unwanted",
        "priority-low": "priority_low", "priority-normal": "priority_normal", "priority-high": "priority_high",
        "bandwidthPriority": "bandwidth_priority", "downloadLimit": "download_limit", "downloadLimited": "download_limited",
        "honorsSessionLimits": "honors_session_limits", "seedIdleLimit": "seed_idle_limit", "seedIdleMode": "seed_idle_mode",
        "seedRatioLimit": "seed_ratio_limit", "seedRatioMode": "seed_ratio_mode", "trackerList": "tracker_list",
        "uploadLimit": "upload_limit", "uploadLimited": "upload_limited",
    ]

    private static let statsPeriods = ["current-stats": "current_stats", "cumulative-stats": "cumulative_stats"]
    private static let statsCounters = [
        "downloadedBytes": "downloaded_bytes", "uploadedBytes": "uploaded_bytes",
        "filesAdded": "files_added", "secondsActive": "seconds_active",
    ]

    /// Legacy → modern spelling for a torrent row and its trackers.
    private static let modernRowNames = torrentFields.merging(trackerFields) { first, _ in first }

    private static func modernParameters(_ arguments: [String: Any], method: Method) -> [String: Any] {
        var params = arguments
        switch method {
        case .sessionGet:
            if let fields = params["fields"] as? [String] { params["fields"] = fields.map { sessionFields[$0] ?? $0 } }
        case .sessionSet:
            params = encodeFields(params, names: sessionFields)
            if params["encryption"] as? String == "tolerated" { params["encryption"] = "allowed" }
        case .torrentGet:
            if let fields = params["fields"] as? [String] { params["fields"] = fields.map { torrentFields[$0] ?? $0 } }
            if params["ids"] as? String == "recently-active" { params["ids"] = "recently_active" }
        case .torrentSet: params = encodeFields(params, names: torrentSetFields)
        case .torrentAdd: params = encodeFields(params, names: addFields)
        case .torrentRemove: params = encodeFields(params, names: ["delete-local-data": "delete_local_data"])
        case .groupGet: params = encodeFields(params, names: ["group": "name"])
        case .groupSet: params = encodeFields(params, names: limitFields)
        default: break
        }
        return params
    }

    private static func canonicalResult(_ result: [String: Any], method: Method) -> [String: Any] {
        switch method {
        case .sessionGet:
            var session = readFields(result, names: sessionFields)
            if session["encryption"] as? String == "allowed" { session["encryption"] = "tolerated" }
            if let units = session["units"] as? [String: Any] {
                session["units"] = readFields(units, names: ["speed-bytes": "speed_bytes"])
            }
            return normalizeSpeedLimits(session)
        case .torrentGet:
            var response = result
            if let torrents = result["torrents"] as? [[String: Any]] {
                response["torrents"] = torrents.map { row in
                    var torrent = readFields(row, names: torrentFields)
                    for (key, fields) in [("files", fileFields), ("fileStats", fileFields),
                                          ("peers", peerFields), ("trackerStats", trackerFields)] {
                        if let items = torrent[key] as? [[String: Any]] {
                            torrent[key] = items.map { readFields($0, names: fields) }
                        }
                    }
                    return torrent
                }
            }
            return response
        case .torrentAdd:
            let names = ["torrent-added": "torrent_added", "torrent-duplicate": "torrent_duplicate"]
            var add = readFields(result, names: names)
            for key in names.keys {
                if let entry = add[key] as? [String: Any] { add[key] = readFields(entry, names: ["hashString": "hash_string"]) }
            }
            return add
        case .groupGet:
            var response = result
            if let groups = result["group"] as? [[String: Any]] {
                response["group"] = groups.map { normalizeSpeedLimits(readFields($0, names: limitFields)) }
            }
            return response
        case .sessionStats:
            var stats = readFields(result, names: statsPeriods)
            for period in statsPeriods.keys {
                if let totals = stats[period] as? [String: Any] { stats[period] = readFields(totals, names: statsCounters) }
            }
            return stats
        case .blocklistUpdate: return readFields(result, names: ["blocklist-size": "blocklist_size"])
        case .portTest: return readFields(result, names: ["port-is-open": "port_is_open"])
        case .freeSpace: return readFields(result, names: ["size-bytes": "size_bytes"])
        default: return result
        }
    }

    private static func encodeFields(_ fields: [String: Any], names: [String: String]) -> [String: Any] {
        var result = fields
        for (legacy, modern) in names {
            if let value = result.removeValue(forKey: legacy) { result[modern] = value }
        }
        return result
    }

    private static func readFields(_ fields: [String: Any], names: [String: String]) -> [String: Any] {
        var result = fields
        for (legacy, modern) in names { result[legacy] = result.removeValue(forKey: modern) }
        return result
    }

    /// Transmission 4.1.0 returned fractional kB/s values for session and group
    /// limits. Writes still use integers; 4.1.1 restored truncation on reads.
    private static func normalizeSpeedLimits(_ fields: [String: Any]) -> [String: Any] {
        var normalized = fields
        for key in ["speed-limit-down", "speed-limit-up"] {
            if let number = fields[key] as? NSNumber, isFloatingPoint(number),
               number.doubleValue >= 0, let whole = Int(exactly: number.doubleValue.rounded(.towardZero)) {
                normalized[key] = whole
            }
        }
        return normalized
    }
}

/// How the response being decoded names its row fields.
private final class RowNames: Sendable {
    /// App spelling → this dialect's.
    let names: [String: String]
    /// Column of each field, once a table's header row has been read.
    let columns = Mutex<[String: Int]?>(nil)

    init(_ names: [String: String]) { self.names = names }
}

/// A row's fields, looked up under the spelling of the response being decoded.
/// The row is an object, or an array when the daemon sent a table.
struct RPCRowContainer<Key: CodingKey> {
    private enum Base {
        case object(KeyedDecodingContainer<StringCodingKey>)
        case table(RPCTableRow)
    }

    private let base: Base
    private let names: [String: String]

    fileprivate init(_ decoder: Decoder, isTableRow: Bool) throws {
        let info = decoder.userInfo[TransmissionRPCWire.rowNamesKey] as? RowNames
        names = info?.names ?? [:]
        if isTableRow, let columns = info?.columns.withLock({ $0 }) {
            base = .table(RPCTableRow(values: try decoder.unkeyedContainer(), columns: columns))
        } else {
            base = .object(try decoder.container(keyedBy: StringCodingKey.self))
        }
    }

    private func name(_ key: Key) -> StringCodingKey {
        StringCodingKey(names[key.stringValue] ?? key.stringValue)
    }

    // The concrete overloads matter: through the generic ones alone, even legacy
    // list decoding was about 1.6x slower.
    func decodeIfPresent(_ type: Bool.Type, forKey key: Key) throws -> Bool? {
        switch base {
        case .object(let row): try row.decodeIfPresent(type, forKey: name(key))
        case .table(let row): try row.seek(name(key)) ? row.values.decodeIfPresent(type) : nil
        }
    }

    func decodeIfPresent(_ type: Int.Type, forKey key: Key) throws -> Int? {
        switch base {
        case .object(let row): try row.decodeIfPresent(type, forKey: name(key))
        case .table(let row): try row.seek(name(key)) ? row.values.decodeIfPresent(type) : nil
        }
    }

    func decodeIfPresent(_ type: Int64.Type, forKey key: Key) throws -> Int64? {
        switch base {
        case .object(let row): try row.decodeIfPresent(type, forKey: name(key))
        case .table(let row): try row.seek(name(key)) ? row.values.decodeIfPresent(type) : nil
        }
    }

    func decodeIfPresent(_ type: Double.Type, forKey key: Key) throws -> Double? {
        switch base {
        case .object(let row): try row.decodeIfPresent(type, forKey: name(key))
        case .table(let row): try row.seek(name(key)) ? row.values.decodeIfPresent(type) : nil
        }
    }

    func decodeIfPresent(_ type: String.Type, forKey key: Key) throws -> String? {
        switch base {
        case .object(let row): try row.decodeIfPresent(type, forKey: name(key))
        case .table(let row): try row.seek(name(key)) ? row.values.decodeIfPresent(type) : nil
        }
    }

    func decodeIfPresent<T: Decodable>(_ type: T.Type, forKey key: Key) throws -> T? {
        switch base {
        case .object(let row): try row.decodeIfPresent(type, forKey: name(key))
        case .table(let row): try row.seek(name(key)) ? row.values.decodeIfPresent(type) : nil
        }
    }

    func decode(_ type: Int.Type, forKey key: Key) throws -> Int { try required(decodeIfPresent(type, forKey: key), key) }
    func decode(_ type: Int64.Type, forKey key: Key) throws -> Int64 { try required(decodeIfPresent(type, forKey: key), key) }
    func decode(_ type: Double.Type, forKey key: Key) throws -> Double { try required(decodeIfPresent(type, forKey: key), key) }
    func decode(_ type: String.Type, forKey key: Key) throws -> String { try required(decodeIfPresent(type, forKey: key), key) }

    /// `known` stands in for a field the response left out.
    func decode(_ type: Int.Type, forKey key: Key, or known: Int?) throws -> Int { try required(decodeIfPresent(type, forKey: key) ?? known, key) }
    func decode(_ type: Int64.Type, forKey key: Key, or known: Int64?) throws -> Int64 { try required(decodeIfPresent(type, forKey: key) ?? known, key) }
    func decode(_ type: Double.Type, forKey key: Key, or known: Double?) throws -> Double { try required(decodeIfPresent(type, forKey: key) ?? known, key) }
    func decode(_ type: String.Type, forKey key: Key, or known: String?) throws -> String { try required(decodeIfPresent(type, forKey: key) ?? known, key) }

    private func required<T>(_ value: T?, _ key: Key) throws -> T {
        guard let value else {
            throw DecodingError.keyNotFound(key, .init(codingPath: [], debugDescription: "missing row field"))
        }
        return value
    }
}

/// One array row of a table. Reads run forward, so fields asked for in column
/// order cost one pass; going back starts the row over.
private final class RPCTableRow {
    var values: UnkeyedDecodingContainer
    private let start: UnkeyedDecodingContainer
    private let columns: [String: Int]

    init(values: UnkeyedDecodingContainer, columns: [String: Int]) {
        self.values = values
        start = values
        self.columns = columns
    }

    /// Moves to the field's column; false when the table doesn't have it.
    func seek(_ name: StringCodingKey) throws -> Bool {
        guard let column = columns[name.stringValue] else { return false }
        if column < values.currentIndex { values = start }
        while values.currentIndex < column { _ = try values.superDecoder() }
        return true
    }
}

extension Decoder {
    /// Use in place of `container(keyedBy:)` for a row of a `RowSpelledResult`.
    func rowContainer<Key: CodingKey>(keyedBy _: Key.Type) throws -> RPCRowContainer<Key> {
        try RPCRowContainer(self, isTableRow: true)
    }

    /// The same for an object nested inside a row; those are never tables.
    func nestedRowContainer<Key: CodingKey>(keyedBy _: Key.Type) throws -> RPCRowContainer<Key> {
        try RPCRowContainer(self, isTableRow: false)
    }
}

/// `torrent-get` rows that read their fields through `Decoder.rowContainer`, so
/// they can be decoded straight from either dialect's spelling, and from objects
/// or the smaller table format (a header row of field names, then arrays).
protocol RowSpelledResult: Decodable {}

struct TorrentRows<Row: Decodable & Sendable>: RowSpelledResult, Sendable {
    let torrents: [Row]
    /// Ids removed lately; only in a "recently-active" reply.
    let removed: [Int]?

    private enum CodingKeys: CodingKey { case torrents, removed }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        removed = try container.decodeIfPresent([Int].self, forKey: .removed)
        guard let info = decoder.userInfo[TransmissionRPCWire.rowNamesKey] as? RowNames,
              var rows = try? container.nestedUnkeyedContainer(forKey: .torrents), !rows.isAtEnd,
              let header = try? rows.decode([String].self) else {
            torrents = try container.decode([Row].self, forKey: .torrents)
            return
        }
        info.columns.withLock { $0 = Dictionary(zip(header, 0...), uniquingKeysWith: { first, _ in first }) }
        var torrents: [Row] = []
        torrents.reserveCapacity(rows.count.map { $0 - 1 } ?? 0)
        while !rows.isAtEnd { torrents.append(try rows.decode(Row.self)) }
        self.torrents = torrents
    }
}

struct StringCodingKey: CodingKey {
    let stringValue: String
    var intValue: Int? { nil }
    init(_ string: String) { stringValue = string }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
}
