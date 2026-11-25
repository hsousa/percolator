import Foundation

/// Hosts on this Mac or a private network (ADR 0024), the approval-side twin of the browser host's `PrivateHostKey`
/// (`helpers/browser-host/src/policy.cc`): keep the two in step.
public enum PrivateHost {
    /// The approval site of a private host (an exact host, any port; `localhost`, `127.0.0.1` and `::1` are one), nil
    /// for a public or link-local one. `host` is canonical, as `PublicSuffix.site(forHost:)` accepts it.
    public static func key(forHost raw: String) -> String? {
        var host = raw.lowercased()
        while host.hasSuffix(".") { host.removeLast() }
        if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        guard !host.isEmpty else { return nil }
        if host.contains(":") { return ipv6Key(host) }
        var address = in_addr()
        if inet_pton(AF_INET, host, &address) == 1 {
            guard isPrivate(ipv4: UInt32(bigEndian: address.s_addr)) else { return nil }
            return host == "127.0.0.1" ? loopback : host
        }
        guard !host.split(separator: ".", omittingEmptySubsequences: false).contains("") else { return nil }
        if host == loopback { return loopback }
        let isPrivateName = !host.contains(".") || host == "localhost.localdomain" || suffixes.contains { host.hasSuffix($0) }
        return isPrivateName ? host : nil
    }

    private static let loopback = "localhost"
    private static let suffixes = [".localhost", ".local", ".lan", ".home.arpa", ".internal", ".ts.net"]

    /// Loopback, "this network", RFC 1918, CGNAT (tailnets), multicast and limited broadcast; never link-local.
    private static func isPrivate(ipv4 address: UInt32) -> Bool {
        let ranges: [(UInt32, UInt32)] = [
            (0x0000_0000, 0xFF00_0000), (0x7F00_0000, 0xFF00_0000), (0x0A00_0000, 0xFF00_0000), (0xAC10_0000, 0xFFF0_0000),
            (0xC0A8_0000, 0xFFFF_0000), (0x6440_0000, 0xFFC0_0000), (0xE000_0000, 0xF000_0000), (0xFFFF_FFFF, 0xFFFF_FFFF),
        ]
        return ranges.contains { address & $0.1 == $0.0 }
    }

    private static func ipv6Key(_ host: String) -> String? {
        var address = in6_addr()
        guard inet_pton(AF_INET6, host, &address) == 1 else { return nil }
        let bytes = withUnsafeBytes(of: &address) { Array($0) }
        let words = stride(from: 0, to: 16, by: 2).map { UInt16(bytes[$0]) << 8 | UInt16(bytes[$0 + 1]) }
        // IPv4 carried in IPv6 (mapped, compatible, translated, NAT64) reaches the embedded address.
        let zero64 = words[0...3].allSatisfy { $0 == 0 }
        let mapped = zero64 && words[4] == 0 && (words[5] == 0xFFFF || words[5] == 0)
        let translated = zero64 && words[4] == 0xFFFF && words[5] == 0
        let nat64 = words[0] == 0x64 && words[1] == 0xFF9B && words[2...5].allSatisfy { $0 == 0 }
        if mapped || translated || nat64 {
            if mapped, words[5] == 0, words[6] == 0, words[7] == 1 { return loopback }
            guard isPrivate(ipv4: UInt32(words[6]) << 16 | UInt32(words[7])) else { return nil }
        } else if words[0] & 0xFE00 != 0xFC00, words[0] & 0xFFC0 != 0xFEC0, words[0] & 0xFF00 != 0xFF00 {
            return nil
        }
        var text = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        guard inet_ntop(AF_INET6, &address, &text, socklen_t(INET6_ADDRSTRLEN)) != nil else { return nil }
        return String(decoding: text.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
    }
}
