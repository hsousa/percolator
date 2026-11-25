import Foundation
import Network

/// An allowed network for remote access (#967): `tailscale` (this Mac's Tailscale addresses, whatever they are) or a CIDR
/// subnet (`10.6.10.0/24`, `2001:db8::/64`). THE rule for the daemon (what it listens on) and the clients (what Settings
/// shows and which routes they try).
public enum RemoteNetwork {
    public static let tailscale = "tailscale"

    /// The canonical form (host bits cleared, the address as `IPv4Address`/`IPv6Address` print it), or nil when `text` isn't
    /// `tailscale` or a CIDR with a prefix length of at least 1 (a wildcard subnet would listen everywhere).
    public static func canonical(_ text: String) -> String? {
        if text == tailscale { return tailscale }
        guard let (bytes, length) = parse(text) else { return nil }
        return render(masked(bytes, length), length)
    }

    /// The subnet `address` is on, given its interface's prefix length; nil for a prefix of 0 or a non-literal.
    public static func subnet(address: String, prefixLength: Int) -> String? {
        guard let bytes = literal(address), (1...(bytes.count * 8)).contains(prefixLength) else { return nil }
        return render(masked(bytes, prefixLength), prefixLength)
    }

    /// True when `address` (a literal, same family) is inside the CIDR `network`; false for `tailscale` (matched by
    /// interface kind, never by range) and anything that doesn't parse.
    public static func contains(_ network: String, address: String) -> Bool {
        guard let (net, length) = parse(network), let bytes = literal(address), bytes.count == net.count else { return false }
        return masked(bytes, length) == masked(net, length)
    }

    /// True for a bind address that listens on every interface: `0.0.0.0`, `::` (brackets allowed) and the IPv4-mapped
    /// any-address, in any spelling. THE rule for the daemon (needs `allInterfaces`) and the Mac pane (asks first).
    public static func isEveryInterface(_ address: String) -> Bool {
        var text = address
        if text.hasPrefix("["), text.hasSuffix("]") {
            text = String(text.dropFirst().dropLast())
            guard text.contains(":") else { return false }
        }
        guard let bytes = literal(text) else { return false }
        if bytes.allSatisfy({ $0 == 0 }) { return true }
        return bytes.count == 16 && bytes[0..<10].allSatisfy { $0 == 0 } && bytes[10] == 0xFF && bytes[11] == 0xFF
            && bytes[12...].allSatisfy { $0 == 0 }
    }

    /// = `PairingLink.maxURLs`: one subnet per address route at most.
    public static let maxLANSubnets = 8

    /// THE cleaner for the LAN subnets a host names (#969, welcome and pairing link, both ends): each canonicalised,
    /// `tailscale` and anything that isn't a subnet dropped, no duplicates, at most `maxLANSubnets`.
    public static func lanSubnets(_ raw: [String]) -> [String] {
        var subnets: [String] = []
        for entry in raw where subnets.count < maxLANSubnets {
            guard let subnet = canonical(entry), subnet != tailscale, !subnets.contains(subnet) else { continue }
            subnets.append(subnet)
        }
        return subnets
    }

    private static func parse(_ text: String) -> ([UInt8], Int)? {
        let parts = text.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, let bytes = literal(String(parts[0])) else { return nil }
        let lengthText = String(parts[1])
        guard let length = Int(lengthText), String(length) == lengthText, (1...(bytes.count * 8)).contains(length) else { return nil }
        return (bytes, length)
    }

    /// A plain IPv4/IPv6 literal (no zone, no brackets, no whitespace).
    private static func literal(_ text: String) -> [UInt8]? {
        guard !text.isEmpty, !text.contains(where: { $0 == "%" || $0 == "/" || $0 == "[" || $0.isWhitespace }) else { return nil }
        if text.contains(":") { return IPv6Address(text).map { [UInt8]($0.rawValue) } }
        return IPv4Address(text).map { [UInt8]($0.rawValue) }
    }

    private static func masked(_ bytes: [UInt8], _ length: Int) -> [UInt8] {
        bytes.enumerated().map { index, byte in
            let bits = min(max(length - index * 8, 0), 8)
            return bits == 8 ? byte : byte & UInt8(truncatingIfNeeded: 0xFF << (8 - bits))
        }
    }

    private static func render(_ bytes: [UInt8], _ length: Int) -> String? {
        let address: String? = bytes.count == 4
            ? IPv4Address(Data(bytes)).map { "\($0)" }
            : IPv6Address(Data(bytes)).map { "\($0)" }
        return address.map { "\($0)/\(length)" }
    }
}
