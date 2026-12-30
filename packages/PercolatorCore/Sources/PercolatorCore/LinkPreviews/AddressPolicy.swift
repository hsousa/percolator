import Darwin
import Foundation
import Synchronization

/// SSRF guard for the generic link-preview provider: URL shape rules plus a public-address check on resolution.
enum AddressPolicy {
    enum Address: Equatable, Sendable {
        case v4([UInt8])  // 4 bytes
        case v6([UInt8])  // 16 bytes
    }

    static func isPublic(_ address: Address) -> Bool {
        switch address {
        case .v4(let b):
            return b.count == 4 && isPublicV4(b)
        case .v6(let b):
            guard b.count == 16 else { return false }
            if b[0..<10].allSatisfy({ $0 == 0 }) && b[10] == 0xff && b[11] == 0xff { return isPublicV4(Array(b[12..<16])) }  // mapped
            if b[0..<8].allSatisfy({ $0 == 0 }) && b[8] == 0xff && b[9] == 0xff && b[10] == 0 && b[11] == 0 {
                return isPublicV4(Array(b[12..<16]))  // ::ffff:0:a.b.c.d (SIIT translated)
            }
            if b[0..<12].allSatisfy({ $0 == 0 }) { return false }  // ::, ::1, compatible
            if Array(b[0..<12]) == [0x00, 0x64, 0xff, 0x9b, 0, 0, 0, 0, 0, 0, 0, 0] { return isPublicV4(Array(b[12..<16])) }  // NAT64
            if Array(b[0..<6]) == [0x00, 0x64, 0xff, 0x9b, 0x00, 0x01] { return false }  // 64:ff9b:1::/48 local-use NAT64
            if b[0] == 0x3f && b[1] == 0xff && b[2] & 0xf0 == 0 { return false }  // 3fff::/20 documentation
            if b[0] == 0x01 && b[1] == 0 && b[2..<8].allSatisfy({ $0 == 0 }) { return false }  // 100::/64 discard
            if b[0] == 0x20 && b[1] == 0x01 && b[2] == 0 && b[3] == 0 { return false }  // 2001::/32 Teredo
            if b[0] == 0xfe && b[1] & 0xc0 == 0xc0 { return false }  // fec0::/10 site-local
            if b[0] == 0x20 && b[1] == 0x02 { return isPublicV4(Array(b[2..<6])) }  // 6to4
            if b[0] & 0xfe == 0xfc { return false }  // ULA fc00::/7
            if b[0] == 0xfe && b[1] & 0xc0 == 0x80 { return false }  // link-local fe80::/10
            if b[0] == 0xff { return false }  // multicast
            if b[0] == 0x20 && b[1] == 0x01 && b[2] == 0x0d && b[3] == 0xb8 { return false }  // documentation
            return true
        }
    }

    private static func isPublicV4(_ b: [UInt8]) -> Bool {
        switch (b[0], b[1]) {
        case (0, _), (10, _), (127, _): false
        case (100, 64...127): false
        case (169, 254): false
        case (172, 16...31): false
        case (192, 168): false
        case (198, 18...19): false
        case (224..., _): false  // multicast, reserved, broadcast
        default:
            !(b[0] == 192 && b[1] == 0 && (b[2] == 0 || b[2] == 2))
                && !(b[0] == 198 && b[1] == 51 && b[2] == 100)
                && !(b[0] == 203 && b[1] == 0 && b[2] == 113)
        }
    }

