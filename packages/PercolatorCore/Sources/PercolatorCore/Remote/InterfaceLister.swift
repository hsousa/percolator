import Darwin
import Foundation
import PercolatorProtocol

/// The addresses this Mac could listen on, for the remote access settings.
enum InterfaceLister {
    struct Raw: Sendable, Equatable {
        var name: String
        var address: String
        var isUp: Bool
        var isLoopback: Bool
        /// From the netmask; nil when it has none or isn't contiguous.
        var prefixLength: Int?
    }

    /// Usable addresses (up, not link-local, never a wildcard, never a virtual interface) with a label and kind.
    /// Wi-Fi and Ethernet can't be told apart from the name alone: `en0` is taken as Wi-Fi, other `en*` as Ethernet (best effort).
    static func list(raw: [Raw] = systemInterfaces()) -> [RemoteInterface] {
        raw.compactMap { entry in
            guard entry.isUp, !isLinkLocal(entry.address), !RemoteConfigValidator.isWildcard(entry.address), !isVirtual(entry) else {
                return nil
            }
            let kind = kind(of: entry)
            return RemoteInterface(
                name: entry.name, address: entry.address, label: "\(title(kind)) (\(entry.name))", kind: kind,
                subnet: entry.prefixLength.flatMap { RemoteNetwork.subnet(address: entry.address, prefixLength: $0) }
            )
        }
    }

    /// Every IPv4/IPv6 address on this Mac, without zone ids.
    static func systemInterfaces() -> [Raw] {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return [] }
        defer { freeifaddrs(head) }
        var result: [Raw] = []
        for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let entry = pointer.pointee
            guard let sockaddr = entry.ifa_addr else { continue }
            let family = Int32(sockaddr.pointee.sa_family)
            guard family == AF_INET || family == AF_INET6 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let length = socklen_t(sockaddr.pointee.sa_len)
            guard getnameinfo(sockaddr, length, &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let address = String(decoding: host.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            guard !address.contains("%") else { continue }
            let flags = Int32(entry.ifa_flags)
            result.append(Raw(
                name: String(cString: entry.ifa_name), address: address,
                isUp: flags & IFF_UP != 0, isLoopback: flags & IFF_LOOPBACK != 0, prefixLength: prefixLength(entry.ifa_netmask, family: family)
            ))
        }
        return result
    }

    /// The netmask's leading one bits, nil when it is missing or not contiguous. A netmask's `sa_len` may stop short of
    /// the address (its trailing zero bytes left out): only `sa_len` bytes are read, the rest are zero.
    private static func prefixLength(_ mask: UnsafeMutablePointer<sockaddr>?, family: Int32) -> Int? {
        guard let mask else { return nil }
        let (offset, count) = family == AF_INET
            ? (MemoryLayout<sockaddr_in>.offset(of: \.sin_addr) ?? 4, 4)
            : (MemoryLayout<sockaddr_in6>.offset(of: \.sin6_addr) ?? 8, 16)
        let length = Int(mask.pointee.sa_len)
        let raw = UnsafeRawPointer(mask)
        let bytes = (0..<count).map { offset + $0 < length ? raw.load(fromByteOffset: offset + $0, as: UInt8.self) : 0 }
        let bits = bytes.flatMap { byte in (0..<8).map { byte & (0x80 >> $0) != 0 } }
        let ones = bits.prefix { $0 }.count
        return bits.dropFirst(ones).contains(true) ? nil : ones
    }

    /// Name prefixes (followed by a unit number) of interfaces no other device reaches this Mac through: VM and container
    /// bridges, AWDL/low-latency WLAN, the Apple internal network, tunnels, the hotspot and feth pairs.
    private static let virtualPrefixes = ["bridge", "vmenet", "vmnet", "veth", "docker", "awdl", "llw", "anpi", "gif", "stf", "ap", "vnic", "feth"]

    /// A virtual interface, or a `utun` that isn't Tailscale (another VPN, iCloud Private Relay, a system tunnel).
    private static func isVirtual(_ entry: Raw) -> Bool {
        if hasUnit(entry.name, after: "utun") { return !isTailscale(entry.address) }
        return virtualPrefixes.contains { hasUnit(entry.name, after: $0) }
    }

    private static func hasUnit(_ name: String, after prefix: String) -> Bool {
        guard name.hasPrefix(prefix) else { return false }
        let unit = name.dropFirst(prefix.count)
        return !unit.isEmpty && unit.allSatisfy(\.isASCII) && unit.allSatisfy(\.isNumber)
    }

    private static func kind(of entry: Raw) -> RemoteInterfaceKind {
        if entry.isLoopback || entry.name.hasPrefix("lo") { return .loopback }
        if entry.name.hasPrefix("utun"), isTailscale(entry.address) { return .tailscale }
        if entry.name == "en0" { return .wifi }
        if entry.name.hasPrefix("en") { return .ethernet }
        return .other
    }

    private static func title(_ kind: RemoteInterfaceKind) -> String {
        switch kind {
        case .wifi: "Wi-Fi"
        case .ethernet: "Ethernet"
        case .tailscale: "Tailscale"
        case .loopback: "Loopback"
        case .other: "Other"
        }
    }

    private static func isLinkLocal(_ address: String) -> Bool {
        var v4 = in_addr()
        if inet_pton(AF_INET, address, &v4) == 1 {
            return UInt32(bigEndian: v4.s_addr) & 0xFFFF_0000 == 0xA9FE_0000
        }
        var v6 = in6_addr()
        if inet_pton(AF_INET6, address, &v6) == 1 {
            let bytes = withUnsafeBytes(of: &v6) { Array($0) }
            return bytes[0] == 0xFE && bytes[1] & 0xC0 == 0x80
        }
        return false
    }

    /// 100.64.0.0/10 or fd7a:115c:a1e0::/48.
    private static func isTailscale(_ address: String) -> Bool {
        var v4 = in_addr()
        if inet_pton(AF_INET, address, &v4) == 1 {
            let value = UInt32(bigEndian: v4.s_addr)
            return value & 0xFFC0_0000 == 0x6440_0000
        }
        var v6 = in6_addr()
        if inet_pton(AF_INET6, address, &v6) == 1 {
            let bytes = withUnsafeBytes(of: &v6) { Array($0) }
            return bytes.prefix(6).elementsEqual([0xFD, 0x7A, 0x11, 0x5C, 0xA1, 0xE0])
        }
        return false
    }
}
