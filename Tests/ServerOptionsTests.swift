import Foundation
import Testing

enum ServerOptionsFixtures {
    static var snapshot: ServerOptionsSnapshot {
        var values: [ServerOption: ServerOptionValue] = [:]
        for field in ServerOption.definitions {
            switch field.kind {
            case .boolean: values[field.key] = .bool(true)
            case .integer: values[field.key] = .int(100)
            case .decimal: values[field.key] = .decimal(2)
            case .directory, .scriptPath: values[field.key] = .string("/downloads")
            case .trackers: values[field.key] = .string("https://tracker.invalid/announce")
            case .blocklistURL: values[field.key] = .string("https://blocklist.invalid/list")
            case .transports: values[field.key] = .strings(["utp", "tcp"])
            case .encryption: values[field.key] = .string("preferred")
            case .time: values[field.key] = .int(540)
            case .days: values[field.key] = .int(127)
            }
        }
        values[.randomPort] = .bool(false)
        return ServerOptionsSnapshot(version: "4.1.4", values: values, rpcVersion: 19, rpcSemver: "6.0.1", blocklistSize: 23)
    }

    static func json(_ snapshot: ServerOptionsSnapshot) throws -> Data {
        var object = Dictionary(uniqueKeysWithValues: snapshot.values.map { ($0.key.rawValue, $0.value.jsonValue) })
        object["version"] = snapshot.version
        object["rpc-version"] = snapshot.rpcVersion
        object["rpc-version-semver"] = snapshot.rpcSemver
        object["blocklist-size"] = snapshot.blocklistSize
        object["future-setting"] = ["arbitrary": true]
        return try JSONSerialization.data(withJSONObject: object)
    }

    static func alternative(_ key: ServerOption) -> String {
        switch key.definition.kind {
        case .boolean: return key == .randomPort ? "true" : "false"
        case .integer: return "123"
        case .decimal: return "3.5"
        case .directory, .scriptPath: return "/downloads/Films with spaces/é"
        case .trackers: return "udp://tracker.invalid:80/announce\n\nhttps://tracker2.invalid/announce"
        case .blocklistURL: return "https://new.blocklist.invalid/list?format=plain"
        case .transports: return "tcp,utp"
        case .encryption: return "required"
        case .time: return "23:45"
        case .days: return "62"
        }
    }
}

@Suite("Server Options model")
struct ServerOptionsModelTests {
    @Test func schemaHasCurrentRPCParity() {
        #expect(ServerOption.allCases.count == 52)
        #expect(ServerOption.definitions.count == 52)
        #expect(Set(ServerOption.definitions.map(\.key)) == Set(ServerOption.allCases))
        #expect(ServerOption.Pane.allCases.map(\.rawValue) == ["Transfers", "Speed", "Network", "Advanced"])
    }

    @Test func decodesEveryFieldAndIgnoresUnknownFields() throws {
        let snapshot = ServerOptionsFixtures.snapshot
        let decoded = try JSONDecoder().decode(ServerOptionsSnapshot.self, from: ServerOptionsFixtures.json(snapshot))
        #expect(decoded == snapshot)
    }

