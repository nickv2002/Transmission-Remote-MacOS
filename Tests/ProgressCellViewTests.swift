import AppKit
import Foundation
import Testing


@Suite("Progress bar cell and seeding ratio", .serialized)
@MainActor
struct ProgressCellViewTests {
    @Test func sessionInfoDecodesSeedRatioLimitInBothRPCDialects() throws {
        let legacyJSON = #"{"result":"success","arguments":{"version":"4.0.6","seedRatioLimited":true,"seedRatioLimit":2.5}}"#
        let legacy = try TransmissionRPCWire.decode(SessionInfo.self, from: Data(legacyJSON.utf8),
                                                    dialect: .legacy, method: "session-get", id: 1)
        #expect(legacy.arguments?.seedRatioLimited == true)
        #expect(legacy.arguments?.seedRatioLimit == 2.5)

        let modernJSON = #"{"jsonrpc":"2.0","id":1,"result":{"version":"4.1.3","seed_ratio_limited":true,"seed_ratio_limit":1.75}}"#
        let modern = try TransmissionRPCWire.decode(SessionInfo.self, from: Data(modernJSON.utf8),
                                                    dialect: .modern, method: "session-get", id: 1)
        #expect(modern.arguments?.seedRatioLimited == true)
        #expect(modern.arguments?.seedRatioLimit == 1.75)
    }

    @Test func seedingRatioProgressRespectsTorrentAndSessionLimits() {
        let limitedSession = SessionInfo(version: "4.1.3", seedRatioLimit: 2.0, seedRatioLimited: true)
        let unlimitedSession = SessionInfo(version: "4.1.3", seedRatioLimit: 2.0, seedRatioLimited: false)

        // Global mode uses the session limit only when enabled.
        let global = TorrentFactory.make([
            "status": TorrentStatus.seeding.rawValue,
            "seedRatioMode": SeedRatioMode.global.rawValue,
            "uploadRatio": 0.7,
        ])
        #expect(abs((global.seedingRatioProgress(session: limitedSession) ?? -1) - 0.35) < 1e-6)
        #expect(global.seedingRatioProgress(session: unlimitedSession) == nil)
        #expect(global.seedingRatioProgress(session: nil) == nil)

        // Per-torrent single mode uses its own limit regardless of session setting, clamped to 1.
        let single = TorrentFactory.make([
            "status": TorrentStatus.seeding.rawValue,
            "seedRatioMode": SeedRatioMode.single.rawValue,
            "seedRatioLimit": 1.5,
            "uploadRatio": 2.4,
        ])
        #expect(single.seedingRatioProgress(session: unlimitedSession) == 1.0)

        // Unlimited mode never shows a secondary ratio overlay.
        let unlimited = TorrentFactory.make([
            "status": TorrentStatus.seeding.rawValue,
            "seedRatioMode": SeedRatioMode.unlimited.rawValue,
            "seedRatioLimit": 1.5,
            "uploadRatio": 0.5,
        ])
        #expect(unlimited.seedingRatioProgress(session: limitedSession) == nil)

        // Non-seeding or errored torrents do not show a seeding ratio overlay.
        let downloading = TorrentFactory.make([
            "status": TorrentStatus.downloading.rawValue,
            "seedRatioMode": SeedRatioMode.single.rawValue,
            "seedRatioLimit": 2.0,
            "uploadRatio": 0.5,
        ])
        #expect(downloading.seedingRatioProgress(session: limitedSession) == nil)

        let errored = TorrentFactory.make([
            "status": TorrentStatus.seeding.rawValue,
            "seedRatioMode": SeedRatioMode.single.rawValue,
            "seedRatioLimit": 2.0,
            "uploadRatio": 0.5,
            "error": 2,
            "errorString": "Tracker timeout",
        ])
        #expect(errored.seedingRatioProgress(session: limitedSession) == nil)
    }

    @Test func slimFirstFetchSuppressesSeedingOverlayUntilRatioModeArrives() throws {
        // Strictly restrict payload to Torrent.firstFetchFields (which omits seedRatioMode/seedRatioLimit).
        let slimPayload: [String: Any] = [
            "id": 42, "name": "Slim ISO", "status": TorrentStatus.seeding.rawValue,
            "isFinished": false, "percentDone": 1.0, "totalSize": 1000, "sizeWhenDone": 1000,
            "leftUntilDone": 0, "rateDownload": 0, "rateUpload": 512, "eta": -1,
            "uploadRatio": 1.0, "downloadDir": "/downloads", "error": 0, "errorString": "",
            "addedDate": 1_700_000_000, "hashString": "deadbeef", "queuePosition": 0,
            "bandwidthPriority": 0, "recheckProgress": 0.0,
        ]
        #expect(Set(slimPayload.keys) == Set(Torrent.firstFetchFields))
        let data = try JSONSerialization.data(withJSONObject: slimPayload)
        let torrent = try JSONDecoder().decode(Torrent.self, from: data)
        let limitedSession = SessionInfo(version: "4.1.3", seedRatioLimit: 2.0, seedRatioLimited: true)
        #expect(torrent.seedingRatioProgress(session: limitedSession) == nil)
    }

