import Foundation
import Network
import PercolatorProtocol

/// The one place routes enter an invitation and the remote welcome: the addresses the listener is bound to, Tailscale
/// first, then the real LANs (Wi-Fi, Ethernet), then anything else; loopback only when nothing else is bound. A bound
/// address ranks by the listed interface that has it (`InterfaceLister.list`, which never lists a virtual interface),
/// else by its range. Each network's stable name (`RouteNames`) follows its addresses. Tunnels (#172) add a `wss://`
/// hostname here.
enum InvitationURLs {
    /// = `PairingLink.maxURLs` = Client `HostRegistry.maxRoutes`.
    static let maxRoutes = 8

    private enum Rank: Int { case tailscale, lan, other, loopback }

    private enum Address {
        case v4([UInt8])
        case v6([UInt8])
    }

    /// `includeLoopback: false` never falls back to loopback: with nothing else bound the result is empty.
    static func build(
        listening: [String], interfaces: [RemoteInterface] = [], names: RouteNames = RouteNames(), includeLoopback: Bool = true
    ) -> [String] {
        var candidates: [(host: String, address: Address, port: Int, rank: Rank)] = []
        for entry in listening {
            guard let (host, port) = split(entry), let address = parse(host) else { continue }
            if isWildcard(address) {
                // Same family only: `0.0.0.0` is an IPv4 socket and `::` an IPv6 one. Whether `::` also takes IPv4
                // (dual-stack) depends on the listener's socket options, which nothing here can vouch for, so an IPv6
                // wildcard never yields an IPv4 route.
                for interface in interfaces {
                    guard let parsed = parse(interface.address), !isWildcard(parsed), sameFamily(parsed, address) else { continue }
                    candidates.append((interface.address, parsed, port, rank(interface.kind)))
                }
            } else {
                let listed = interfaces.first { parse($0.address).map { same($0, address) } ?? false }
                candidates.append((host, address, port, listed.map { rank($0.kind) } ?? rank(address)))
            }
        }
        var seen = Set<String>()
        let ranked = candidates.compactMap { candidate -> (rank: Rank, url: String, port: Int)? in
            var isV6 = false
            if case .v6 = candidate.address { isV6 = true }
            let url = "ws://\(isV6 ? "[\(candidate.host)]" : candidate.host):\(candidate.port)"
            guard seen.insert(url).inserted else { return nil }
            return (candidate.rank, url, candidate.port)
        }
        let routable = ranked.filter { $0.rank != .loopback }
        let chosen = routable.isEmpty && includeLoopback ? ranked : routable
        // Stable: equal ranks keep the listener's order.
        let sorted = chosen.enumerated().sorted { ($0.element.rank.rawValue, $0.offset) < ($1.element.rank.rawValue, $1.offset) }.map(\.element)
        return Array(withNames(sorted, names).prefix(maxRoutes))
    }

    /// A name follows the address routes of its network, on the port of the first (#968): the MagicDNS name while a
    /// Tailscale address is bound, the `.local` name while a LAN one is.
    private static func withNames(_ sorted: [(rank: Rank, url: String, port: Int)], _ names: RouteNames) -> [String] {
        var urls: [String] = []
        for (index, route) in sorted.enumerated() {
            urls.append(route.url)
            guard index + 1 == sorted.count || sorted[index + 1].rank != route.rank else { continue }
            let name = switch route.rank {
            case .tailscale: names.tailscale
            case .lan: names.local
            case .other, .loopback: String?.none
            }
            if let name, let port = sorted.first(where: { $0.rank == route.rank })?.port { urls.append("ws://\(name):\(port)") }
        }
        return urls
    }

    /// The subnets of the bound addresses a client may not share (#969): each listed non-Tailscale, non-loopback
    /// interface holding a bound address (a wildcard: every one of its family), in listener order; an address on no
    /// listed interface, or one without a subnet, names none. Cleaned by `RemoteNetwork.lanSubnets`.
    static func lanSubnets(listening: [String], interfaces: [RemoteInterface]) -> [String] {
        var subnets: [String] = []
        for entry in listening {
            guard let (host, _) = split(entry), let address = parse(host) else { continue }
            for interface in interfaces where interface.kind != .tailscale && interface.kind != .loopback {
                guard let subnet = interface.subnet, let parsed = parse(interface.address) else { continue }
                let holds = isWildcard(address) ? sameFamily(parsed, address) && !isWildcard(parsed) : same(parsed, address)
                if holds { subnets.append(subnet) }
            }
        }
        return RemoteNetwork.lanSubnets(subnets)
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

    private static func same(_ a: Address, _ b: Address) -> Bool {
        switch (a, b) {
        case (.v4(let x), .v4(let y)), (.v6(let x), .v6(let y)): x == y
        default: false
        }
    }

    private static func rank(_ kind: RemoteInterfaceKind) -> Rank {
        switch kind {
        case .tailscale: .tailscale
        case .wifi, .ethernet: .lan
        case .loopback: .loopback
        case .other: .other
        }
    }

    /// An address on no listed interface (a hand-edited bind, or no interface list): by its range alone.
    private static func rank(_ address: Address) -> Rank {
        switch address {
        case .v6(let b):
            if b.dropLast().allSatisfy({ $0 == 0 }), b[15] == 1 { return .loopback }
            if b.prefix(6).elementsEqual([0xfd, 0x7a, 0x11, 0x5c, 0xa1, 0xe0]) { return .tailscale }
            if b[0] == 0xfc || b[0] == 0xfd { return .lan }
            if b[0] == 0xfe, b[1] & 0xc0 == 0x80 { return .lan }
            if b[0..<10].allSatisfy({ $0 == 0 }), b[10] == 0xff, b[11] == 0xff { return rank(.v4(Array(b[12...]))) }
            return .other
        case .v4(let b):
            switch (b[0], b[1]) {
            case (127, _): return .loopback
            case (10, _), (192, 168), (169, 254): return .lan
            case (172, 16...31): return .lan
            case (100, 64...127): return .tailscale
            default: return .other
            }
        }
    }
}
