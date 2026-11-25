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
            raw("ppp0", "10.8.0.2"),
            raw("bridge0", "172.16.0.1")
        ])
        #expect(result == [
            RemoteInterface(name: "lo0", address: "127.0.0.1", label: "Loopback (lo0)", kind: .loopback),
            RemoteInterface(name: "lo0", address: "::1", label: "Loopback (lo0)", kind: .loopback),
            RemoteInterface(name: "en0", address: "192.168.1.5", label: "Wi-Fi (en0)", kind: .wifi),
            RemoteInterface(name: "en5", address: "10.0.0.7", label: "Ethernet (en5)", kind: .ethernet),
            RemoteInterface(name: "utun3", address: "100.101.1.2", label: "Tailscale (utun3)", kind: .tailscale),
            RemoteInterface(name: "utun3", address: "fd7a:115c:a1e0::1", label: "Tailscale (utun3)", kind: .tailscale),
            RemoteInterface(name: "ppp0", address: "10.8.0.2", label: "Other (ppp0)", kind: .other)
        ])
    }

    @Test(arguments: [
        "bridge100", "vmenet0", "vmnet8", "veth1", "docker0", "awdl0", "llw0", "anpi0", "gif0", "stf0", "ap1", "vnic0", "feth3", "utun4",
    ])
    func virtualInterfacesAreNeverListed(name: String) {
        #expect(InterfaceLister.list(raw: [raw(name, "192.168.64.1")]).isEmpty)
    }

    @Test func onlyTheVirtualPrefixFollowedByDigitsCounts() {
        // `apple0` is not `ap<n>`, and an `en` interface is real whatever its number.
        #expect(InterfaceLister.list(raw: [raw("apple0", "10.1.1.1"), raw("en12", "10.1.1.2")]).map(\.address) == ["10.1.1.1", "10.1.1.2"])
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
        #expect(result.map(\.address) == ["100.64.0.1", "100.127.255.1"], "a utun outside Tailscale's range is another VPN: virtual")
    }

    /// #967: each address carries the subnet of its network, from the interface's netmask.
    @Test func subnetsComeFromThePrefixLength() {
        let result = InterfaceLister.list(raw: [
            .init(name: "en0", address: "192.168.1.23", isUp: true, isLoopback: false, prefixLength: 24),
            .init(name: "en0", address: "2001:db8::42", isUp: true, isLoopback: false, prefixLength: 64),
            .init(name: "utun3", address: "100.101.1.2", isUp: true, isLoopback: false, prefixLength: 32),
            raw("en5", "10.0.0.7"),
        ])
        #expect(result.map(\.subnet) == ["192.168.1.0/24", "2001:db8::/64", "100.101.1.2/32", nil])
    }

    @Test func systemInterfacesIncludeLoopback() {
        let all = InterfaceLister.systemInterfaces()
        #expect(all.contains { $0.isLoopback && $0.address == "127.0.0.1" && $0.prefixLength == 8 })
        #expect(all.allSatisfy { !$0.address.contains("%") })
        #expect(InterfaceLister.list().contains { $0.kind == .loopback })
    }
}
