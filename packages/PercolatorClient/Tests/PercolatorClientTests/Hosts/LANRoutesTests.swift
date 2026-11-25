import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

// Issue #969: a client skips a host's LAN address route on a network it isn't on (a phone elsewhere would otherwise
// send a handshake to someone else's 192.168.1.x).

@Suite(.timeLimit(.minutes(1))) struct LANRoutesTests {
    private static let lan = URL(string: "ws://192.168.1.20:7420")!
    private static let otherLAN = URL(string: "ws://10.6.10.5:7420")!
    private static let unknownLAN = URL(string: "ws://172.16.0.9:7420")!
    private static let tailscale = URL(string: "ws://100.101.1.2:7420")!
    private static let tailscaleName = URL(string: "ws://studio.tail1234.ts.net:7420")!
    private static let bonjour = URL(string: "ws://studio.local:7420")!
    private static let v6 = URL(string: "ws://[fd00::20]:7420")!
    private static let all = [lan, otherLAN, unknownLAN, tailscale, tailscaleName, bonjour, v6]
    private static let subnets = ["192.168.1.0/24", "10.6.10.0/24", "fd00::/64"]

    private func kept(_ urls: [URL], subnets: [String]?, device: [String], lastGood: URL? = nil) -> [URL] {
        LANRoutes.kept(urls.map { RemoteRoute(url: $0, hostOrigin: true) }, lanSubnets: subnets, lastGood: lastGood, deviceAddresses: device)
            .map(\.url)
    }

    @Test func onTheHostsLANEveryRouteStays() {
        #expect(kept(Self.all, subnets: Self.subnets, device: ["192.168.1.77", "10.6.10.40", "fd00::77"]) == Self.all)
    }

    @Test func aLANAddressOnANetworkThisDeviceIsntOnIsSkipped() {
        // On the Ethernet network only: the Wi-Fi addresses (v4 and v6) go, everything else stays.
        #expect(kept(Self.all, subnets: Self.subnets, device: ["10.6.10.40", "127.0.0.1", "fe80::1"])
            == [Self.otherLAN, Self.unknownLAN, Self.tailscale, Self.tailscaleName, Self.bonjour])
        // Elsewhere entirely (a phone on cellular): only names, Tailscale and the address no subnet names.
        #expect(kept(Self.all, subnets: Self.subnets, device: ["100.70.1.1", "203.0.113.5"])
            == [Self.unknownLAN, Self.tailscale, Self.tailscaleName, Self.bonjour])
    }

    @Test func nothingKnownTriesEverything() {
        #expect(kept(Self.all, subnets: nil, device: ["203.0.113.5"]) == Self.all)
        #expect(kept(Self.all, subnets: [], device: ["203.0.113.5"]) == Self.all)
    }

    @Test func theRouteThatLastWorkedIsAlwaysTried() {
        #expect(kept(Self.all, subnets: Self.subnets, device: [], lastGood: Self.lan).contains(Self.lan))
    }

    @Test func hostileSubnetsAreIgnored() {
        // Not a subnet, or a catch-all: never a reason to skip.
        #expect(kept([Self.lan], subnets: ["nonsense", "0.0.0.0/0"], device: ["10.0.0.1"]) == [Self.lan])
    }

    @Test func deviceAddressesAreThisDevicesInterfaces() {
        let addresses = DeviceAddresses.current()
        #expect(addresses.contains("127.0.0.1") || addresses.contains("::1"))
        #expect(!addresses.contains { $0.contains("%") })
    }

    // MARK: Stored with the host

    @Test func aHostKeepsItsSubnetsAcrossASave() throws {
        var host = RemoteHost(id: "h-00000001", name: "Studio", urls: [Self.lan])
        #expect(host.lanSubnets == nil)
        host.setLANSubnets(["192.168.1.9/24", "tailscale"])
        #expect(host.lanSubnets == ["192.168.1.0/24"])
        let decoded = try JSONDecoder().decode(RemoteHost.self, from: JSONEncoder().encode(host))
        #expect(decoded.lanSubnets == ["192.168.1.0/24"])
        let older = try JSONDecoder().decode(RemoteHost.self, from: Data(#"{"id":"h-00000001","name":"S","url":"ws://192.168.1.20:7420"}"#.utf8))
        #expect(older.lanSubnets == nil)
        let hostile = #"{"id":"h-00000001","name":"S","url":"ws://192.168.1.20:7420","lanSubnets":[7,"10.0.0.1/8","x"]}"#
        #expect(try JSONDecoder().decode(RemoteHost.self, from: Data(hostile.utf8)).lanSubnets == ["10.0.0.0/8"])
        let wrongType = #"{"id":"h-00000001","name":"S","url":"ws://192.168.1.20:7420","lanSubnets":"10.0.0.0/8"}"#
        #expect(try JSONDecoder().decode(RemoteHost.self, from: Data(wrongType.utf8)).lanSubnets == nil)
    }
}

@MainActor @Suite(.timeLimit(.minutes(1))) struct LANRoutesRegistryTests {
    private static let lan = URL(string: "ws://192.168.1.20:7420")!
    private static let bonjour = URL(string: "ws://studio.local:7420")!

    @MainActor struct Harness {
        let directory = HostFixtures.directory()
        let secrets = InMemorySecretStore()
        let registry: HostRegistry
        let gate = SleepGate()

        init() { registry = HostRegistry(file: directory.appending(path: "hosts.json"), secrets: secrets) }

        func cleanUp() { try? FileManager.default.removeItem(at: directory) }
    }

    @Test func theRegistrySavesTheSubnetsOnlyWhenTheyChange() throws {
        let harness = Harness()
        defer { harness.cleanUp() }
        let id = try harness.registry.add(name: "Studio", urls: [Self.lan]).id
        try harness.registry.setLANSubnets(id, ["192.168.1.0/24"])
        #expect(harness.registry.host(id)?.lanSubnets == ["192.168.1.0/24"])
        let reloaded = HostRegistry(file: harness.directory.appending(path: "hosts.json"), secrets: harness.secrets)
        #expect(reloaded.host(id)?.lanSubnets == ["192.168.1.0/24"])
        try harness.registry.setLANSubnets(id, ["192.168.1.0/24"])
        #expect(throws: HostRegistryError.unknownHost) { try harness.registry.setLANSubnets("h-ffffffff", []) }
    }

    @Test func aLinksSubnetsAreStoredWithTheHost() async throws {
        let harness = Harness()
        defer { harness.cleanUp() }
        let hosts = HostsStore(local: WaitingConnector(), registry: harness.registry, sleep: harness.gate.sleeper, connectorFactory: ConnectorBox().invitingFactory)
        let link = PairingLink(
            scheme: PairingLink.debugScheme, hostKey: Data(repeating: 7, count: 32), token: Data(repeating: 3, count: 16),
            expiresAt: Date(timeIntervalSinceNow: 600), hostName: "Studio", urls: [Self.lan.absoluteString], lanSubnets: ["192.168.1.0/24"]
        )
        let connection = try hosts.addHost(link: link)
        #expect(connection.remote?.lanSubnets == ["192.168.1.0/24"])
        await hosts.stopAll()
    }

    @Test func aWelcomesSubnetsAreStored() async throws {
        let harness = Harness()
        defer { harness.cleanUp() }
        let id = try harness.registry.add(name: "Studio", urls: [Self.lan]).id
        let daemon = FakeRemoteDaemon { _, _, _ in
            [.respond(.welcome(FakeRemoteDaemon.welcome(lanSubnets: ["192.168.1.0/24"])))]
        }
        let connector = RemoteConnector(
            host: id, registry: harness.registry, identity: DeviceIdentity(secrets: harness.secrets), deviceName: "Phone", clientKind: .test,
            dialer: daemon.dialer
        )
        _ = try await connector.connect()
        #expect(harness.registry.host(id)?.lanSubnets == ["192.168.1.0/24"])
    }

    /// No route has worked yet (none is `lastGoodURL`): the LAN address on a network this device isn't on is never dialled.
    @Test func aConnectSkipsTheLANRouteOfAnotherNetwork() async throws {
        let harness = Harness()
        defer { harness.cleanUp() }
        let id = try harness.registry.add(name: "Studio", urls: [Self.lan, Self.bonjour]).id
        try harness.registry.setLANSubnets(id, ["192.168.1.0/24"])
        let daemon = FakeRemoteDaemon.welcoming()
        let connector = RemoteConnector(
            host: id, registry: harness.registry, identity: DeviceIdentity(secrets: harness.secrets), deviceName: "Phone", clientKind: .test,
            dialer: daemon.dialer, deviceAddresses: { ["203.0.113.5"] }
        )
        _ = try await connector.connect()
        #expect(daemon.dials.map(\.url) == [Self.bonjour])
    }
}
