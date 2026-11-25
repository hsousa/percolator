import Darwin
import Foundation
import PercolatorProtocol

/// Which of a host's routes this device dials (#969): a private-LAN address (`RouteKind.localNetwork` IP literal) inside
/// one of the host's LAN subnets is skipped unless this device has an address in that subnet too, so a device on
/// another network never sends a handshake to a stranger at the same private address. Names, Tailscale and public
/// addresses, an address no subnet names, and the route that last worked are always kept; no subnets known (an older
/// host) keeps everything.
enum LANRoutes {
    static func kept(_ routes: [RemoteRoute], lanSubnets: [String]?, lastGood: URL?, deviceAddresses: [String]) -> [RemoteRoute] {
        let subnets = RemoteNetwork.lanSubnets(lanSubnets ?? [])
        guard !subnets.isEmpty else { return routes }
        return routes.filter { route in
            guard route.url != lastGood, RouteKind(url: route.url) == .localNetwork, let raw = route.url.host() else { return true }
            let host = raw.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
            let holding = subnets.filter { RemoteNetwork.contains($0, address: host) }
            guard !holding.isEmpty else { return true }
            return holding.contains { subnet in deviceAddresses.contains { RemoteNetwork.contains(subnet, address: $0) } }
        }
    }
}

/// This device's own IP addresses (up interfaces, numeric, zone dropped), read on each connect.
public enum DeviceAddresses {
    public static func current() -> [String] {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0 else { return [] }
        defer { freeifaddrs(first) }
        var addresses: [String] = []
        var cursor = first
        while let entry = cursor?.pointee {
            defer { cursor = entry.ifa_next }
            guard entry.ifa_flags & UInt32(IFF_UP) != 0, let address = entry.ifa_addr else { continue }
            let family = Int32(address.pointee.sa_family)
            guard family == AF_INET || family == AF_INET6 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let named = getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0
            let text = String(decoding: host.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            if named { addresses.append(String(text.prefix { $0 != "%" })) }
        }
        return addresses
    }
}
