import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct InterfaceListerTests {
    private func raw(_ name: String, _ address: String, up: Bool = true, loopback: Bool = false) -> InterfaceLister.Raw {
        .init(name: name, address: address, isUp: up, isLoopback: loopback)
    }

    @Test func labelsAndKinds() {
        let result = InterfaceLister.list(raw: [
            raw("lo0", "127.0.0.1", loopback: true),
            raw("lo0", "::1", loopback: true),
            raw("en0", "192.168.1.5"),
            raw("en5", "10.0.0.7"),
            raw("utun3", "100.101.1.2"),
            raw("utun3", "fd7a:115c:a1e0::1"),
            raw("utun4", "10.9.9.9"),
            raw("bridge0", "172.16.0.1")
        ])
        #expect(result == [
            RemoteInterface(name: "lo0", address: "127.0.0.1", label: "Loopback (lo0)", kind: .loopback),
            RemoteInterface(name: "lo0", address: "::1", label: "Loopback (lo0)", kind: .loopback),
            RemoteInterface(name: "en0", address: "192.168.1.5", label: "Wi-Fi (en0)", kind: .wifi),
            RemoteInterface(name: "en5", address: "10.0.0.7", label: "Ethernet (en5)", kind: .ethernet),
            RemoteInterface(name: "utun3", address: "100.101.1.2", label: "Tailscale (utun3)", kind: .tailscale),
            RemoteInterface(name: "utun3", address: "fd7a:115c:a1e0::1", label: "Tailscale (utun3)", kind: .tailscale),
            RemoteInterface(name: "utun4", address: "10.9.9.9", label: "Other (utun4)", kind: .other),
            RemoteInterface(name: "bridge0", address: "172.16.0.1", label: "Other (bridge0)", kind: .other)
        ])
    }

    @Test func dropsLinkLocalDownAndWildcards() {
        let result = InterfaceLister.list(raw: [
            raw("en0", "169.254.3.4"),
            raw("en0", "fe80::1"),
            raw("en0", "FE80::2"),
            raw("en0", "feb0::1"),
            raw("en0", "febf::1"),
            raw("en0", "fec0::1"),
            raw("en1", "192.168.1.9", up: false),
            raw("en2", "0.0.0.0"),
            raw("en2", "::"),
            raw("en0", "192.168.1.5")
        ])
        #expect(result.map(\.address) == ["fec0::1", "192.168.1.5"])
    }

    @Test func tailscaleRangeIsExactly100_64_10() {
        let result = InterfaceLister.list(raw: [
            raw("utun1", "100.63.0.1"), raw("utun1", "100.64.0.1"), raw("utun1", "100.127.255.1"), raw("utun1", "100.128.0.1")
        ])
        #expect(result.map(\.kind) == [.other, .tailscale, .tailscale, .other])
    }

    @Test func addressesMatchesList() {
        #expect(InterfaceLister.addresses() == InterfaceLister.list().map(\.address))
    }

    @Test func systemInterfacesIncludeLoopback() {
        let all = InterfaceLister.systemInterfaces()
        #expect(all.contains { $0.isLoopback && $0.address == "127.0.0.1" })
        #expect(all.allSatisfy { !$0.address.contains("%") })
        #expect(InterfaceLister.list().contains { $0.kind == .loopback })
    }
}
