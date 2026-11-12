import Darwin

/// Groups peer addresses for per-source limits (ADR 0007): an IPv6 peer by its /64 (one host usually holds a whole
/// /64 and can rotate addresses inside it), IPv4 and IPv4-mapped IPv6 by the address. Anything else (no address,
/// a name) is its own group.
public enum PeerAddress {
    /// `"a:b:c:d::/64"` (lowercase hex, no leading zeros) for IPv6, dotted quad for IPv4; else `address` unchanged.
    /// A zone (`%en0`) is ignored.
    public static func rateKey(_ address: String) -> String {
        let bare = address.split(separator: "%", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? address
        var v4 = in_addr()
        if inet_pton(AF_INET, bare, &v4) == 1 {
            return withUnsafeBytes(of: &v4) { dotted($0[0..<4]) }
        }
        var v6 = in6_addr()
        guard inet_pton(AF_INET6, bare, &v6) == 1 else { return address }
        let bytes = withUnsafeBytes(of: &v6) { Array($0) }
        if bytes[0..<10].allSatisfy({ $0 == 0 }), bytes[10] == 0xFF, bytes[11] == 0xFF {
            return dotted(bytes[12..<16])
        }
        let groups = stride(from: 0, to: 8, by: 2).map { String(UInt16(bytes[$0]) << 8 | UInt16(bytes[$0 + 1]), radix: 16) }
        return groups.joined(separator: ":") + "::/64"
    }

    private static func dotted<C: Collection>(_ bytes: C) -> String where C.Element == UInt8 {
        bytes.map(String.init).joined(separator: ".")
    }
}
