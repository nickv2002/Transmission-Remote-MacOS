import XCTest

/// Opt-in timing of the one large poll response in both dialects, on generated
/// data. Prints, never asserts on time. Measure optimized code:
///
///   TEST_RUNNER_RUN_RPC_BENCHMARK=1 xcodebuild ... test SWIFT_OPTIMIZATION_LEVEL=-O \
///     SWIFT_COMPILATION_MODE=wholemodule \
///     -only-testing:TransmissionRemoteTests/TransmissionRPCDecodeBenchmarkTests
final class TransmissionRPCDecodeBenchmarkTests: XCTestCase {
    func testTorrentListDecodeTime() throws {
        guard ProcessInfo.processInfo.environment["RUN_RPC_BENCHMARK"] == "1" else {
            throw XCTSkip("Set TEST_RUNNER_RUN_RPC_BENCHMARK=1 to time torrent-list decoding.")
        }
        let rows = (0..<1200).map(TorrentRowFixture.legacy)
        let legacy = try TorrentRowFixture.response(rows, dialect: .legacy)
        let modern = try TorrentRowFixture.response(rows, dialect: .modern)
        for (label, data, dialect) in [("legacy", legacy, TransmissionRPCWire.Dialect.legacy),
                                       ("JSON-RPC 2.0", modern, .modern)] {
            try Self.report(label, data: data, dialect: dialect)
        }
    }

    static func report(_ label: String, data: Data, dialect: TransmissionRPCWire.Dialect) throws {
        var times: [Double] = []
        var count = 0
        for _ in 0..<30 {
            let start = ContinuousClock.now
            let decoded = try TransmissionRPCWire.decode(TorrentListArguments.self, from: data, dialect: dialect,
                                                         method: "torrent-get", id: TorrentRowFixture.requestID)
            let elapsed = (ContinuousClock.now - start).components
            times.append(Double(elapsed.seconds) * 1000 + Double(elapsed.attoseconds) / 1e15)
            count = decoded.arguments?.torrents.count ?? 0
        }
        times.sort()
        print(String(format: "BENCHMARK %@: %d torrents, %d bytes, median %.1f ms, min %.1f ms",
                     label, count, data.count, times[times.count / 2], times[0]))
    }
}
