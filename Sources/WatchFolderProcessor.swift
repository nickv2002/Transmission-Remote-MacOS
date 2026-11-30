import CryptoKit
import Foundation

protocol WatchFolderClient: Sendable {
    func addWatchedTorrent(_ metainfo: Data, infoHash: String, downloadDir: String) async throws
}

/// One serialized worker. Config changes invalidate pending work but let a sent
/// RPC finish against its original profile so its acknowledgement can be saved.
actor WatchFolderProcessor {
    typealias Connect = @Sendable (ServerConfig) async throws -> any WatchFolderClient

    private struct Target: Sendable {
        let settings: WatchFolderSettings
        let server: ServerConfig
    }

    private struct Receipt: Codable, Hashable {
        let serverID: UUID
        let digest: String
    }

    static var defaultReceiptURL: URL {
        if let override = PreferencesStore.overrideStoreURL {
            return override.deletingPathExtension().appendingPathExtension("watch-folder-receipts.json")
        }
        return PreferencesStore.supportDirectory.appendingPathComponent("watch-folder-receipts.json")
    }

    private let receiptURL: URL
    private let pollInterval: Duration?
    private let connect: Connect
    private let onReceiptAvailabilityChanged: @Sendable (Bool) -> Void
    private var revision: UInt64?
    private var generation = UUID()
    private var target: Target?
    private var client: (any WatchFolderClient)?
    private var previousDirectory: WatchFolderFiles.Identity?
    private var previous: [Data: WatchFolderFiles.Snapshot] = [:]
    private var settled: [Data: WatchFolderFiles.Snapshot] = [:]
    private var receipts: Set<Receipt>?
    private var receiptsAreReadable = true
    private var receiptsNeedSaving = false
    private var scanning = false
    private var addInFlight = false
    private var stopWaiters: [CheckedContinuation<Void, Never>] = []
    private var worker: Task<Void, Never>?
    private var delay: Task<Void, Never>?

    init(receiptURL: URL = defaultReceiptURL, pollInterval: Duration? = .seconds(3),
         connect: @escaping Connect = WatchFolderProcessor.connectToProfile,
         onReceiptAvailabilityChanged: @escaping @Sendable (Bool) -> Void = { _ in }) {
        self.receiptURL = receiptURL
        self.pollInterval = pollInterval
        self.connect = connect
        self.onReceiptAvailabilityChanged = onReceiptAvailabilityChanged
    }

    func update(config: AppConfig, revision: UInt64) {
        let settings = config.watchFolder
        let next: Target?
        if settings.enabled, settings.hasValidPaths, let id = settings.serverID, let server = config.server(id: id) {
            next = Target(settings: settings, server: server)
        } else {
            next = nil
        }
        setTarget(next, revision: revision)
    }

    var isWatching: Bool { target != nil }

    func stop(revision: UInt64) async {
        if let current = self.revision, revision <= current { return }
        setTarget(nil, revision: revision)
        if addInFlight {
            await withCheckedContinuation { stopWaiters.append($0) }
        }
        saveReceiptsIfNeeded()
    }

    private func setTarget(_ next: Target?, revision: UInt64) {
        if let current = self.revision, revision <= current { return }
        self.revision = revision
        if next == nil, target == nil { return }
        if let next, let target, next.settings == target.settings,
           !next.server.requiresReconnect(from: target.server) { return }
        target = next
        generation = UUID()
        client = nil
        previousDirectory = nil
        previous.removeAll()
        settled.removeAll()
        if next == nil { setReceiptAvailability(true) }
        delay?.cancel()
        if worker == nil, next != nil, let pollInterval {
            worker = Task { [weak self] in
                guard let self else { return }
                await self.run(interval: pollInterval)
            }
        }
    }

    private func run(interval: Duration) async {
        defer { worker = nil }
        while target != nil {
            let currentGeneration = generation
            await scanOnce()
            guard target != nil, !Task.isCancelled else { return }
            if currentGeneration != generation { continue }
            let sleeper = Task<Void, Never> { _ = try? await Task.sleep(for: interval) }
            delay = sleeper
            await sleeper.value
            delay = nil
        }
    }

    func scanOnce() async {
        guard !scanning, let target, !Task.isCancelled else { return }
        scanning = true
        defer { scanning = false }

        saveReceiptsIfNeeded()
        guard loadReceiptsIfNeeded() else { return }
        let currentGeneration = generation
        let directory = WatchFolderFiles.Directory(path: target.settings.localFolder)
        if previousDirectory != directory?.identity {
            previous.removeAll()
            settled.removeAll()
        }
        previousDirectory = directory?.identity
        guard let directory else { return }
        let candidates = directory.scan()
        let old = previous
        previous = Dictionary(candidates.map { (Data($0.name.utf8), $0.snapshot) },
                              uniquingKeysWith: { first, _ in first })
        settled = settled.filter { previous[$0.key] == $0.value }
        for (name, snapshot) in candidates {
            guard generation == currentGeneration, directory.isCurrent, !Task.isCancelled else { return }
            let key = Data(name.utf8)
            guard old[key] == snapshot, settled[key] != snapshot,
                  let data = directory.read(name, expecting: snapshot) else { continue }
            guard let infoHash = try? TorrentMetainfo.automaticAddInfoHash(data) else {
                settled[key] = snapshot
                continue
            }
            let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            let receipt = Receipt(serverID: target.server.id, digest: digest)
            guard receipts?.contains(receipt) == false else {
                settled[key] = snapshot
                continue
            }

            let available: any WatchFolderClient
            if let client {
                available = client
            } else {
                guard let connected = try? await connect(target.server), generation == currentGeneration,
                      !Task.isCancelled else { return }
                client = connected
                available = connected
            }
            guard directory.isCurrent else { return }
            guard directory.snapshot(named: name) == snapshot else { continue }

            do {
                addInFlight = true
                defer {
                    addInFlight = false
                    for waiter in stopWaiters { waiter.resume() }
                    stopWaiters.removeAll()
                }
                try await available.addWatchedTorrent(data, infoHash: infoHash, downloadDir: target.settings.downloadDir)
                receipts?.insert(receipt)
                receiptsNeedSaving = true
                saveReceiptsIfNeeded()
                if generation == currentGeneration { settled[key] = snapshot }
            } catch {
                guard generation == currentGeneration, !Task.isCancelled else { return }
                // A rejected file is still queued. Let independent files proceed.
                if let error = error as? TransmissionError {
                    switch error {
                    case .rpcError, .decodingFailed, .httpError(413): break
                    default:
                        client = nil
                        return
                    }
                }
            }
        }
    }

    private func loadReceiptsIfNeeded() -> Bool {
        if receipts != nil { return true }
        do {
            let data = try Data(contentsOf: receiptURL)
            receipts = Set(try JSONDecoder().decode([Receipt].self, from: data))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            receipts = []
        } catch {
            setReceiptAvailability(false)
            return false
        }
        setReceiptAvailability(true)
        return true
    }

    private func setReceiptAvailability(_ available: Bool) {
        guard receiptsAreReadable != available else { return }
        receiptsAreReadable = available
        onReceiptAvailabilityChanged(available)
    }

    private func saveReceiptsIfNeeded() {
        guard receiptsNeedSaving, let receipts else { return }
        do {
            let ordered = receipts.sorted {
                ($0.serverID.uuidString, $0.digest) < ($1.serverID.uuidString, $1.digest)
            }
            let data = try JSONEncoder().encode(ordered)
            try FileManager.default.createDirectory(at: receiptURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: receiptURL, options: .atomic)
            receiptsNeedSaving = false
        } catch {
            // Keep the acknowledged receipts in memory and retry persistence.
        }
    }

    private static func connectToProfile(_ server: ServerConfig) async throws -> any WatchFolderClient {
        let preferred = TestIsolation.isActive ? nil : LastGoodHostStore.read(for: server, defaults: .standard)
        let reachable = await ConnectionResolver.firstToRespond(
            server.connectionCandidates, preferred: preferred, headStart: 0.15
        ) { candidate in
            guard let probe = try? TransmissionClient(server: candidate, timeout: 5),
                  (try? await probe.fetchSession()) != nil else { return nil as ServerConfig? }
            return candidate
        }
        guard let reachable else { throw TransmissionError.connectionFailed(String(localized: "The watch folder server is unavailable.")) }
        return try TransmissionClient(server: reachable, timeout: 30)
    }
}
