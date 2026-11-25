import Foundation
import Testing
@testable import PercolatorProtocol

/// Allowed networks (139, #967): `RemoteStatus.networks`, `RemoteConfigureParams.networks`, `RemoteInterface.subnet`, and
/// `RemoteNetwork`, THE network rule for the daemon and the clients.
@Suite(.timeLimit(.minutes(1))) struct RemoteNetworksWireTests {
    private func json(_ value: some Encodable) throws -> String {
        String(decoding: try PercolatorJSON.encoder().encode(value), as: UTF8.self)
    }

    private func decode<T: Decodable>(_ type: T.Type, _ text: String) throws -> T {
        try PercolatorJSON.decoder().decode(T.self, from: Data(text.utf8))
    }

    @Test func goldens() throws {
        let params = RemoteConfigureParams(networks: ["tailscale", "10.6.10.0/24"])
        let paramsJSON = try json(params)
        #expect(paramsJSON == #"{"networks":["tailscale","10.6.10.0/24"]}"#)
        let interface = RemoteInterface(name: "en0", address: "10.6.10.5", label: "Wi-Fi (en0)", kind: .wifi, subnet: "10.6.10.0/24")
        let interfaceJSON = try json(interface)
        #expect(interfaceJSON == #"{"address":"10.6.10.5","kind":"wifi","label":"Wi-Fi (en0)","name":"en0","subnet":"10.6.10.0/24"}"#)
        let status = RemoteStatus(enabled: true, listening: [], connections: 0, networks: ["tailscale"])
        let statusJSON = try json(status)
        #expect(statusJSON == #"{"connections":0,"enabled":true,"listening":[],"networks":["tailscale"]}"#)
    }

    @Test func olderPeersOmitTheFields() throws {
        #expect(try decode(RemoteStatus.self, #"{"enabled":true,"listening":[],"connections":0}"#).networks == nil)
        #expect(try decode(RemoteConfigureParams.self, "{}").networks == nil)
        let interface = try decode(RemoteInterface.self, #"{"name":"en0","address":"10.0.0.2","label":"Wi-Fi","kind":"wifi"}"#)
        #expect(interface.subnet == nil)
    }

    @Test func malformedOptionalFieldsReadAsNone() throws {
        #expect(try decode(RemoteStatus.self, #"{"enabled":true,"listening":[],"connections":0,"networks":7}"#).networks == nil)
        let interface = try decode(RemoteInterface.self, #"{"name":"en0","address":"10.0.0.2","label":"Wi-Fi","kind":"wifi","subnet":[]}"#)
        #expect(interface.subnet == nil)
    }

    @Test func aMalformedConfigureFailsTheRequestInsteadOfReadingAsNoChange() {
        #expect(throws: (any Error).self) { try decode(RemoteConfigureParams.self, #"{"networks":"tailscale"}"#) }
    }

    @Test func canonicalFormMasksTheHostBitsAndRefusesEverything() {
        #expect(RemoteNetwork.canonical("tailscale") == "tailscale")
        #expect(RemoteNetwork.canonical("10.6.10.7/24") == "10.6.10.0/24")
        #expect(RemoteNetwork.canonical("192.168.1.1/32") == "192.168.1.1/32")
        #expect(RemoteNetwork.canonical("2001:DB8:0:1::5/64") == "2001:db8:0:1::/64")
        #expect(RemoteNetwork.canonical("fd00::1/8") == "fd00::/8")
        for bad in ["", "Tailscale", "10.0.0.0", "10.0.0.0/33", "10.0.0.0/-1", "10.0.0.0/ 8", "10.0.0.0/08", "0.0.0.0/0", "10.0.0.0/0", "::/0",
                    "2001:db8::/129", "host.local/24", "10.0.0.0/24/1", "fe80::1%en0/64", " 10.0.0.0/24"] {
            #expect(RemoteNetwork.canonical(bad) == nil, "\(bad)")
        }
    }

    @Test func subnetOfAnAddressAndItsPrefix() {
        #expect(RemoteNetwork.subnet(address: "192.168.1.23", prefixLength: 24) == "192.168.1.0/24")
        #expect(RemoteNetwork.subnet(address: "2001:db8::42", prefixLength: 64) == "2001:db8::/64")
        #expect(RemoteNetwork.subnet(address: "10.0.0.1", prefixLength: 0) == nil)
        #expect(RemoteNetwork.subnet(address: "nope", prefixLength: 24) == nil)
    }

    @Test func containsMatchesTheFamilyAndPrefix() {
        #expect(RemoteNetwork.contains("10.6.10.0/24", address: "10.6.10.200"))
        #expect(!RemoteNetwork.contains("10.6.10.0/24", address: "10.6.11.1"))
        #expect(RemoteNetwork.contains("10.0.0.0/8", address: "10.255.0.1"))
        #expect(RemoteNetwork.contains("172.16.0.0/12", address: "172.31.255.255"))
        #expect(!RemoteNetwork.contains("172.16.0.0/12", address: "172.32.0.1"))
        #expect(RemoteNetwork.contains("2001:db8::/64", address: "2001:db8::1"))
        #expect(!RemoteNetwork.contains("2001:db8::/64", address: "2001:db8:0:1::1"))
        #expect(!RemoteNetwork.contains("10.0.0.0/8", address: "::ffff:10.0.0.1"))
        #expect(!RemoteNetwork.contains("tailscale", address: "100.64.0.1"))
        #expect(!RemoteNetwork.contains("10.0.0.0/8", address: "bogus"))
    }

    /// The any-address in every spelling a bind can carry; the Mac pane asks before turning one on.
    @Test(arguments: ["0.0.0.0", "::", "[::]", "0:0:0:0:0:0:0:0", "::ffff:0.0.0.0", "[::ffff:0:0]"])
    func everyInterfaceAddresses(address: String) {
        #expect(RemoteNetwork.isEveryInterface(address))
    }

    @Test(arguments: ["127.0.0.1", "::1", "192.168.1.20", "::ffff:127.0.0.1", "0.0.0.1", "[0.0.0.0]", "", "nope", "::%en0"])
    func otherAddressesAreNotEveryInterface(address: String) {
        #expect(!RemoteNetwork.isEveryInterface(address))
    }
}
