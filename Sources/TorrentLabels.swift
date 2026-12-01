import Foundation

/// Transmission compares the original UTF-8 tokens, including their case and
/// Unicode spelling. Swift String equality considers canonical equivalents equal.
struct TorrentLabel: Codable, Hashable, Sendable {
    let name: String

    init(_ name: String) { self.name = name }

    init(from decoder: Decoder) throws {
        self.init(try decoder.singleValueContainer().decode(String.self))
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(name)
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.name.utf8.elementsEqual(rhs.name.utf8)
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(name.utf8.count)
        for byte in name.utf8 { hasher.combine(byte) }
    }
}

struct TorrentLabelEntry: Decodable, Sendable {
    let hashString: String
    let labels: [TorrentLabel]?
}

enum TorrentLabelAction: Sendable {
    case add(String)
    case remove(TorrentLabel)
}

enum TorrentLabelEditError: Error, Equatable {
    case invalidLabel
    case unsupported
    case selectionChanged
    case incomplete(verified: Int, requested: Int)
}

protocol TorrentLabelService: Sendable {
    func fetchSession() async throws -> SessionInfo
    func fetchTorrentLabels(hashes: [String]) async throws -> [TorrentLabelEntry]
    func setTorrentLabels(_ labels: [TorrentLabel], hashes: [String]) async throws
}

@MainActor
enum TorrentLabelEditor {
    private static let daemonWhitespace = CharacterSet(charactersIn: " \t\n\r\u{0B}\u{0C}")
    private static let comma = UInt8(ascii: ",")

    private struct Batch {
        let labels: [TorrentLabel]
        var hashes: [String]
    }

    static func newLabel(from input: String) -> TorrentLabel? {
        let name = input.trimmingCharacters(in: daemonWhitespace)
        guard !name.isEmpty, !name.utf8.contains(comma),
              !name.utf8.contains(where: { $0 < 32 || $0 == 127 }) else {
            return nil
        }
        return TorrentLabel(name)
    }

    @discardableResult
    static func apply(_ action: TorrentLabelAction, service: any TorrentLabelService, hashes: [String],
                      isCurrent: @MainActor @Sendable () -> Bool) async throws -> Int {
        let requested = Array(Set(hashes)).sorted()
        guard !requested.isEmpty, requested.allSatisfy({ !$0.isEmpty }) else { throw TorrentLabelEditError.selectionChanged }

        let update: ([TorrentLabel]) -> [TorrentLabel]
        switch action {
        case .add(let raw):
            guard let label = newLabel(from: raw) else { throw TorrentLabelEditError.invalidLabel }
            update = { $0.contains(label) ? $0 : $0 + [label] }
        case .remove(let label):
            update = { $0.filter { $0 != label } }
        }

        var verified = 0
        var expected: [String: [TorrentLabel]] = [:]
        func requireCurrent() throws {
            guard !Task.isCancelled, isCurrent() else {
                if !expected.isEmpty { throw TorrentLabelEditError.incomplete(verified: verified, requested: requested.count) }
                throw TorrentLabelEditError.selectionChanged
            }
        }

        func snapshot(_ hashes: [String]) async throws -> [String: [TorrentLabel]] {
            let rows = try await service.fetchTorrentLabels(hashes: hashes)
            try requireCurrent()
            guard rows.count == hashes.count, Set(rows.map(\.hashString)) == Set(hashes) else {
                throw TorrentLabelEditError.selectionChanged
            }
            var result: [String: [TorrentLabel]] = [:]
            for row in rows {
                guard let labels = row.labels else { throw TorrentLabelEditError.unsupported }
                result[row.hashString] = labels
            }
            return result
        }

        try requireCurrent()
        let session = try await service.fetchSession()
        try requireCurrent()
        guard session.supportsLabels else { throw TorrentLabelEditError.unsupported }

        let initial = try await snapshot(requested)
        let pending = batches(for: requested, current: initial, update: update)
        verified = requested.count - pending.reduce(0) { $0 + $1.hashes.count }
        var candidates = pending.reversed().map(\.hashes)

        do {
            while let hashes = candidates.popLast() {
                try requireCurrent()
                let current = try await snapshot(hashes)
                let changes = batches(for: hashes, current: current, update: update)
                verified += hashes.count - changes.reduce(0) { $0 + $1.hashes.count }
                guard let batch = changes.first else { continue }
                // A fresh read can split one planned write. The other groups
                // need their own fresh snapshot after this write has finished.
                candidates.append(contentsOf: changes.dropFirst().reversed().map(\.hashes))
                // Writing the entire list would make Transmission trim or
                // deduplicate unusual values obtained from another client.
                guard isRoundTripSafe(batch.labels) else { continue }
                for hash in batch.hashes { expected[hash] = batch.labels }
                try await service.setTorrentLabels(batch.labels, hashes: batch.hashes)
            }
        } catch {
            // A transport error can follow a committed write. Check the
            // requests already sent before reporting partial completion.
            if expected.isEmpty { throw error }
        }

        var changed = 0
        if !expected.isEmpty {
            do {
                try requireCurrent()
                let readback = try await service.fetchTorrentLabels(hashes: expected.keys.sorted())
                try requireCurrent()
                let actual = Dictionary(grouping: readback, by: \.hashString)
                changed = expected.filter { hash, labels in
                    guard let rows = actual[hash], rows.count == 1 else { return false }
                    return rows[0].labels == labels
                }.count
                verified += changed
            } catch {
                throw TorrentLabelEditError.incomplete(verified: verified, requested: requested.count)
            }
        }

        guard verified == requested.count else {
            throw TorrentLabelEditError.incomplete(verified: verified, requested: requested.count)
        }
        return changed
    }

    private static func batches(for hashes: [String], current: [String: [TorrentLabel]],
                                update: ([TorrentLabel]) -> [TorrentLabel]) -> [Batch] {
        var result: [Batch] = []
        var index: [[TorrentLabel]: Int] = [:]
        for hash in hashes {
            guard let before = current[hash] else { continue }
            let after = update(before)
            guard before != after else { continue }
            if let existing = index[after] {
                result[existing].hashes.append(hash)
            } else {
                index[after] = result.count
                result.append(Batch(labels: after, hashes: [hash]))
            }
        }
        return result
    }

    private static func isRoundTripSafe(_ labels: [TorrentLabel]) -> Bool {
        Set(labels).count == labels.count && labels.allSatisfy { label in
            !label.name.isEmpty && !label.name.utf8.contains(comma) && !label.name.utf8.contains(0)
                && label.name.utf8.elementsEqual(label.name.trimmingCharacters(in: daemonWhitespace).utf8)
        }
    }
}
