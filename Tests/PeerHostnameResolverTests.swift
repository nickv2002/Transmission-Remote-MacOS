import Foundation
import Synchronization
import Testing

@MainActor
@Suite("Peer hostnames")
struct PeerHostnameResolverTests {
    @Test func equivalentIPv6AddressesShareAResultAcrossPolls() async {
        let short = "2001:db8::a"
        let long = "2001:0DB8:0:0:0:0:0:A"
        let calls = Mutex<[String]>([])
        let resolver = PeerHostnameResolver(lookup: { address in
            calls.withLock { $0.append(address) }
            return "peer.example"
        })
        var delivered: Set<String> = []
        resolver.onChange = { address, hostname in
            #expect(hostname == "peer.example")
            delivered.insert(address)
        }

        resolver.updateAddresses([short, long, short])
        resolver.updateAddresses([short, long])
        await waitUntil { delivered.count == 2 }
        resolver.updateAddresses([long])
        #expect(delivered == [short, long])
        #expect(resolver.cachedHostname(for: short) == "peer.example")
        #expect(resolver.cachedHostname(for: long) == "peer.example")
        #expect(calls.withLock { $0 } == [short])
    }

    @Test func positiveAndNegativeResultsHaveDifferentTTLs() async {
        let hit = "192.0.2.1"
        let miss = "192.0.2.2"
        let clock = Mutex(ContinuousClock.now)
        let calls = Mutex<[String: Int]>([:])
        let resolver = PeerHostnameResolver(lookup: { address in
            calls.withLock { $0[address, default: 0] += 1 }
            return address == hit ? "peer.example" : nil
        }, now: { clock.withLock { $0 } })
        var delivered: [String: Int] = [:]
        resolver.onChange = { address, _ in delivered[address, default: 0] += 1 }

        resolver.updateAddresses([hit, miss])
        await waitUntil { delivered == [hit: 1, miss: 1] }
        clock.withLock { $0 = $0.advanced(by: .seconds(59)) }
        resolver.updateAddresses([hit, miss])
        #expect(calls.withLock { $0 } == [hit: 1, miss: 1])
        #expect(resolver.cachedHostname(for: hit) == "peer.example")
        #expect(resolver.cachedHostname(for: miss) == nil)

        clock.withLock { $0 = $0.advanced(by: .seconds(1)) }
        resolver.updateAddresses([hit, miss])
        await waitUntil { delivered == [hit: 1, miss: 2] }

        clock.withLock { $0 = $0.advanced(by: .seconds(840)) }
        #expect(resolver.cachedHostname(for: hit) == nil)
        resolver.updateAddresses([hit, miss])
        await waitUntil { delivered == [hit: 2, miss: 3] }
        #expect(calls.withLock { $0 } == [hit: 2, miss: 3])
    }

    @Test func latestAddressesReplacePendingWorkAndOldResultsStayHidden() async {
        struct State {
            var started: [String] = []
            var active = 0
            var peak = 0
        }
        let state = Mutex(State())
        let gate = DispatchSemaphore(value: 0)
        let current = "2001:db8::1"
        let resolver = PeerHostnameResolver(lookup: { address in
            state.withLock {
                $0.started.append(address)
                $0.active += 1
                $0.peak = max($0.active, $0.peak)
            }
            let released = address == current || gate.wait(timeout: .now() + .seconds(5)) == .success
            state.withLock { $0.active -= 1 }
            return released ? "peer.example" : nil
        })
        // Also releases blocked work if any assertion times out.
        defer { for _ in 0..<8 { gate.signal() } }
        let old = (1...8).map { "192.0.2.\($0)" }
        var delivered: [String] = []
        resolver.onChange = { address, _ in delivered.append(address) }

        resolver.updateAddresses(old)
        await waitUntil { state.withLock { $0.started.count == 4 } }
        resolver.updateAddresses([])
        resolver.updateAddresses([current])
        #expect(state.withLock { Set($0.started) } == Set(old.prefix(4)))
        // Leave the other three old queries blocked while the current one finishes.
        gate.signal()
        await waitUntil { resolver.cachedHostname(for: current) != nil }
        #expect(state.withLock { $0.peak } == 4)
        #expect(state.withLock { Set($0.started) } == Set(old.prefix(4) + [current]))
        #expect(delivered == [current])
        #expect(old.allSatisfy { resolver.cachedHostname(for: $0) == nil })
    }

    @Test func activeResultsDoNotThrashWhenTheRetentionCacheIsFull() async {
        let hit = "192.0.2.1"
        let second = "192.0.2.2"
        let miss = "192.0.2.3"
        let calls = Mutex<[String]>([])
        let clock = Mutex(ContinuousClock.now)
        let resolver = PeerHostnameResolver(lookup: { address in
            calls.withLock { $0.append(address) }
            return address == miss ? nil : "peer.example"
        }, now: { clock.withLock { $0 } }, cacheCapacity: 1)
        var delivered: [String] = []
        resolver.onChange = { address, _ in delivered.append(address) }

        resolver.updateAddresses([hit, miss])
        await waitUntil { delivered.count == 2 }
        resolver.updateAddresses([hit, miss])
        clock.withLock { $0 = $0.advanced(by: .seconds(1)) }
        resolver.updateAddresses([hit, second, miss])
        await waitUntil { delivered.count >= 3 }
        #expect(Set(delivered) == [hit, second, miss])
        #expect(calls.withLock { $0.count } == 3)

        resolver.updateAddresses([])
        #expect(resolver.cachedHostname(for: hit) == nil)
        #expect(resolver.cachedHostname(for: second) == "peer.example")
    }

    @Test func invalidAddressesNeverReachTheLookupAndUnsafeRepliesAreIgnored() async {
        let answers = [
            "192.0.2.1": "127.0.0.1",
            "192.0.2.2": "0x7f000001",
            "192.0.2.3": "peer\u{202E}.example",
            "192.0.2.4": "peer\n.example",
            "192.0.2.5": "peer\u{0}.example",
            "2001:db8::1": "пир.example.",
        ]
        let calls = Mutex<[String]>([])
        let resolver = PeerHostnameResolver(lookup: { address in
            calls.withLock { $0.append(address) }
            return answers[address]
        })
        var delivered: [String] = []
        resolver.onChange = { address, _ in delivered.append(address) }
        resolver.updateAddresses(Array(answers.keys) + ["", "example.com", "192.0.2.1:80", " 192.0.2.1",
                                                          "192.0.2.1\u{0}example.com", "fe80::1%", "::1%lo0%lo1"])
        await waitUntil { delivered.count >= answers.count }
        #expect(calls.withLock { Set($0) } == Set(answers.keys))
        #expect(resolver.cachedHostname(for: "2001:db8::1") == "пир.example.")
        for address in answers.keys where address != "2001:db8::1" {
            #expect(resolver.cachedHostname(for: address) == nil)
        }
    }

    private func waitUntil(_ condition: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async {
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while !condition() && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(condition(), sourceLocation: sourceLocation)
    }
}
