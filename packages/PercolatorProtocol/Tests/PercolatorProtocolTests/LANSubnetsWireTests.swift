import Foundation
import Testing
@testable import PercolatorProtocol

// Issue #969: the welcome and the pairing link name the LAN subnets of the host's address routes, so a client skips a LAN
// address on a network it isn't on.

@Suite(.timeLimit(.minutes(1))) struct LANSubnetsWireTests {
    private func welcome(_ lanSubnets: [String]?) -> Welcome {
        Welcome(
            protocolVersion: 140, daemonVersion: "1", hostID: HostID(rawValue: "h"), snapshot: Snapshot(projects: [], sessions: []), seq: 1,
            routes: ["ws://192.168.1.5:7777"], lanSubnets: lanSubnets
        )
    }

    private func decodedWelcome(lanSubnets json: String) throws -> Welcome {
        let text = #"{"protocolVersion":140,"daemonVersion":"1","hostID":"h","snapshot":{"projects":[],"sessions":[]},"seq":1,"lanSubnets":"#
            + json + "}"
        return try PercolatorJSON.decoder().decode(Welcome.self, from: Data(text.utf8))
    }

    @Test func welcomeCarriesTheSubnetsAndOmitsThemWhenNil() throws {
        let encoded = try PercolatorJSON.encoder().encode(welcome(["192.168.1.0/24", "fd00::/64"]))
        let object = try JSONSerialization.jsonObject(with: encoded) as? [String: Any]
        #expect(object?["lanSubnets"] as? [String] == ["192.168.1.0/24", "fd00::/64"])
        #expect(try PercolatorJSON.decoder().decode(Welcome.self, from: encoded).lanSubnets == ["192.168.1.0/24", "fd00::/64"])
        let without = String(decoding: try PercolatorJSON.encoder().encode(welcome(nil)), as: UTF8.self)
        #expect(!without.contains("lanSubnets"))
    }

    @Test func welcomeSubnetsDecodeLossily() throws {
        // Canonicalised; not-a-subnet, Tailscale, catch-all and duplicates dropped.
        let mixed = try decodedWelcome(lanSubnets: #"["192.168.1.5/24", "tailscale", "nonsense", 7, "0.0.0.0/0", "192.168.1.0/24", "10.0.0.0/8"]"#)
        #expect(mixed.lanSubnets == ["192.168.1.0/24", "10.0.0.0/8"])
        #expect(try decodedWelcome(lanSubnets: #""192.168.1.0/24""#).lanSubnets == nil)
        #expect(try decodedWelcome(lanSubnets: "[]").lanSubnets == [])
        let many = (1...10).map { #""10.0.\#($0).0/24""# }.joined(separator: ",")
        #expect(try decodedWelcome(lanSubnets: "[\(many)]").lanSubnets == (1...8).map { "10.0.\($0).0/24" })
    }

    @Test func subnetCleanerIsTheOneRule() {
        #expect(RemoteNetwork.maxLANSubnets == 8)
        #expect(RemoteNetwork.lanSubnets(["10.6.10.9/24", "tailscale", "10.6.10.0/24", "x", "::/0"]) == ["10.6.10.0/24"])
    }

    private static let key = Data(repeating: 1, count: 32)
    private static let token = Data(repeating: 2, count: InvitationProofs.tokenLength)

    private func link(_ subnets: [String]) -> PairingLink {
        PairingLink(
            scheme: PairingLink.releaseScheme, hostKey: Self.key, token: Self.token, expiresAt: Date(timeIntervalSince1970: 100), hostName: "Studio",
            urls: ["ws://192.168.1.5:7777"], lanSubnets: subnets
        )
    }

    @Test func linkCarriesTheSubnets() throws {
        let text = try link(["192.168.1.0/24", "fd00::/64"]).formatted()
        #expect(text.hasSuffix("&u=ws%3A%2F%2F192.168.1.5%3A7777&s=192.168.1.0%2F24&s=fd00%3A%3A%2F64"))
        #expect(try PairingLink.parse(text).lanSubnets == ["192.168.1.0/24", "fd00::/64"])
        #expect(try !link([]).formatted().contains("&s="))
    }

    @Test func linkSubnetsParseLossilyAndAnOlderLinkHasNone() throws {
        let older = try link([]).formatted()
        #expect(try PairingLink.parse(older).lanSubnets == [])
        let hostile = older + "&s=tailscale&s=nonsense&s=192.168.1.9%2F24&s=192.168.1.0%2F24&s=0.0.0.0%2F0"
        #expect(try PairingLink.parse(hostile).lanSubnets == ["192.168.1.0/24"])
        let many = older + (1...10).map { "&s=10.0.\($0).0%2F24" }.joined()
        #expect(try PairingLink.parse(many).lanSubnets == (1...8).map { "10.0.\($0).0/24" })
    }

    @Test func formattingCleansTheSubnetsToo() throws {
        let text = try link(["tailscale", "10.0.0.7/24"]).formatted()
        #expect(try PairingLink.parse(text).lanSubnets == ["10.0.0.0/24"])
        #expect(!text.contains("tailscale"))
    }
}
