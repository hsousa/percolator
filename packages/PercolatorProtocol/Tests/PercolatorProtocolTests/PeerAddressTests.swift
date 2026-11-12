import Testing
@testable import PercolatorProtocol

@Suite(.timeLimit(.minutes(1))) struct PeerAddressTests {
    @Test func ipv6AddressesInOneSlash64ShareAKey() {
        let a = PeerAddress.rateKey("2001:db8:1:2:aaaa::1")
        #expect(a == PeerAddress.rateKey("2001:db8:1:2:ffff:ffff:ffff:ffff"))
        #expect(a == PeerAddress.rateKey("2001:0DB8:0001:0002::"))
        #expect(a != PeerAddress.rateKey("2001:db8:1:3::1"))
        #expect(a == "2001:db8:1:2::/64")
    }

    @Test func ipv4IsKeyedByTheWholeAddressMappedOrNot() {
        #expect(PeerAddress.rateKey("192.0.2.7") == "192.0.2.7")
        #expect(PeerAddress.rateKey("::ffff:192.0.2.7") == "192.0.2.7")
        #expect(PeerAddress.rateKey("::ffff:c000:207") == "192.0.2.7")
        #expect(PeerAddress.rateKey("192.0.2.8") != PeerAddress.rateKey("192.0.2.7"))
    }

    @Test func aScopeIsIgnoredAndAnythingElseIsItsOwnKey() {
        #expect(PeerAddress.rateKey("fe80::1%en0") == PeerAddress.rateKey("fe80::2"))
        #expect(PeerAddress.rateKey("unknown") == "unknown")
        #expect(PeerAddress.rateKey("") == "")
        #expect(PeerAddress.rateKey("host.example") == "host.example")
    }
}
