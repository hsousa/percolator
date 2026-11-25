import PercolatorProtocol
import Testing

@Suite(.timeLimit(.minutes(1))) struct PrivateHostTests {
    @Test(arguments: ["localhost", "LOCALHOST.", "127.0.0.1", "::1", "[::1]", "0:0:0:0:0:0:0:1"])
    func loopbackAliasesAreOneSite(host: String) {
        #expect(PrivateHost.key(forHost: host) == "localhost")
    }

    @Test(arguments: [
        ("127.0.0.2", "127.0.0.2"), ("0.0.0.0", "0.0.0.0"), ("10.1.2.3", "10.1.2.3"), ("172.16.0.1", "172.16.0.1"),
        ("172.31.255.255", "172.31.255.255"), ("192.168.1.10", "192.168.1.10"), ("100.64.0.1", "100.64.0.1"),
        ("224.0.0.1", "224.0.0.1"), ("255.255.255.255", "255.255.255.255"),
        ("fd00::1", "fd00::1"), ("FD00:0:0::0001", "fd00::1"), ("fec0::1", "fec0::1"), ("ff02::1", "ff02::1"),
        ("::", "::"), ("::ffff:192.168.1.1", "::ffff:192.168.1.1"), ("64:ff9b::a00:1", "64:ff9b::a00:1"),
        ("nas", "nas"), ("nas.lan", "nas.lan"), ("a.b.lan", "a.b.lan"), ("Printer.Local.", "printer.local"),
        ("a.localhost", "a.localhost"), ("localhost.localdomain", "localhost.localdomain"),
        ("router.home.arpa", "router.home.arpa"), ("db.corp.internal", "db.corp.internal"),
        ("nas.tail123.ts.net", "nas.tail123.ts.net"),
    ])
    func privateHostsAreTheirOwnExactSite(host: String, key: String) {
        #expect(PrivateHost.key(forHost: host) == key)
    }

    @Test(arguments: [
        "example.com", "lan.example.com", "ts.net.example.com", "8.8.8.8", "100.128.0.0", "172.32.0.1", "192.169.0.1",
        "169.254.169.254", "fe80::1", "2001:4860:4860::8888", "::ffff:8.8.8.8", "::ffff:169.254.1.1", "", "a..b",
    ])
    func publicAndLinkLocalHostsHaveNone(host: String) {
        #expect(PrivateHost.key(forHost: host) == nil)
    }

    /// The browser host reads a leading zero as octal (`0177.0.0.1` = 127.0.0.1): such a URL is never approvable.
    @Test(arguments: ["http://0177.0.0.1:3000/", "http://012.0.0.1/", "http://192.168.001.1/", "http://127.0.0.01/"])
    func leadingZeroAddressesHaveNoSite(url: String) {
        #expect(PublicSuffix.approvalSite(forURL: url) == nil)
    }

    @Test func approvalSiteIsTheExactHostWhenPrivateAndTheSiteOtherwise() {
        #expect(PublicSuffix.approvalSite(forURL: "http://nas.tail123.ts.net:8080/x") == "nas.tail123.ts.net")
        #expect(PublicSuffix.approvalSite(forURL: "http://127.0.0.1:4777/job") == "localhost")
        #expect(PublicSuffix.approvalSite(forURL: "http://[::1]/") == "localhost")
        #expect(PublicSuffix.approvalSite(forURL: "https://www.example.com/") == "example.com")
        #expect(PublicSuffix.approvalSite(forURL: "file:///tmp/a.html") == nil)
    }
}
