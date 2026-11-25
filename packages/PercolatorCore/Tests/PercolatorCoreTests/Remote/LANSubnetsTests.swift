import CryptoKit
import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

// Issue #969: the welcome and the invitation link name the LAN subnets of the bound addresses, so a client skips a LAN
// address on a network it isn't on.

@Suite(.timeLimit(.minutes(1))) struct LANSubnetsTests {
    private func interface(_ name: String, _ address: String, _ kind: RemoteInterfaceKind, _ subnet: String?) -> RemoteInterface {
        RemoteInterface(name: name, address: address, label: name, kind: kind, subnet: subnet)
    }

    private var home: [RemoteInterface] {
        [
            interface("lo0", "127.0.0.1", .loopback, "127.0.0.0/8"),
            interface("en0", "192.168.1.5", .wifi, "192.168.1.0/24"),
            interface("en0", "fd00::5", .wifi, "fd00::/64"),
            interface("en1", "10.6.10.5", .ethernet, "10.6.10.0/24"),
            interface("ppp0", "10.8.0.2", .other, "10.8.0.0/16"),
            interface("utun3", "100.101.1.2", .tailscale, "100.101.1.2/32"),
        ]
    }

    @Test func subnetsOfTheBoundLANAddressesOnly() {
        let subnets = InvitationURLs.lanSubnets(
            listening: ["192.168.1.5:7777", "10.8.0.2:7777", "100.101.1.2:7777", "127.0.0.1:7777", "[fd00::5]:7777"], interfaces: home
        )
        // Listener order; never Tailscale or loopback; the Ethernet one isn't bound.
        #expect(subnets == ["192.168.1.0/24", "10.8.0.0/16", "fd00::/64"])
    }

    @Test func aWildcardTakesItsFamilysSubnets() {
        #expect(InvitationURLs.lanSubnets(listening: ["0.0.0.0:7777"], interfaces: home) == ["192.168.1.0/24", "10.6.10.0/24", "10.8.0.0/16"])
        #expect(InvitationURLs.lanSubnets(listening: ["[::]:7777"], interfaces: home) == ["fd00::/64"])
    }

    @Test func anAddressOnNoListedInterfaceOrWithoutASubnetNamesNone() {
        #expect(InvitationURLs.lanSubnets(listening: ["192.168.9.9:7777"], interfaces: home).isEmpty)
        let noSubnet = [interface("en0", "192.168.1.5", .wifi, nil)]
        #expect(InvitationURLs.lanSubnets(listening: ["192.168.1.5:7777"], interfaces: noSubnet).isEmpty)
        #expect(InvitationURLs.lanSubnets(listening: ["nonsense"], interfaces: home).isEmpty)
    }

    @Test func twoAddressesOnOneSubnetNameItOnce() {
        let interfaces = home + [interface("en0", "192.168.1.6", .wifi, "192.168.1.0/24")]
        #expect(InvitationURLs.lanSubnets(listening: ["192.168.1.5:7777", "192.168.1.6:7777"], interfaces: interfaces) == ["192.168.1.0/24"])
    }

    @Test func welcomeAndInvitationCarryTheSubnets() async throws {
        let wifi = interface("en0", "192.168.1.5", .wifi, "192.168.1.0/24")
        let f = try await RemoteFixture(listening: ["192.168.1.5:7777"], listInterfaces: { [wifi] })
        let expected = ["192.168.1.0/24"]
        let key = Curve25519.KeyAgreement.PrivateKey()
        try await f.pair(key)
        let (peer, _, _) = try await f.remoteClient(key: key)
        let response = try await peer.request(.hello(Hello(protocolVersion: ProtocolVersion.current, clientKind: .test)))
        guard case .welcome(let welcome) = response else { throw PeerError.unexpected(String(describing: response)) }
        #expect(welcome.lanSubnets == expected)
        let created = await f.remote.handle(.invitationCreate)
        guard case .invitation(let invitation) = created else { throw PeerError.unexpected(String(describing: created)) }
        #expect(try PairingLink.parse(invitation.link).lanSubnets == expected)
        await f.finish()
    }

    @Test func noSubnetsWhileTheAddressesAreMoving() async throws {
        let wifi = interface("en0", "192.168.1.5", .wifi, "192.168.1.0/24")
        let f = try await RemoteFixture(listening: ["192.168.1.5:7777"], listInterfaces: { [wifi] })
        #expect(await f.remote.advertisedLANSubnets() == ["192.168.1.0/24"])
        let gate = Gate()
        f.remote.onReconfigure { _ in await gate.wait() }
        let moving = Task { await f.configure(RemoteConfigureParams(port: 8888)) }
        #expect(await pollUntil { gate.entered == 1 })
        #expect(await f.remote.advertisedLANSubnets() == nil)
        gate.open()
        _ = await moving.value
        await f.finish()
    }
}