    @Test func blocklistFieldsAreIndependentlyEditableAndCountIsOptionalReadOnly() throws {
        let decoder = JSONDecoder()
        let partial = try decoder.decode(ServerOptionsSnapshot.self,
                                         from: Data(#"{"version":"old","blocklist-enabled":false,"blocklist-size":"broken"}"#.utf8))
        var editor = ServerOptionsEditor(partial)
        #expect(editor.isEditable(.blocklistEnabled))
        #expect(!editor.supports(.blocklistURL))
        #expect(!editor.canUpdateBlocklist && partial.blocklistSize == nil)
        editor.set(.blocklistEnabled, text: "true")
        #expect(try editor.patch() == [.blocklistEnabled: .bool(true)])
        let urlOnly = try decoder.decode(ServerOptionsSnapshot.self,
                                         from: Data(#"{"version":"partial","blocklist-url":"https://example.test/list","blocklist-size":0}"#.utf8))
        #expect(ServerOptionsEditor(urlOnly).canUpdateBlocklist && urlOnly.blocklistSize == 0)
        var tooOld = urlOnly
        tooOld.rpcVersion = 4
        #expect(!ServerOptionsEditor(tooOld).canUpdateBlocklist)
        let negative = try decoder.decode(ServerOptionsSnapshot.self,
                                          from: Data(#"{"version":"test","blocklist-size":-5,"peer-port":1234}"#.utf8))
        #expect(negative.blocklistSize == nil)
        #expect(negative.values[.peerPort] == .int(1234))
    }

    @Test func blocklistURLTrimsOnlyEditsAndRejectsNonHTTPOrRelativeURLs() throws {
        var snapshot = ServerOptionsFixtures.snapshot
        snapshot.values[.blocklistEnabled] = .bool(false)
        var editor = ServerOptionsEditor(snapshot)
        let value = "HTTPS://Example.TEST/a%2Fz?q=One+Two#fragment"
        editor.set(.blocklistURL, text: "  \(value) \n")
        #expect(editor.isEditable(.blocklistURL))
        #expect(try editor.patch() == [.blocklistURL: .string(value)])
        for invalid in ["", "relative.txt", "file:///var/list", "ftp://example.test/file", "https:/missing", "https://", "https://x.test/a b"] {
            editor.set(.blocklistURL, text: invalid)
            do {
                _ = try editor.patch()
                Issue.record("Accepted an invalid blocklist URL")
            } catch let error as ServerOptionsError {
                #expect(error.fields == [.blocklistURL])
                #expect(error.message == "Enter an HTTP or HTTPS URL.")
            }
        }
        editor.set(.blocklistURL, text: "  https://blocklist.invalid/list ")
        #expect(!editor.hasPendingBlocklistChanges && editor.canUpdateBlocklist)
        #expect(try editor.patch().isEmpty)
    }

    @Test func untouchedEmptyOrLegacyBlocklistURLNeverBlocksOtherEdits() throws {
        for raw in ["", "ftp://legacy.invalid/list"] {
            var snapshot = ServerOptionsFixtures.snapshot
            snapshot.values[.blocklistURL] = .string(raw)
            var editor = ServerOptionsEditor(snapshot)
            #expect(!editor.canUpdateBlocklist)
            editor.set(.blocklistEnabled, text: "false")
            #expect(try editor.patch() == [.blocklistEnabled: .bool(false)])
        }
    }

    @Test(arguments: ServerOption.allCases)
    func eachSettingProducesOnlyItsIntendedWireChange(_ key: ServerOption) throws {
        var editor = ServerOptionsEditor(ServerOptionsFixtures.snapshot)
        if key == .utp {
            var old = ServerOptionsFixtures.snapshot
            old.values.removeValue(forKey: .transports)
            editor = ServerOptionsEditor(old)
        }
        editor.set(key, text: ServerOptionsFixtures.alternative(key))
        let patch = try editor.patch()
        #expect(Set(patch.keys) == [key])
        #expect(patch[key] != editor.baseline.values[key])
        let json = try JSONSerialization.data(withJSONObject: [key.rawValue: patch[key]!.jsonValue])
        #expect(!json.isEmpty)
    }

    @Test func noChangesProduceNoWrite() throws {
        let editor = ServerOptionsEditor(ServerOptionsFixtures.snapshot)
        #expect(!editor.isDirty)
        #expect(try editor.patch().isEmpty)
    }

    @Test func numericFormattingDoesNotCountAsAChange() throws {
        var editor = ServerOptionsEditor(ServerOptionsFixtures.snapshot)
        editor.set(.down, text: " 00100 ")
        editor.set(.ratio, text: "2.000")
        #expect(!editor.isDirty)
        #expect(try editor.patch().isEmpty)
    }

    @Test func missingAndNullFieldsRemainUnsupported() throws {
        let data = Data(#"{"version":"2.9","download-dir":"/data","cache-size-mb":null}"#.utf8)
        let snapshot = try JSONDecoder().decode(ServerOptionsSnapshot.self, from: data)
        var editor = ServerOptionsEditor(snapshot)
        #expect(editor.supports(.downloadDir))
        #expect(!editor.supports(.cacheSize))
        #expect(!editor.supports(.downEnabled))
        editor.set(.downEnabled, text: "true")
        #expect(try editor.patch().isEmpty)
    }

    @Test(arguments: [
        #"{"version":"4","speed-limit-down":"100"}"#,
        #"{"version":"4","speed-limit-down":true}"#,
        #"{"version":"4","speed-limit-down-enabled":1}"#,
        #"{"version":"4","speed-limit-down":1.5}"#,
        #"{"speed-limit-down":100}"#,
    ])
    func malformedResponsesFailWithoutInventingDefaults(_ json: String) {
        #expect(throws: (any Error).self) {
            try JSONDecoder().decode(ServerOptionsSnapshot.self, from: Data(json.utf8))
        }
    }

    @Test(arguments: ["", "-1", "3.5", "abc", "2147483648", "9999999999999999999999999", "10oops"])
    func rejectsInvalidIntegerInput(_ text: String) {
        var editor = ServerOptionsEditor(ServerOptionsFixtures.snapshot)
        editor.set(.down, text: text)
        #expect(throws: ServerOptionsError.self) { try editor.patch() }
    }

    @Test(arguments: ["0", "65536", "-1", "22.5"])
    func rejectsInvalidPort(_ text: String) {
        var editor = ServerOptionsEditor(ServerOptionsFixtures.snapshot)
        editor.set(.peerPort, text: text)
        #expect(throws: ServerOptionsError.self) { try editor.patch() }
    }

    @Test(arguments: ["nan", "inf", "-0.01", "1e999", "3oops"])
    func rejectsInvalidRatio(_ text: String) {
        var editor = ServerOptionsEditor(ServerOptionsFixtures.snapshot)
        editor.set(.ratio, text: text)
        #expect(throws: ServerOptionsError.self) { try editor.patch() }
    }

    @Test(arguments: ["24:00", "12:60", "9:30", "09:3", "abc", "12:00:00", "-1:00"])
    func rejectsInvalidTime(_ text: String) {
        var editor = ServerOptionsEditor(ServerOptionsFixtures.snapshot)
        editor.set(.scheduleBegin, text: text)
        #expect(throws: ServerOptionsError.self) { try editor.patch() }
    }

    @Test func midnightAndOvernightSchedulesUseMinutesAndDayMask() throws {
        var editor = ServerOptionsEditor(ServerOptionsFixtures.snapshot)
        editor.set(.scheduleBegin, text: "23:59")
        editor.set(.scheduleEnd, text: "00:00")
        editor.set(.scheduleDays, text: "65") // Sunday + Saturday
        let patch = try editor.patch()
        #expect(patch[.scheduleBegin] == .int(1439))
        #expect(patch[.scheduleEnd] == .int(0))
        #expect(patch[.scheduleDays] == .int(65))
    }

    @Test(arguments: ["0", "128", "-1"])
    func activeScheduleRequiresValidDays(_ text: String) {
        var editor = ServerOptionsEditor(ServerOptionsFixtures.snapshot)
        editor.set(.scheduleDays, text: text)
        #expect(throws: ServerOptionsError.self) { try editor.patch() }
    }

    @Test func enablingScheduleValidatesExistingCompanionValues() {
        var snapshot = ServerOptionsFixtures.snapshot
        snapshot.values[.scheduleEnabled] = .bool(false)
        snapshot.values[.scheduleDays] = .int(0)
        var editor = ServerOptionsEditor(snapshot)
        editor.set(.scheduleEnabled, text: "true")
        #expect(throws: ServerOptionsError.self) { try editor.patch() }
    }

    @Test func enablingIncompleteFolderRequiresPath() {
        var snapshot = ServerOptionsFixtures.snapshot
        snapshot.values[.incompleteEnabled] = .bool(false)
        snapshot.values[.incompleteDir] = .string("")
        var editor = ServerOptionsEditor(snapshot)
        editor.set(.incompleteEnabled, text: "true")
        #expect(throws: ServerOptionsError.self) { try editor.patch() }
    }

    @Test func inactiveValuesAreNotWrittenOrValidated() throws {
        var editor = ServerOptionsEditor(ServerOptionsFixtures.snapshot)
        editor.set(.scheduleBegin, text: "unfinished")
        editor.set(.scheduleEnabled, text: "false")
        #expect(try editor.patch() == [.scheduleEnabled: .bool(false)])
    }

    @Test func zeroSpeedAndZeroQueueAreValid() throws {
        var editor = ServerOptionsEditor(ServerOptionsFixtures.snapshot)
        editor.set(.down, text: "0")
        editor.set(.downloadQueue, text: "0")
        #expect(try editor.patch() == [.down: .int(0), .downloadQueue: .int(0)])
    }

    @Test func unknownEncryptionIsPreservedUntilExplicitlyEdited() throws {
        var snapshot = ServerOptionsFixtures.snapshot
        snapshot.values[.encryption] = .string("future-mode")
        var editor = ServerOptionsEditor(snapshot)
        editor.set(.down, text: "123")
        #expect(try editor.patch() == [.down: .int(123)])
    }

    @Test func remoteWindowsAndUnicodePathsArePreserved() throws {
        var editor = ServerOptionsEditor(ServerOptionsFixtures.snapshot)
        editor.set(.downloadDir, text: #"D:\Downloads\Música"#)
        #expect(try editor.patch()[.downloadDir] == .string(#"D:\Downloads\Música"#))
    }

    @Test func untouchedServerStringsNeverCreateEdits() throws {
        var snapshot = ServerOptionsFixtures.snapshot
        snapshot.values[.downloadDir] = .string("/data/folder with trailing space ")
        snapshot.values[.incompleteDir] = .string(" relative-folder")
        var editor = ServerOptionsEditor(snapshot)
        #expect(!editor.isDirty)
        #expect(try editor.patch().isEmpty)
        editor.set(.down, text: "200")
        #expect(try editor.patch() == [.down: .int(200)])
    }

    @Test func editedFolderPathsPreserveSignificantWhitespace() throws {
        var editor = ServerOptionsEditor(ServerOptionsFixtures.snapshot)
        editor.set(.downloadDir, text: "/data/folder ")
        editor.set(.incompleteDir, text: " relative-folder")
        #expect(try editor.patch() == [.downloadDir: .string("/data/folder "),
                                      .incompleteDir: .string(" relative-folder")])
    }

    @Test(arguments: ["", " \t ", "/data\n", "/data\r", "/data\0"])
    func invalidFolderPathsAreNotSilentlyCleaned(_ text: String) {
        var editor = ServerOptionsEditor(ServerOptionsFixtures.snapshot)
        editor.set(.downloadDir, text: text)
        #expect(throws: ServerOptionsError.self) { try editor.patch() }
    }

    @Test func unrelatedRemoteChangeIsPreserved() throws {
        var editor = ServerOptionsEditor(ServerOptionsFixtures.snapshot)
        editor.set(.down, text: "200")
        var latest = editor.baseline
        latest.values[.downloadDir] = .string("/someone-else")
        #expect(try editor.checkedPatch(against: latest) == [.down: .int(200)])
    }

    @Test func sameFieldConflictBlocksWrite() {
        var editor = ServerOptionsEditor(ServerOptionsFixtures.snapshot)
        editor.set(.down, text: "200")
        var latest = editor.baseline
        latest.values[.down] = .int(300)
        #expect(throws: ServerOptionsError.self) { try editor.checkedPatch(against: latest) }
    }

    @Test func alreadyAppliedChangeDoesNotWriteAgain() throws {
        var editor = ServerOptionsEditor(ServerOptionsFixtures.snapshot)
        editor.set(.down, text: "200")
        var latest = editor.baseline
        latest.values[.down] = .int(200)
        #expect(try editor.checkedPatch(against: latest).isEmpty)
    }

    @Test func disappearedCapabilityBlocksWrite() {
        var editor = ServerOptionsEditor(ServerOptionsFixtures.snapshot)
        editor.set(.down, text: "200")
        var latest = editor.baseline
        latest.values[.down] = nil
        #expect(throws: ServerOptionsError.self) { try editor.checkedPatch(against: latest) }
    }

    @Test func remotelyChangedEnableFlagBlocksDependentEdit() {
        var editor = ServerOptionsEditor(ServerOptionsFixtures.snapshot)
        editor.set(.down, text: "200")
        var latest = editor.baseline
        latest.values[.downEnabled] = .bool(false)
        #expect(throws: ServerOptionsError.self) { try editor.checkedPatch(against: latest) }
    }

    @Test func enablingWithRemotelyChangedPathBlocksWrite() {
        var snapshot = ServerOptionsFixtures.snapshot
        snapshot.values[.incompleteEnabled] = .bool(false)
        var editor = ServerOptionsEditor(snapshot)
        editor.set(.incompleteEnabled, text: "true")
        var latest = snapshot
        latest.values[.incompleteDir] = .string("/remote-change")
        #expect(throws: ServerOptionsError.self) { try editor.checkedPatch(against: latest) }
    }
}

actor OptionsStub: ServerOptionsService {
    var snapshot = ServerOptionsFixtures.snapshot
    var writes: [[ServerOption: ServerOptionValue]] = []
    var reads = 0
    var portTests = 0
    private(set) var blocklistUpdates = 0
    private var blocklistUpdateCount = 0
    private var blocklistAggregateAfterUpdate: Int? = 23
    private var rejectBlocklistUpdate = false
    var rejectWrite = false
    var ignoreWrite = false
    var failAfterWrite = false
    var ignoredKeys: Set<ServerOption> = []
    var failReadAt: Int?
    var delay: Duration = .zero

    func configure(rejectWrite: Bool = false, ignoreWrite: Bool = false, failReadAt: Int? = nil,
                   delay: Duration = .zero, failAfterWrite: Bool = false, ignoredKeys: Set<ServerOption> = []) {
        self.rejectWrite = rejectWrite
        self.ignoreWrite = ignoreWrite
        self.failReadAt = failReadAt
        self.delay = delay
        self.failAfterWrite = failAfterWrite
        self.ignoredKeys = ignoredKeys
    }
    func replace(_ snapshot: ServerOptionsSnapshot) { self.snapshot = snapshot }
    func fetchServerOptions() async throws -> ServerOptionsSnapshot {
        reads += 1
        if reads == failReadAt { throw ServerOptionsError(message: "Read failed") }
        if delay != .zero { try await Task.sleep(for: delay) }
        return snapshot
    }
    /// When on, decimals are stored at single-precision, as a daemon might keep them.
    var roundsDecimals = false
    func setRoundsDecimals(_ on: Bool) { roundsDecimals = on }

    func setServerOptions(_ changes: [ServerOption: ServerOptionValue]) async throws {
        writes.append(changes)
        if rejectWrite { throw ServerOptionsError(message: "Write failed") }
        let stored = roundsDecimals ? changes.mapValues(Self.singlePrecision) : changes
        if !ignoreWrite { snapshot.values.merge(stored.filter { !ignoredKeys.contains($0.key) }) { _, new in new } }
        if failAfterWrite { throw ServerOptionsError(message: "Response lost after write") }
    }
    func testPeerPort() async throws -> Bool { portTests += 1; return true }

    func configureBlocklistUpdate(count: Int, aggregate: Int?, reject: Bool = false) {
        blocklistUpdateCount = count
        blocklistAggregateAfterUpdate = aggregate
        rejectBlocklistUpdate = reject
    }

    func updateBlocklist() async throws -> Int {
        blocklistUpdates += 1
        if rejectBlocklistUpdate { throw TransmissionError.rpcError("Blocklist download failed") }
        snapshot.blocklistSize = blocklistAggregateAfterUpdate
        return blocklistUpdateCount
    }

    static func singlePrecision(_ value: ServerOptionValue) -> ServerOptionValue {
        if case .decimal(let number) = value { return .decimal(Double(Float(number))) }
        return value
    }
}

@Suite("Server Options decimals")
struct ServerOptionsDecimalTests {
    @Test func rendersFixedPointWithoutExponentOrLocale() {
        #expect(ServerDecimal.render(2.5) == "2.5")
        #expect(ServerDecimal.render(2.0) == "2")
        #expect(ServerDecimal.render(0.0) == "0")
        #expect(ServerDecimal.render(0.000001) == "0.000001")
        #expect(ServerDecimal.render(0.00001) == "0.00001")
        #expect(ServerDecimal.render(1234.75) == "1234.75")
        #expect(!ServerDecimal.render(1e-7).contains("e"))
    }

    @Test(arguments: [0.1, 1.5, 0.333333333, 12.25, 0.0000012])
    func renderedTextParsesBackToTheSameNumber(_ value: Double) {
        for separator in [".", ","] {
            let parsed = ServerDecimal.parse(ServerDecimal.render(value), localeSeparator: separator)
            #expect(parsed.map { abs($0 - value) < 1e-9 } == true)
        }
    }

    @Test func dotIsAlwaysTheDecimalPointEvenInCommaLocales() {
        #expect(ServerDecimal.parse("1.5", localeSeparator: ",") == 1.5)
        // "1.500" is 1.5, never 1500, even where "." is not the locale's separator.
        #expect(ServerDecimal.parse("1.500", localeSeparator: ",") == 1.5)
        #expect(ServerDecimal.parse("1.5", localeSeparator: ".") == 1.5)
    }

    @Test func localeSeparatorIsAcceptedWhenItIsTheOnlySeparator() {
        #expect(ServerDecimal.parse("1,5", localeSeparator: ",") == 1.5)
        #expect(ServerDecimal.parse("1,500", localeSeparator: ",") == 1.5)
        #expect(ServerDecimal.parse("0,25", localeSeparator: ",") == 0.25)
    }

    @Test(arguments: ["1,5", "1,500", "0,5"])
    func commaIsRejectedInDotLocales(_ text: String) {
        #expect(ServerDecimal.parse(text, localeSeparator: ".") == nil)
    }

    @Test func ambiguousOrGroupedInputIsRejected() {
        #expect(ServerDecimal.parse("1,000,000", localeSeparator: ",") == nil)
        #expect(ServerDecimal.parse("1.000,5", localeSeparator: ",") == nil)
        #expect(ServerDecimal.parse("1.000,5", localeSeparator: ".") == nil)
        #expect(ServerDecimal.parse("1.000.000", localeSeparator: ".") == nil)
        #expect(ServerDecimal.parse("1,5.0", localeSeparator: ",") == nil)
        #expect(ServerDecimal.parse("1,500.5", localeSeparator: ",") == nil)
        #expect(ServerDecimal.parse("1,500.5", localeSeparator: ".") == nil)
        #expect(ServerDecimal.parse("1..2", localeSeparator: ".") == nil)
        #expect(ServerDecimal.parse(",", localeSeparator: ",") == nil)
        #expect(ServerDecimal.parse(".", localeSeparator: ".") == nil)
        #expect(ServerDecimal.parse("", localeSeparator: ".") == nil)
    }

    @Test(arguments: ["nan", "inf", "-1", "-0.5", "1e3", "0x1p3", "3oops", " "])
    func nonPlainDecimalsAreRejected(_ text: String) {
        #expect(ServerDecimal.parse(text, localeSeparator: ",") == nil)
        #expect(ServerDecimal.parse(text, localeSeparator: ".") == nil)
    }

    @Test func decimalReadbackToleratesRoundingWithinOneMillionth() {
        #expect(ServerOptionValue.matches(.decimal(2.5), .decimal(2.5000004)))
        #expect(ServerOptionValue.matches(.decimal(1.1), .decimal(Double(Float(1.1)))))
        // Relative tolerance above 1: 1e6 with a 0.5 drift is within 1e-6 * 1e6 = 1.
        #expect(ServerOptionValue.matches(.decimal(1_000_000), .decimal(1_000_000.5)))
        #expect(!ServerOptionValue.matches(.decimal(2.5), .decimal(2.501)))
        #expect(!ServerOptionValue.matches(.decimal(0.001), .decimal(0.0011)))
    }

    @Test func nonDecimalReadbackStaysExact() {
        #expect(ServerOptionValue.matches(.int(5), .int(5)))
        #expect(!ServerOptionValue.matches(.int(5), .int(6)))
        #expect(!ServerOptionValue.matches(.bool(true), .bool(false)))
        #expect(!ServerOptionValue.matches(.string("a"), .string("b")))
        #expect(!ServerOptionValue.matches(.int(2), .decimal(2)))
        #expect(!ServerOptionValue.matches(nil, .decimal(2)))
    }
}

@Suite("Server Options decimal readback", .serialized)
@MainActor
struct ServerOptionsDecimalReadbackTests {
    @Test func daemonSinglePrecisionRoundingIsNotReportedAsNotRetained() async throws {
        let service = OptionsStub()
        await service.setRoundsDecimals(true)
        let session = ServerOptionsSession(service: service)
        try await session.load()
        session.set(.ratio, text: "1.1")
        try await session.apply()
        #expect(session.editor?.isDirty == false)
    }

    @Test func aDecimalTheDaemonDropsIsStillReported() async throws {
        let service = OptionsStub()
        await service.configure(ignoredKeys: [.ratio])
        let session = ServerOptionsSession(service: service)
        try await session.load()
        session.set(.ratio, text: "1.1")
        await #expect(throws: ServerOptionsError.self) { try await session.apply() }
    }
}

@Suite("Server Options save lifecycle")
@MainActor
struct ServerOptionsSessionTests {
    @Test func blocklistUpdatePreservesUnrelatedDraftAndRefreshesAggregateSeparately() async throws {
        let service = OptionsStub()
        var baseline = ServerOptionsFixtures.snapshot
        baseline.values[.blocklistEnabled] = .bool(false)
        await service.replace(baseline)
        await service.configureBlocklistUpdate(count: 0, aggregate: 34)
        let session = ServerOptionsSession(service: service)
        try await session.load()
        session.set(.down, text: "200")

        #expect(try await session.updateBlocklist() == 0)
        #expect(session.editor?.baseline.blocklistSize == 34)
        #expect(session.editor?.text(.down) == "200")
        #expect(session.editor?.isDirty == true)
        #expect(!session.needsReload)
        #expect(await service.blocklistUpdates == 1)
        #expect(await service.reads == 3)
        #expect(await service.writes.isEmpty)
    }

    @Test func blocklistUpdateWaitsForApplyAndEnablesReloadOnAnExternalChange() async throws {
        let service = OptionsStub()
        let session = ServerOptionsSession(service: service)
        try await session.load()
        let changedURL = "https://example.test/list"
        session.set(.blocklistURL, text: changedURL)
        await #expect(throws: ServerOptionsError.self) { try await session.updateBlocklist() }
        #expect(await service.reads == 1)
        #expect(!session.needsReload)

        try await session.apply()
        var changed = await service.snapshot
        changed.values[.blocklistEnabled] = .bool(false)
        await service.replace(changed)
        await #expect(throws: ServerOptionsError.self) { try await session.updateBlocklist() }
        #expect(session.needsReload)
        #expect(await service.blocklistUpdates == 0)
        #expect(await service.writes == [[.blocklistURL: .string(changedURL)]])
        try await session.load()
        #expect(!session.needsReload)
        #expect(session.editor?.baseline.values[.blocklistEnabled] == .bool(false))
    }

    @Test func blocklistRejectionAllowsRetryAndInvalidAcknowledgmentRequiresReload() async throws {
        let service = OptionsStub()
        let session = ServerOptionsSession(service: service)
        try await session.load()
        session.set(.down, text: "200")
        await service.configureBlocklistUpdate(count: 0, aggregate: nil, reject: true)
        await #expect(throws: TransmissionError.self) { try await session.updateBlocklist() }
        #expect(!session.needsReload)
        #expect(session.editor?.text(.down) == "200")

        await service.configureBlocklistUpdate(count: -1, aggregate: nil)
        await #expect(throws: BlocklistUpdateError.unverified) { try await session.updateBlocklist() }
        #expect(session.needsReload)
        #expect(session.editor?.text(.down) == "200")
        await #expect(throws: ServerOptionsError.self) { try await session.updateBlocklist() }
        #expect(await service.blocklistUpdates == 2)
    }

    @Test func blocklistUpdateKeepsAcknowledgmentIfAggregateReadFails() async throws {
        let service = OptionsStub()
        let session = ServerOptionsSession(service: service)
        try await session.load()
        await service.configure(failReadAt: 3)
        await service.configureBlocklistUpdate(count: 12, aggregate: 34)
        #expect(try await session.updateBlocklist() == 12)
        #expect(session.editor?.baseline.blocklistSize == nil)
        #expect(!session.needsReload)
    }

    @Test func loadAndDraftDoNotWrite() async throws {
        let service = OptionsStub()
        let session = ServerOptionsSession(service: service)
        try await session.load()
        session.set(.down, text: "200")
        #expect(await service.writes.isEmpty)
        #expect(session.editor?.isDirty == true)
    }

    @Test func applyChecksAndVerifiesOnlyChangedValues() async throws {
        let service = OptionsStub()
        let session = ServerOptionsSession(service: service)
        try await session.load()
        session.set(.down, text: "200")
        try await session.apply()
        #expect(await service.writes == [[.down: .int(200)]])
        #expect(await service.reads == 3)
        #expect(session.editor?.text(.down) == "200")
        #expect(session.editor?.isDirty == false)
        #expect(!session.needsReload)
    }

    @Test func invalidDraftDoesNotContactServer() async throws {
        let service = OptionsStub()
        let session = ServerOptionsSession(service: service)
        try await session.load()
        session.set(.down, text: "nope")
        await #expect(throws: ServerOptionsError.self) { try await session.apply() }
        #expect(await service.reads == 1)
        #expect(await service.writes.isEmpty)
    }

    @Test(arguments: [true, false])
    func failedOrIgnoredWriteRequiresReload(_ reject: Bool) async throws {
        let service = OptionsStub()
        let session = ServerOptionsSession(service: service)
        try await session.load()
        await service.configure(rejectWrite: reject, ignoreWrite: !reject)
        session.set(.down, text: "200")
        await #expect(throws: ServerOptionsError.self) { try await session.apply() }
        #expect(session.needsReload)
        #expect(session.editor?.text(.down) == "200")
        await #expect(throws: ServerOptionsError.self) { try await session.apply() }
        #expect(await service.writes.count == 1)
        try await session.load()
        #expect(!session.needsReload)
    }

    @Test func readbackFailureDoesNotClaimSaveSuccess() async throws {
        let service = OptionsStub()
        let session = ServerOptionsSession(service: service)
        try await session.load()
        await service.configure(failReadAt: 3)
        session.set(.down, text: "200")
        await #expect(throws: ServerOptionsError.self) { try await session.apply() }
        #expect(session.needsReload)
        #expect(session.editor?.isDirty == true)
        #expect(await service.snapshot.values[.down] == .int(200))
    }

    @Test func partialWriteReportsAffectedFieldsAndReloadReflectsActualValues() async throws {
        let service = OptionsStub()
        let session = ServerOptionsSession(service: service)
        try await session.load()
        await service.configure(ignoredKeys: [.up])
        session.set(.down, text: "200")
        session.set(.up, text: "300")
        do {
            try await session.apply()
            Issue.record("A partial save must not report success")
        } catch let error as ServerOptionsError {
            #expect(error.fields == [.up])
        }
        #expect(session.needsReload)
        #expect(session.editor?.text(.up) == "300")
        #expect(await service.snapshot.values[.down] == .int(200))
        #expect(await service.snapshot.values[.up] == .int(100))
        try await session.load()
        #expect(!session.needsReload)
        #expect(session.editor?.text(.down) == "200")
        #expect(session.editor?.text(.up) == "100")
    }

    @Test func lostWriteResponseRequiresReloadAndNeverBlindlyRetries() async throws {
        let service = OptionsStub()
        let session = ServerOptionsSession(service: service)
        try await session.load()
        await service.configure(failAfterWrite: true)
        session.set(.down, text: "200")
        await #expect(throws: ServerOptionsError.self) { try await session.apply() }
        #expect(session.needsReload)
        #expect(await service.snapshot.values[.down] == .int(200))
        await #expect(throws: ServerOptionsError.self) { try await session.apply() }
        #expect(await service.writes.count == 1)
        try await session.load()
        #expect(!session.needsReload)
        #expect(session.editor?.isDirty == false)
        #expect(session.editor?.text(.down) == "200")
    }

    @Test func preflightFailurePreservesDraftWithoutWrite() async throws {
        let service = OptionsStub()
        let session = ServerOptionsSession(service: service)
        try await session.load()
        await service.configure(failReadAt: 2)
        session.set(.down, text: "200")
        await #expect(throws: ServerOptionsError.self) { try await session.apply() }
        #expect(await service.writes.isEmpty)
        #expect(!session.needsReload)
        #expect(session.editor?.text(.down) == "200")
    }

    @Test func conflictDoesNotWriteAndPreservesDraft() async throws {
        let service = OptionsStub()
        let session = ServerOptionsSession(service: service)
        try await session.load()
        session.set(.down, text: "200")
        var changed = ServerOptionsFixtures.snapshot
        changed.values[.down] = .int(300)
        await service.replace(changed)
        await #expect(throws: ServerOptionsError.self) { try await session.apply() }
        #expect(await service.writes.isEmpty)
        #expect(session.editor?.text(.down) == "200")
    }

    @Test func secondServerDoesNotRetargetExistingEditor() async throws {
        let first = OptionsStub()
        let second = OptionsStub()
        let firstWindow = ServerOptionsSession(service: first)
        let secondWindow = ServerOptionsSession(service: second)
        try await firstWindow.load()
        firstWindow.set(.down, text: "200")
        try await secondWindow.load()
        secondWindow.set(.down, text: "300")
        try await firstWindow.apply()
        #expect(await first.writes == [[.down: .int(200)]])
        #expect(await second.writes.isEmpty)
        #expect(secondWindow.editor?.text(.down) == "300")
    }

    @Test func concurrentApplyAndEditsAreBounded() async throws {
        let service = OptionsStub()
        let session = ServerOptionsSession(service: service)
        try await session.load()
        session.set(.down, text: "200")
        await service.configure(delay: .milliseconds(50))
        let applying = Task { try await session.apply() }
        while !session.isBusy { await Task.yield() }
        session.set(.down, text: "300")
        try await session.apply()
        try await applying.value
        #expect(await service.writes == [[.down: .int(200)]])
        #expect(session.editor?.text(.down) == "200")
    }

    @Test func failedReloadKeepsUnsavedDraft() async throws {
        let service = OptionsStub()
        let session = ServerOptionsSession(service: service)
        try await session.load()
        session.set(.down, text: "200")
        await service.configure(failReadAt: 2)
        await #expect(throws: ServerOptionsError.self) { try await session.load() }
        #expect(session.editor?.text(.down) == "200")
        #expect(!session.isBusy)
    }

    @Test func portTestNeverAppliesDraft() async throws {
        let service = OptionsStub()
        let session = ServerOptionsSession(service: service)
        try await session.load()
        session.set(.peerPort, text: "12345")
        #expect(try await session.testPort())
        #expect(await service.portTests == 1)
        #expect(await service.writes.isEmpty)
        #expect(session.editor?.text(.peerPort) == "12345")
    }
}