    /// URL rules: http/https, no userinfo, port nil/80/443, host not `localhost`, not `*.local`, not single-label
    /// unless an IP literal. IP literals are classified later by `resolvesPublic`.
    static func allowsURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return false }
        guard url.user == nil, url.password == nil else { return false }
        if let port = url.port, port != 80, port != 443 { return false }
        guard let rawHost = url.host(percentEncoded: false) else { return false }
        var host = unbracketed(rawHost).lowercased()
        let encodedHost = URLComponents(url: url, resolvingAgainstBaseURL: false)?.encodedHost
        if encodedHost?.hasPrefix("[") == true, !isIPLiteral(host) { return false }  // brackets only wrap IP literals
        while host.hasSuffix(".") { host.removeLast() }
        guard !host.isEmpty else { return false }
        if isIPLiteral(host) { return true }
        if host == "localhost" || host.hasSuffix(".localhost") || host.hasSuffix(".local") { return false }
        return host.contains(".")
    }

    /// Resolves `host` (getaddrinfo, AF_UNSPEC). True only when resolution yields at least one address and every one is public.
    /// Cancellation returns false immediately; the blocked lookup finishes on its own queue and its result is dropped.
    static func resolvesPublic(_ host: String) async -> Bool {
        await resolvesPublic(host, limiter: sharedLimiter, resolve: resolveAll)
    }

    /// What a host's resolution says about reaching it.
    enum Reach: Sendable, Equatable {
        /// At least one address, every one public.
        case isPublic
        /// An address that isn't public, or a name that can't be a host.
        case refused
        /// No answer (offline, unknown name, too many lookups, cancelled): it may be another one later.
        case unresolved
    }

    /// `resolvesPublic`, telling a refused host from one that didn't resolve.
    static func reach(_ host: String) async -> Reach {
        await reach(host, limiter: sharedLimiter, resolve: resolveAll)
    }

    /// At most this many blocking lookups run on GCD at once (abandoned ones included); more are refused (false).
    static let maxConcurrentLookups = 8
    static let sharedLimiter = LookupLimiter(limit: maxConcurrentLookups)

    /// Counts lookups actually running on GCD.
    final class LookupLimiter: Sendable {
        private let limit: Int
        private let running = Mutex(0)

        init(limit: Int) { self.limit = limit }

        func acquire() -> Bool {
            running.withLock { count in
                guard count < limit else { return false }
                count += 1
                return true
            }
        }

        func release() { running.withLock { $0 -= 1 } }
    }

    /// Seam: `resolve` runs on a dispatch queue (it may block) and returns nil on failure.
    static func resolvesPublic(
        _ host: String, limiter: LookupLimiter = sharedLimiter, resolve: @escaping @Sendable (String) -> [Address]?
    ) async -> Bool {
        await reach(host, limiter: limiter, resolve: resolve) == .isPublic
    }

    static func reach(_ host: String, limiter: LookupLimiter, resolve: @escaping @Sendable (String) -> [Address]?) async -> Reach {
        let name = unbracketed(host)
        // getaddrinfo would send anything else to DNS; refuse what cannot be a hostname or literal.
        guard !name.isEmpty, name.utf8.allSatisfy(isHostByte) else { return .refused }
        let gate = ResolveGate()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if gate.install(continuation) { return }  // cancelled before start: already resumed
                guard limiter.acquire() else {
                    gate.complete(.unresolved)
                    return
                }
                DispatchQueue.global(qos: .utility).async {
                    let addresses = resolve(name)
                    limiter.release()
                    let found = addresses ?? []
                    gate.complete(found.isEmpty ? .unresolved : found.allSatisfy(isPublic) ? .isPublic : .refused)
                }
            }
        } onCancel: {
            gate.complete(.unresolved)
        }
    }

    /// Resumes the continuation exactly once: first of lookup result or cancellation wins.
    private final class ResolveGate: Sendable {
        private enum State {
            case idle
            case waiting(CheckedContinuation<Reach, Never>)
            case done(Reach)
        }

        private let state = Mutex<State>(.idle)

        /// True when the gate was already done (the continuation is resumed here); the caller must then not start work.
        func install(_ continuation: CheckedContinuation<Reach, Never>) -> Bool {
            let early: Reach? = state.withLock { current in
                if case .done(let value) = current { return value }
                current = .waiting(continuation)
                return nil
            }
            guard let early else { return false }
            continuation.resume(returning: early)
            return true
        }

        func complete(_ value: Reach) {
            let waiting: CheckedContinuation<Reach, Never>? = state.withLock { current in
                switch current {
                case .done: return nil
                case .idle:
                    current = .done(value)
                    return nil
                case .waiting(let continuation):
                    current = .done(value)
                    return continuation
                }
            }
            waiting?.resume(returning: value)
        }
    }

    private static func unbracketed(_ host: String) -> String {
        host.hasPrefix("[") && host.hasSuffix("]") ? String(host.dropFirst().dropLast()) : host
    }

    private static func isHostByte(_ byte: UInt8) -> Bool {
        (0x30...0x39).contains(byte) || (0x41...0x5a).contains(byte) || (0x61...0x7a).contains(byte)
            || byte == 0x2d || byte == 0x2e || byte == 0x3a || byte == 0x5f
    }

    private static func isIPLiteral(_ host: String) -> Bool {
        var v4 = in_addr()
        var v6 = in6_addr()
        return inet_pton(AF_INET, host, &v4) == 1 || inet_pton(AF_INET6, host, &v6) == 1
    }

    /// nil on failure or when no usable address came back.
    private static func resolveAll(_ host: String) -> [Address]? {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        var result: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &result) == 0, let first = result else { return nil }
        defer { freeaddrinfo(first) }
        var addresses: [Address] = []
        var cursor: UnsafeMutablePointer<addrinfo>? = first
        while let info = cursor {
            if let sa = info.pointee.ai_addr {
                if info.pointee.ai_family == AF_INET {
                    let sin = sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
                    addresses.append(.v4(withUnsafeBytes(of: sin.sin_addr) { Array($0) }))
                } else if info.pointee.ai_family == AF_INET6 {
                    let sin6 = sa.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee }
                    addresses.append(.v6(withUnsafeBytes(of: sin6.sin6_addr) { Array($0) }))
                }
            }
            cursor = info.pointee.ai_next
        }
        return addresses.isEmpty ? nil : addresses
    }
}
