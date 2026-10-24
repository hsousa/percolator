import Foundation
import Network

/// The one place routes enter an invitation. Today: the addresses the listener is bound to (private LAN first, then
/// VPN/CGNAT, then anything else; loopback only when nothing else is bound). Tunnels (#172) add a `wss://` hostname here.
enum InvitationURLs {
    static let maxRoutes = 4

    private enum Rank: Int { case privateLAN, vpn, other, loopback }

    private enum Address {
        case v4([UInt8])
        case v6([UInt8])
    }

    /// `includeLoopback: false` never falls back to loopback: with nothing else bound the result is empty.
    static func build(listening: [String], interfaces: [String] = [], includeLoopback: Bool = true) -> [String] {
        var candidates: [(host: String, address: Address, port: Int)] = []
        for entry in listening {
            guard let (host, port) = split(entry), let address = parse(host) else { continue }
            if isWildcard(address) {
                // Same family only: `0.0.0.0` is an IPv4 socket and `::` an IPv6 one. Whether `::` also takes IPv4
                // (dual-stack) depends on the listener's socket options, which nothing here can vouch for, so an IPv6
                // wildcard never yields an IPv4 route.
                for interface in interfaces {
                    guard let parsed = parse(interface), !isWildcard(parsed), sameFamily(parsed, address) else { continue }
                    candidates.append((interface, parsed, port))
                }
            } else {
                candidates.append((host, address, port))
            }
        }
        var seen = Set<String>()
        let ranked = candidates.compactMap { candidate -> (Rank, String)? in
            var isV6 = false
            if case .v6 = candidate.address { isV6 = true }
            let url = "ws://\(isV6 ? "[\(candidate.host)]" : candidate.host):\(candidate.port)"
            guard seen.insert(url).inserted else { return nil }
            return (rank(candidate.address), url)
        }
        let routable = ranked.filter { $0.0 != .loopback }
        let chosen = routable.isEmpty && includeLoopback ? ranked : routable
        // Stable: equal ranks keep the listener's order.
        let sorted = chosen.enumerated().sorted { ($0.element.0.rawValue, $0.offset) < ($1.element.0.rawValue, $1.offset) }
        return sorted.prefix(maxRoutes).map(\.element.1)
    }

    /// `"v4:port"` or `"[v6]:port"` only: an IPv6 host must be bracketed (an unbracketed one is ambiguous with its port),
    /// and the port must be canonical decimal (no sign, no leading zeros).
    private static func split(_ entry: String) -> (String, Int)? {
        guard let colon = entry.lastIndex(of: ":") else { return nil }
        let portText = String(entry[entry.index(after: colon)...])
        guard let port = Int(portText), (1...65535).contains(port), portText == String(port) else { return nil }
        let host = String(entry[..<colon])
        if host.hasPrefix("[") {
            guard host.hasSuffix("]") else { return nil }
            let inner = String(host.dropFirst().dropLast())
            return inner.contains(":") ? (inner, port) : nil
        }
        return host.contains(":") ? nil : (host, port)
    }

    /// Strict literal parse; hostnames, zone ids, and anything with whitespace or a prefix length are rejected.
    private static func parse(_ host: String) -> Address? {
        guard !host.isEmpty, !host.contains(where: { $0 == "%" || $0 == "/" || $0.isWhitespace }) else { return nil }
        if host.contains(":") {
            return IPv6Address(host).map { .v6([UInt8]($0.rawValue)) }
        }
        return IPv4Address(host).map { .v4([UInt8]($0.rawValue)) }
    }

    private static func sameFamily(_ a: Address, _ b: Address) -> Bool {
        switch (a, b) {
        case (.v4, .v4), (.v6, .v6): true
        default: false
        }
    }

    private static func isWildcard(_ address: Address) -> Bool {
        switch address {
        case .v4(let b), .v6(let b): b.allSatisfy { $0 == 0 }
        }
    }

    private static func rank(_ address: Address) -> Rank {
        switch address {
        case .v6(let b):
            if b.dropLast().allSatisfy({ $0 == 0 }), b[15] == 1 { return .loopback }
            if b[0] == 0xfc || b[0] == 0xfd { return .privateLAN }
            if b[0] == 0xfe, b[1] & 0xc0 == 0x80 { return .privateLAN }
            if b[0..<10].allSatisfy({ $0 == 0 }), b[10] == 0xff, b[11] == 0xff { return rank(.v4(Array(b[12...]))) }
            return .other
        case .v4(let b):
            switch (b[0], b[1]) {
            case (127, _): return .loopback
            case (10, _), (192, 168), (169, 254): return .privateLAN
            case (172, 16...31): return .privateLAN
            case (100, 64...127): return .vpn
            default: return .other
            }
        }
    }
}
