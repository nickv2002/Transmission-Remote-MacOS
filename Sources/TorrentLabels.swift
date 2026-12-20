import Foundation

/// Labels are free-form tags the daemon stores per torrent (Transmission 3.00+, RPC 16).
/// This is the Foundation-only logic: parsing what the user typed, counting for the
/// sidebar, and planning an add/remove as the fewest `torrent-set` calls.
enum TorrentLabels {
    enum Change: Equatable, Sendable {
        case add(String)
        case remove(String)
    }

    /// One `torrent-set`: these torrents end up with exactly these labels.
    struct Write: Equatable, Sendable {
        let labels: [String]
        let hashes: [String]
    }

    /// The label Transmission would store for `input`: trimmed, and never empty. Commas
    /// and control characters are refused: the daemon would split or mangle them.
    static func normalized(_ input: String) -> String? {
        let name = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !name.contains(","),
              !name.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }) else { return nil }
        return name
    }

    /// How many torrents carry each label.
    static func counts(in lists: some Sequence<[String]>) -> [String: Int] {
        var counts: [String: Int] = [:]
        for labels in lists { for label in Set(labels) { counts[label, default: 0] += 1 } }
        return counts
    }

    static func counts(in torrents: [Torrent]) -> [String: Int] { counts(in: torrents.lazy.map(\.labels)) }

    /// The writes that apply `change`, one per distinct resulting list, skipping torrents
    /// that already match. Order inside a list is kept; an added label goes last.
    static func plan(_ change: Change, for torrents: [(hash: String, labels: [String])]) -> [Write] {
        var writes: [[String]: [String]] = [:]
        var order: [[String]] = []
        for (hash, current) in torrents where !hash.isEmpty {
            var labels = current
            switch change {
            case .add(let label): if labels.contains(label) { continue } else { labels.append(label) }
            case .remove(let label): if !labels.contains(label) { continue } else { labels.removeAll { $0 == label } }
            }
            if writes[labels] == nil { order.append(labels) }
            writes[labels, default: []].append(hash)
        }
        return order.map { Write(labels: $0, hashes: writes[$0] ?? []) }
    }
}
