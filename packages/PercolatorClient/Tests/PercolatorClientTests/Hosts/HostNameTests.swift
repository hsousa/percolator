import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorClient

/// A remote host's name follows what the host calls itself unless the person typed one (#974).
@MainActor @Suite(.timeLimit(.minutes(1))) struct HostNameTests {
    private static let url = URL(string: "wss://studio.example.com/percolator")!
    private static let other = URL(string: "wss://mini.example.com/percolator")!
    private static let key = Data(repeating: 0x07, count: 32)

    @MainActor struct Harness {
        let directory = HostFixtures.directory()
        let secrets = InMemorySecretStore()
        let registry: HostRegistry

        init(file: String? = nil) throws {
            if let file {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try Data(file.utf8).write(to: directory.appending(path: "hosts.json"))
            }
            registry = HostRegistry(file: directory.appending(path: "hosts.json"), secrets: secrets)
        }

        func reloaded() -> HostRegistry { HostRegistry(file: directory.appending(path: "hosts.json"), secrets: secrets) }
        func cleanUp() { try? FileManager.default.removeItem(at: directory) }
    }

    private static func link(_ url: URL = url, hostName: String?) -> PairingLink {
        PairingLink(
            scheme: PairingLink.debugScheme, hostKey: key, token: Data(repeating: 0x01, count: InvitationProofs.tokenLength),
            expiresAt: Date().addingTimeInterval(300), hostName: hostName, urls: [url.absoluteString]
        )
    }

    private func hosts(_ harness: Harness) -> HostsStore {
        HostsStore(local: WaitingConnector(), registry: harness.registry, sleep: SleepGate().sleeper,
                   connectorFactory: ConnectorBox().factory)
    }

    // MARK: Registry

    @Test func aTypedNameStaysWhenTheHostReportsAnother() throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let id = try harness.registry.add(name: "Studio", url: Self.url).id
        try harness.registry.reportName(id, "Claudia")
        #expect(harness.registry.host(id)?.name == "Studio")
        #expect(harness.registry.host(id)?.reportedName == "Claudia")
    }

    @Test func aFollowingHostTakesEveryReportedNameAndKeepsItOffline() throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let id = try harness.registry.add(name: "claudia.local", urls: [Self.url], followsHostName: true).id
        try harness.registry.reportName(id, "Claudia")
        #expect(harness.registry.host(id)?.name == "Claudia")
        try harness.registry.reportName(id, "Claudia's Mini")
        #expect(harness.registry.host(id)?.name == "Claudia's Mini")
        let reloaded = harness.reloaded().host(id)
        #expect(reloaded?.name == "Claudia's Mini")
        #expect(reloaded?.followsHostName == true)
        #expect(reloaded?.reportedName == "Claudia's Mini")
    }

    @Test func aHostileReportedNameIsCleanedAndAnEmptyOneIgnored() throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let id = try harness.registry.add(name: "Old", urls: [Self.url], followsHostName: true).id
        try harness.registry.reportName(id, " Cla\u{202E}udia\n")
        #expect(harness.registry.host(id)?.name == "Claudia")
        for empty in ["", "   ", "\u{202E}\n"] {
            try harness.registry.reportName(id, empty)
            #expect(harness.registry.host(id)?.name == "Claudia")
        }
        try harness.registry.reportName(id, String(repeating: "a", count: 5000))
        #expect(harness.registry.host(id)?.name.count == DeviceName.maxLength)
    }

    @Test func anUnchangedReportSavesAndAnnouncesNothing() throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let id = try harness.registry.add(name: "Claudia", urls: [Self.url], followsHostName: true).id
        try harness.registry.reportName(id, "Claudia")
        var changes = 0
        harness.registry.hostChanged = { _ in changes += 1 }
        try harness.registry.reportName(id, "Claudia")
        #expect(changes == 0)
    }

    @Test func twoHostsCallingThemselvesTheSameStayApart() throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        _ = try harness.registry.add(name: "claudia", url: Self.url)
        let id = try harness.registry.add(name: "mini", urls: [Self.other], followsHostName: true).id
        try harness.registry.reportName(id, "Claudia")
        #expect(harness.registry.host(id)?.name == "Claudia 2")
        try harness.registry.reportName(id, "Claudia")
        #expect(harness.registry.host(id)?.name == "Claudia 2")
        try harness.registry.reportName(id, "This Mac")
        #expect(harness.registry.host(id)?.name == "This Mac 2")
    }

    /// The number still fits: a name at the length limit is cut to make room, and taken numbers are skipped.
    @Test func aTakenLongNameIsCutToFitTheNextFreeNumber() throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let long = String(repeating: "a", count: DeviceName.maxLength)
        _ = try harness.registry.add(name: long, url: Self.url)
        _ = try harness.registry.add(name: String(long.dropLast(2)) + " 2", url: URL(string: "wss://two.example.com")!)
        let id = try harness.registry.add(name: "mini", urls: [Self.other], followsHostName: true).id
        try harness.registry.reportName(id, long)
        #expect(harness.registry.host(id)?.name == String(long.dropLast(2)) + " 3")
    }

    @Test func renamingStopsFollowingAndFollowingAgainTakesTheHostsName() throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let id = try harness.registry.add(name: "x", urls: [Self.url], followsHostName: true).id
        try harness.registry.reportName(id, "Claudia")
        try harness.registry.update(id, name: "Claudia")  // unchanged: still following
        #expect(harness.registry.host(id)?.followsHostName == true)
        try harness.registry.update(id, name: "Work")
        #expect(harness.registry.host(id)?.followsHostName == false)
        try harness.registry.reportName(id, "Claudia 14")
        #expect(harness.registry.host(id)?.name == "Work")
        try harness.registry.update(id, followHostName: true)
        #expect(harness.registry.host(id)?.name == "Claudia 14")
        #expect(harness.registry.host(id)?.followsHostName == true)
        try harness.registry.rename(id, name: "Mine")
        #expect(harness.registry.host(id)?.followsHostName == false)
    }

    @Test func followingBeforeAnyReportKeepsTheNameUntilOne() throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let id = try harness.registry.add(name: "Work", url: Self.url).id
        try harness.registry.update(id, followHostName: true)
        #expect(harness.registry.host(id)?.name == "Work")
        try harness.registry.reportName(id, "Claudia")
        #expect(harness.registry.host(id)?.name == "Claudia")
    }

    @Test func reportingForAnUnknownHostThrows() throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        #expect(throws: HostRegistryError.unknownHost) { try harness.registry.reportName("h-00000000", "Claudia") }
    }

    // MARK: Files from before #974

    private static func file(name: String, extra: String = "") -> String {
        #"{"version":1,"hosts":[{"id":"h-0000000a","name":"\#(name)","url":"ws://10.0.0.2:7000","hasHeaderSecrets":false\#(extra)}]}"#
    }

    @Test(arguments: ["claudia.local", "Claudia.Local", "studio.tail1234.ts.net", "10.0.0.2", "claudia.local 2", "10.0.0.2 13"])
    func anOldEntryNamedLikeAHostNameFollows(_ name: String) throws {
        let harness = try Harness(file: Self.file(name: name))
        defer { harness.cleanUp() }
        #expect(harness.registry.host("h-0000000a")?.followsHostName == true)
    }

    @Test(arguments: ["Studio", "Dr. No's Mac", "mac mini", "studio", "Studio 2", "claudia.local two", ".2 2 x"])
    func anOldEntryWithATypedNameStays(_ name: String) throws {
        let harness = try Harness(file: Self.file(name: name))
        defer { harness.cleanUp() }
        #expect(harness.registry.host("h-0000000a")?.followsHostName == false)
        #expect(harness.registry.host("h-0000000a")?.name == name)
    }

    @Test func aStoredChoiceBeatsTheGuessAndOddValuesAreGuessed() throws {
        let stored = try Harness(file: Self.file(name: "claudia.local", extra: #","followsHostName":false"#))
        defer { stored.cleanUp() }
        #expect(stored.registry.host("h-0000000a")?.followsHostName == false)
        let odd = try Harness(file: Self.file(name: "claudia.local", extra: #","followsHostName":"yes","reportedName":7"#))
        defer { odd.cleanUp() }
        #expect(odd.registry.host("h-0000000a")?.followsHostName == true)
        #expect(odd.registry.host("h-0000000a")?.reportedName == nil)
    }

    // MARK: HostsStore

    nonisolated private static func settings(_ name: String) -> HostSettings {
        HostSettings(autoName: .init(enabled: true, model: []), xcslotShims: true, name: name)
    }

    @Test func aHostAddedFromALinkFollowsUnlessTheNameWasChanged() throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let followed = try hosts(harness).addHost(link: Self.link(hostName: "Claudia"))
        #expect(followed.remote?.followsHostName == true)
        #expect(followed.remote?.reportedName == "Claudia")

        let untouched = try Harness()
        defer { untouched.cleanUp() }
        let same = try hosts(untouched).addHost(link: Self.link(hostName: "Claudia"), name: "Claudia")
        #expect(same.remote?.followsHostName == true)

        let typed = try Harness()
        defer { typed.cleanUp() }
        let named = try hosts(typed).addHost(link: Self.link(hostName: "Claudia"), name: "Work")
        #expect(named.remote?.followsHostName == false)
        #expect(named.name == "Work")
    }

    @Test func aLinkWhoseNameIsTakenGetsANumber() throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let hosts = hosts(harness)
        _ = try hosts.addHost(name: "Claudia", url: Self.other)
        let added = try hosts.addHost(link: Self.link(hostName: "Claudia"))
        #expect(added.name == "Claudia 2")
    }

    @Test(arguments: [nil, "", "\u{202E}"] as [String?])
    func aLinkWithoutAUsableNameStartsFromTheAddress(_ hostName: String?) throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let added = try hosts(harness).addHost(link: Self.link(hostName: hostName))
        #expect(added.name == "studio.example.com")
        #expect(added.remote?.followsHostName == true)
        #expect(added.remote?.reportedName == nil)
    }

    @Test func updatingTheHostCanFollowAgain() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let hosts = hosts(harness)
        let connection = try hosts.addHost(name: "Work", url: Self.url)
        let id = try #require(connection.remote?.id)
        try harness.registry.reportName(id, "Claudia")
        try await hosts.updateHost(id, followHostName: true)
        #expect(connection.name == "Claudia")
        await hosts.stopAll()
    }

    /// The name in the welcome, then in a `host.settings` event, reaches the connection and the file.
    @Test func theDaemonsNameAndItsRenamesReachTheHost() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        var welcome = FakeRemoteDaemon.welcome()
        welcome.snapshot.hostSettings = Self.settings("Clau\u{202E}dia")
        let answer = welcome
        let daemon = FakeRemoteDaemon { _, _, _ in
            [.respond(.welcome(answer)), .event(SequencedEvent(seq: 1, event: .hostSettingsUpdated(Self.settings("Renamed"))))]
        }
        let factory: HostsStore.ConnectorFactory = { [registry = harness.registry, secrets = harness.secrets] host, status in
            RemoteConnector(
                host: host.id, registry: registry, identity: DeviceIdentity(secrets: secrets), deviceName: "Laptop", clientKind: .test,
                dialer: daemon.dialer, status: status
            )
        }
        let id = try harness.registry.add(name: "claudia.local", urls: [Self.url], followsHostName: true).id
        let hosts = HostsStore(local: WaitingConnector(), registry: harness.registry, sleep: SleepGate().sleeper, connectorFactory: factory)
        let connection = try #require(hosts.connection(for: .remote(id)))
        connection.start()
        await waitUntil { connection.name == "Renamed" }
        #expect(connection.name == "Renamed")
        #expect(harness.reloaded().host(id)?.name == "Renamed")
        await hosts.stopAll()
    }
}