    @Test func progressColorMatchesStatusIconColorway() {
        let controller = MainWindowController(config: .default)
        defer { controller.window?.close() }

        #expect(controller.progressColor(for: TorrentFactory.make(["status": TorrentStatus.downloading.rawValue])) == .controlAccentColor)
        #expect(controller.progressColor(for: TorrentFactory.make(["status": TorrentStatus.checking.rawValue])) == .systemOrange)
        #expect(controller.progressColor(for: TorrentFactory.make(["status": TorrentStatus.seeding.rawValue])) == .systemGreen)
        #expect(controller.progressColor(for: TorrentFactory.make(["status": TorrentStatus.stopped.rawValue, "isFinished": true, "percentDone": 1.0])) == .systemGray)
        #expect(controller.progressColor(for: TorrentFactory.make(["status": TorrentStatus.stopped.rawValue])) == .systemGray)
        #expect(controller.progressColor(for: TorrentFactory.make(["status": TorrentStatus.downloadWait.rawValue])) == .systemGray)
        #expect(controller.progressColor(for: TorrentFactory.make(["status": TorrentStatus.checkWait.rawValue])) == .systemGray)
        #expect(controller.progressColor(for: TorrentFactory.make(["status": TorrentStatus.seedWait.rawValue, "percentDone": 1.0])) == .systemGray)
        #expect(controller.progressColor(for: TorrentFactory.make(["status": TorrentStatus.seeding.rawValue, "error": 3, "errorString": "Disk full"])) == .systemRed)
    }

    @Test func progressCellConfiguresReusesAndAdaptsToEmphasizedSelection() throws {
        let cell = ProgressCellView(frame: NSRect(x: 0, y: 0, width: 100, height: 22))
        cell.layoutSubtreeIfNeeded()

        cell.configure(fraction: 1.0, color: .systemGreen, ratioProgress: 0.4)
        #expect(cell.fraction == 1.0)
        #expect(cell.fillColor == .systemGreen)
        #expect(cell.ratioProgress == 0.4)
        #expect(cell.textField?.stringValue == Formatters.percent(1.0, precise: true))
        #expect(cell.textField?.textColor == .labelColor)
        let indicator = try #require(cell.subviews.first { $0.accessibilityRole() == .progressIndicator })
        #expect(indicator.accessibilityValue() as? String == "100%, seeding ratio 40%")

        cell.backgroundStyle = .emphasized
        #expect(cell.textField?.textColor == .alternateSelectedControlTextColor)

        // Reuse clears the previous seeding ratio overlay, VoiceOver suffix, and updates text precision.
        cell.configure(fraction: 0.523, color: .controlAccentColor)
        #expect(cell.ratioProgress == nil)
        #expect(cell.fillColor == .controlAccentColor)
        #expect(cell.textField?.stringValue == Formatters.percent(0.523, precise: true))
        #expect(cell.textField?.textColor == .alternateSelectedControlTextColor)
        #expect(indicator.accessibilityValue() as? String == Formatters.percent(0.523, precise: false))

        // Narrow cell drops decimal place.
        cell.frame = NSRect(x: 0, y: 0, width: 44, height: 22)
        cell.layoutSubtreeIfNeeded()
        #expect(cell.textField?.stringValue == Formatters.percent(0.523, precise: false))

        cell.backgroundStyle = .normal
        #expect(cell.textField?.textColor == .labelColor)
    }

    @Test func turningRatioProgressOffHidesItAndSkipsItsFields() throws {
        var config = AppConfig.default
        let controller = MainWindowController(config: config)
        defer { controller.window?.close() }
        controller.refresh.onTorrents?([
            TorrentFactory.make(["status": TorrentStatus.seeding.rawValue, "percentDone": 1.0,
                                 "seedRatioMode": SeedRatioMode.single.rawValue,
                                 "seedRatioLimit": 2.0, "uploadRatio": 0.5]),
        ])
        let column = try #require(controller.tableView.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier("progress")))
        func cell() throws -> ProgressCellView {
            try #require(controller.tableView(controller.tableView, viewFor: column, row: 0) as? ProgressCellView)
        }
        #expect(try cell().ratioProgress == nil)
        #expect(!controller.refresh.fieldGroups.contains(.ratioLimit))

        config.showSeedRatioProgress = true
        controller.applyConfig(config)
        #expect(try cell().ratioProgress == 0.25)
        #expect(controller.refresh.fieldGroups.contains(.ratioLimit))
    }

    @Test func ratioProgressSettingDefaultsOffAndRoundTrips() throws {
        let missing = try JSONDecoder().decode(AppConfig.self, from: Data("{}".utf8))
        #expect(!missing.showSeedRatioProgress)
        var editor = SettingsEditor(.default)
        let on = editor.setShowSeedRatioProgress(true)
        #expect(editor.save().showSeedRatioProgress)
        #expect(try PreferencesStore.decode(PreferencesStore.encode(on)).showSeedRatioProgress)
    }
}
