import PercolatorProtocol
import Testing
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct InvitationURLsTests {
    /// Listed interfaces as `InterfaceLister.list` gives them (kind from the name and address).
    private func listed(_ entries: [(String, String)]) -> [RemoteInterface] {
        InterfaceLister.list(raw: entries.map { .init(name: $0.0, address: $0.1, isUp: true, isLoopback: $0.0.hasPrefix("lo")) })
    }

    private func lan(_ addresses: String...) -> [RemoteInterface] {
        listed(addresses.map { ("en0", $0) })
    }

    @Test func ordersTailscaleBeforePrivateLANBeforeOthers() {
        let urls = InvitationURLs.build(listening: ["203.0.113.9:7777", "100.64.1.2:7777", "192.168.1.5:7777", "10.0.0.2:7777"])
        #expect(urls == ["ws://100.64.1.2:7777", "ws://192.168.1.5:7777", "ws://10.0.0.2:7777", "ws://203.0.113.9:7777"])
    }

    @Test func wildcardRanksByInterfaceAndNeverListsABridge() {
        // A VM bridge (192.168.64.1) is private by address but never reachable from another device.
        let interfaces = listed([
            ("bridge100", "192.168.64.1"), ("vmenet0", "192.168.65.1"), ("en0", "192.168.1.5"),
            ("utun4", "10.8.0.2"), ("utun3", "100.101.1.2"), ("en7", "10.0.0.7"), ("lo0", "127.0.0.1"),
        ])
        #expect(InvitationURLs.build(listening: ["0.0.0.0:7777"], interfaces: interfaces)
            == ["ws://100.101.1.2:7777", "ws://192.168.1.5:7777", "ws://10.0.0.7:7777"])
    }

    @Test func aLiteralBindRanksByItsInterface() {
        // 10.8.0.2 on an `other` interface (a PPP link, say) ranks after the LAN despite its private address.
        let interfaces = listed([("ppp0", "10.8.0.2"), ("en0", "192.168.1.5"), ("utun3", "fd7a:115c:a1e0::1")])
        #expect(InvitationURLs.build(listening: ["10.8.0.2:7777", "192.168.1.5:7777", "[fd7a:115c:a1e0::1]:7777"], interfaces: interfaces)
            == ["ws://[fd7a:115c:a1e0::1]:7777", "ws://192.168.1.5:7777", "ws://10.8.0.2:7777"])
    }

    @Test func capsAtEightKeepingTailscale() {
        let lans = (1...9).map { ("en\($0)", "10.0.0.\($0)") }
        let interfaces = listed(lans + [("utun3", "100.101.1.2")])
        let urls = InvitationURLs.build(listening: ["0.0.0.0:7777"], interfaces: interfaces)
        #expect(InvitationURLs.maxRoutes == 8)
        #expect(urls.count == 8)
        #expect(urls.first == "ws://100.101.1.2:7777")
    }

    @Test func loopbackOnlyWhenItIsTheOnlyAddress() {
        #expect(InvitationURLs.build(listening: ["127.0.0.1:7777"]) == ["ws://127.0.0.1:7777"])
        #expect(InvitationURLs.build(listening: ["[::1]:7777"]) == ["ws://[::1]:7777"])
        #expect(InvitationURLs.build(listening: ["127.0.0.1:7777", "192.168.1.5:7777"]) == ["ws://192.168.1.5:7777"])
    }

    @Test func withoutLoopbackNeverFallsBackToIt() {
        #expect(InvitationURLs.build(listening: ["127.0.0.1:7000"], includeLoopback: false).isEmpty)
        #expect(InvitationURLs.build(listening: ["[::1]:7000"], includeLoopback: false).isEmpty)
        #expect(InvitationURLs.build(listening: ["127.0.0.1:7000", "192.168.1.5:7000"], includeLoopback: false) == ["ws://192.168.1.5:7000"])
        #expect(InvitationURLs.build(listening: ["127.0.0.1:7000"]) == ["ws://127.0.0.1:7000"])
    }

    @Test func ipv6AddressesAreBracketedAndClassified() {
        #expect(InvitationURLs.build(listening: ["[2001:db8::1]:7777", "[fd00::1]:7777", "[fe80::1]:7777"])
            == ["ws://[fd00::1]:7777", "ws://[fe80::1]:7777", "ws://[2001:db8::1]:7777"])
    }

    @Test func capsAtEightAndDropsDuplicates() {
        let listening = (1...10).map { "10.0.0.\($0):7777" } + ["10.0.0.1:7777"]
        let urls = InvitationURLs.build(listening: listening)
        #expect(urls == (1...8).map { "ws://10.0.0.\($0):7777" })
    }

    @Test func wildcardIsExpandedWithTheInterfaceList() {
        #expect(InvitationURLs.build(listening: ["0.0.0.0:7777"], interfaces: listed([("en0", "192.168.1.5"), ("lo0", "127.0.0.1")])) == ["ws://192.168.1.5:7777"])
        #expect(InvitationURLs.build(listening: ["[::]:7777"], interfaces: lan("fd00::2")) == ["ws://[fd00::2]:7777"])
        #expect(InvitationURLs.build(listening: ["0.0.0.0:7777"]).isEmpty)
    }

    @Test func wildcardTakesOnlyItsOwnFamily() {
        let interfaces = lan("192.168.1.5", "fd00::2")
        #expect(InvitationURLs.build(listening: ["0.0.0.0:7777"], interfaces: interfaces) == ["ws://192.168.1.5:7777"])
        #expect(InvitationURLs.build(listening: ["[::]:7777"], interfaces: interfaces) == ["ws://[fd00::2]:7777"])
    }

    @Test func malformedEntriesAreSkipped() {
        #expect(InvitationURLs.build(listening: ["nonsense", "192.168.1.5", "192.168.1.5:99999", "10.0.0.2:7777"]) == ["ws://10.0.0.2:7777"])
        #expect(InvitationURLs.build(listening: []).isEmpty)
    }

    @Test(arguments: [":7777", "[]:7777", "10.0.0.2:0", "10.0.0.2:80a", "10.0.0.2:", "10.0.0.2:-1", "10.0.0.2:65536"])
    func hostileEntriesAreSkipped(entry: String) {
        #expect(InvitationURLs.build(listening: [entry]).isEmpty)
    }

    // An unbracketed IPv6 entry is ambiguous ("fd00::1" would split into host "fd00:" and port 1), and
    // RemoteListener.display always brackets, so unbracketed IPv6 entries are skipped.
    @Test(arguments: ["fd00::1:7777", "fd00::1", "2001:db8::1"])
    func unbracketedIPv6IsSkipped(entry: String) {
        #expect(InvitationURLs.build(listening: [entry]).isEmpty)
    }

    @Test func portsAreCanonical() {
        #expect(InvitationURLs.build(listening: ["10.0.0.2:+80", "10.0.0.2:007777", "10.0.0.2: 80", "10.0.0.2:7777"]) == ["ws://10.0.0.2:7777"])
    }

    @Test(arguments: [
        ("[fc::1]:1", "other"), ("[fd::1]:1", "other"), ("[fe8::1]:1", "other"), ("[fec0::1]:1", "other"),
        ("[fcc0::1]:1", "private"), ("[fd00::1]:1", "private"), ("[fe80::1]:1", "private"), ("[febf::1]:1", "private"),
        ("[::ffff:10.0.0.1]:1", "private"),
    ])
    func ipv6ClassificationUsesBytes(entry: String, kind: String) throws {
        // Private entries tie with the reference and keep listener order (first); others rank after it.
        let urls = InvitationURLs.build(listening: [entry, "10.0.0.1:1"])
        try #require(urls.count == 2)
        #expect((urls[0] == "ws://10.0.0.1:1") == (kind == "other"))
    }

    @Test func ipv4MappedLoopbackIsLoopback() {
        #expect(InvitationURLs.build(listening: ["[::ffff:127.0.0.1]:1", "203.0.113.9:1"]) == ["ws://203.0.113.9:1"])
    }

    @Test(arguments: ["[fe80::1%en0]:7777", "mac.local:7777", "10.0.0.2 :7777", "[fe80::1/64]:7777", "[::0]:7777", "[0:0:0:0:0:0:0:0]:7777", "0.0.0.0:7777"])
    func zoneHostnameAndUnlistedWildcardsYieldNothing(entry: String) {
        #expect(InvitationURLs.build(listening: [entry]).isEmpty)
    }

    @Test func wildcardVariantsExpandWithInterfaces() {
        #expect(InvitationURLs.build(listening: ["[::0]:7777"], interfaces: lan("fd00::2")) == ["ws://[fd00::2]:7777"])
        #expect(InvitationURLs.build(listening: ["[0:0:0:0:0:0:0:0]:7777"], interfaces: lan("fd00::2")) == ["ws://[fd00::2]:7777"])
    }

    @Test func wildcardWithOnlyLoopbackInterfacesReturnsTheLoopbackRoute() {
        #expect(InvitationURLs.build(listening: ["0.0.0.0:7777"], interfaces: listed([("lo0", "127.0.0.1")])) == ["ws://127.0.0.1:7777"])
    }

    @Test func wildcardInterfaceEntriesAreValidated() {
        #expect(InvitationURLs.build(listening: ["0.0.0.0:7777"], interfaces: lan("fe80::1%en0", "mac.local", "10.0.0.2")) == ["ws://10.0.0.2:7777"])
    }

    @Test(arguments: ["127.0.0.1", "127.1.2.3", "127.255.255.254"])
    func loopbackV4VariantsAreDroppedBesideARoutableAddress(host: String) {
        #expect(InvitationURLs.build(listening: ["\(host):7777", "203.0.113.9:7777"]) == ["ws://203.0.113.9:7777"])
        #expect(InvitationURLs.build(listening: ["\(host):7777"]) == ["ws://\(host):7777"])
    }

    @Test func loopbackV6IsDroppedBesideARoutableAddress() {
        #expect(InvitationURLs.build(listening: ["[::1]:7777", "[2001:db8::1]:7777"]) == ["ws://[2001:db8::1]:7777"])
    }

    @Test func the172PrivateRangeIsExactly16To31() {
        let urls = InvitationURLs.build(listening: ["172.15.0.1:7777", "172.32.0.1:7777", "172.16.0.1:7777", "172.31.0.1:7777"])
        #expect(urls == ["ws://172.16.0.1:7777", "ws://172.31.0.1:7777", "ws://172.15.0.1:7777", "ws://172.32.0.1:7777"])
    }

    @Test func theTailscaleRangeIsExactly64To127() {
        let urls = InvitationURLs.build(listening: ["100.63.0.1:7777", "100.128.0.1:7777", "100.64.0.1:7777", "100.127.0.1:7777", "10.0.0.1:7777"])
        #expect(urls == ["ws://100.64.0.1:7777", "ws://100.127.0.1:7777", "ws://10.0.0.1:7777", "ws://100.63.0.1:7777", "ws://100.128.0.1:7777"])
    }

    @Test func linkLocalCountsAsPrivate() {
        let urls = InvitationURLs.build(listening: ["203.0.113.9:7777", "169.254.1.1:7777"])
        #expect(urls == ["ws://169.254.1.1:7777", "ws://203.0.113.9:7777"])
    }
}
