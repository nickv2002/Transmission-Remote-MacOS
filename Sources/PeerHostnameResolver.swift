import Darwin
import Foundation

/// Resolves the addresses requested by the visible Peers tab. DNS can block for
/// seconds, so only four lookups at a time leave the main actor for a GCD queue.
@MainActor
final class PeerHostnameResolver {
    private struct Entry {
        let hostname: String?
        let expiration: ContinuousClock.Instant
    }

    private let queue = DispatchQueue(label: "transmission.peer-hostnames", qos: .utility, attributes: .concurrent)
    private let lookup: @Sendable (String) -> String?
    private let now: @Sendable () -> ContinuousClock.Instant
    private let cacheCapacity: Int
    private var cache: [String: Entry] = [:]
    private var wanted: [String: Set<String>] = [:]
    private var pending: [String] = []
    private var inFlight: Set<String> = []

    var onChange: ((String, String?) -> Void)?

    init(lookup: @escaping @Sendable (String) -> String? = PeerHostnameResolver.systemLookup,
         now: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now },
         cacheCapacity: Int = 1024) {
        self.lookup = lookup
        self.now = now
        self.cacheCapacity = max(1, cacheCapacity)
    }

    func updateAddresses(_ addresses: [String]) {
        var requested: [String: Set<String>] = [:]
        var order: [String] = []
        for address in addresses {
            guard let key = Self.canonicalAddress(address) else { continue }
            if requested[key] == nil { order.append(key) }
            requested[key, default: []].insert(address)
        }
        wanted = requested
        let time = now()
        cache = cache.filter { $0.value.expiration > time }
        // Keep all current results, including misses, until their TTL expires.
        // Only addresses outside the displayed list consume the retention cap.
        let retained = cache.filter { wanted[$0.key] == nil }
        if retained.count > cacheCapacity {
            let oldest = retained.sorted { $0.value.expiration < $1.value.expiration }
            for entry in oldest.prefix(retained.count - cacheCapacity) { cache.removeValue(forKey: entry.key) }
        }
        pending = order.reversed().filter { cache[$0] == nil && !inFlight.contains($0) }
        startPendingLookups()
    }

    func cachedHostname(for address: String) -> String? {
        guard let key = Self.canonicalAddress(address), let entry = cache[key],
              entry.expiration > now() else { return nil }
        return entry.hostname
    }

    private func startPendingLookups() {
        while inFlight.count < 4, let key = pending.popLast() {
            inFlight.insert(key)
            queue.async { [weak self, lookup] in
                let hostname = lookup(key).flatMap(Self.displayableHostname)
                Task { @MainActor [weak self] in
                    self?.finishLookup(key, hostname: hostname)
                }
            }
        }
    }

    private func finishLookup(_ key: String, hostname: String?) {
        inFlight.remove(key)
        if let addresses = wanted[key] {
            let ttl: Duration = hostname == nil ? .seconds(60) : .seconds(900)
            cache[key] = Entry(hostname: hostname, expiration: now().advanced(by: ttl))
            for address in addresses where wanted[key]?.contains(address) == true {
                onChange?(address, hostname)
            }
        }
        startPendingLookups()
    }

    /// Normalize equivalent IPv6 spellings while preserving a link-local scope.
    /// inet_pton parses literal IPs without contacting a resolver.
    nonisolated private static func canonicalAddress(_ address: String) -> String? {
        guard !address.isEmpty, address.utf8.count <= 128, !address.utf8.contains(0) else { return nil }
        var ipv4 = in_addr()
        if inet_pton(AF_INET, address, &ipv4) == 1 { return address }

        let parts = address.split(separator: "%", maxSplits: 1, omittingEmptySubsequences: false)
        let scope = parts.count == 2 ? parts[1] : nil
        if let scope {
            let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.")
            guard !scope.isEmpty, scope.unicodeScalars.allSatisfy(allowed.contains) else { return nil }
        }
        var ipv6 = in6_addr()
        guard inet_pton(AF_INET6, String(parts[0]), &ipv6) == 1 else { return nil }
        var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        guard inet_ntop(AF_INET6, &ipv6, &buffer, socklen_t(buffer.count)) != nil,
              let canonical = buffer.withUnsafeBufferPointer({ String(validatingCString: $0.baseAddress!) }) else { return nil }
        return scope.map { "\(canonical)%\($0)" } ?? canonical
    }

    nonisolated private static func displayableHostname(_ hostname: String) -> String? {
        guard !hostname.isEmpty, hostname.utf8.count <= 255 else { return nil }
        let letters = CharacterSet.letters
        let allowed = CharacterSet.alphanumerics.union(.nonBaseCharacters).union(CharacterSet(charactersIn: "-_."))
        guard hostname.unicodeScalars.allSatisfy(allowed.contains),
              hostname.unicodeScalars.contains(where: letters.contains) else { return nil }
        var ipv4 = in_addr()
        // BSD also accepts unpunctuated and hexadecimal numeric IPv4 strings.
        guard inet_aton(hostname, &ipv4) == 0 else { return nil }
        return hostname
    }

    nonisolated private static func systemLookup(_ address: String) -> String? {
        var hints = addrinfo()
        hints.ai_flags = AI_NUMERICHOST
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        var result: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(address, nil, &hints, &result) == 0, let result else { return nil }
        defer { freeaddrinfo(result) }
        var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        let info = result.pointee
        guard getnameinfo(info.ai_addr, info.ai_addrlen, &buffer, socklen_t(buffer.count), nil, 0, NI_NAMEREQD) == 0 else {
            return nil
        }
        return buffer.withUnsafeBufferPointer { String(validatingCString: $0.baseAddress!) }
    }
}
