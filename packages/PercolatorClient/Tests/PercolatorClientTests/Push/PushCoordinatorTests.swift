import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

@MainActor @Suite(.timeLimit(.minutes(1))) struct PushCoordinatorTests {
    @MainActor struct Rig {
        let harness = HostsStoreTests.Harness()
        let relay = FakeRelay()
        let settings = PushSettingsStore(defaults: nil)
        let hosts: HostsStore
        let registration: PushRelayRegistration
        let coordinator: PushCoordinator
        let keys: PushHostKeys
        let a: RemoteHost
        let b: RemoteHost
        let linkA = ScriptedLink(welcome: HostFixtures.welcome(host: "a", sessions: [], seq: 1))
        let linkB = ScriptedLink(welcome: HostFixtures.welcome(host: "b", sessions: [], seq: 1))

        init() throws {
            a = try harness.registry.add(name: "A", url: HostFixtures.url("a"))
            b = try harness.registry.add(name: "B", url: HostFixtures.url("b"))
            harness.box.connector(a.id).enqueue(linkA)
            harness.box.connector(b.id).enqueue(linkB)
            hosts = HostsStore(local: nil, registry: harness.registry, sleep: harness.gate.sleeper, connectorFactory: harness.box.factory)
            registration = PushRelayRegistration(
                target: .init(relay: "https://push.butitworks.com", topic: "com.butitworks.percolator.ios.debug", sandbox: true),
                secrets: harness.secrets, client: relay.client)
            keys = PushHostKeys(secrets: harness.secrets)
            coordinator = PushCoordinator(hosts: hosts, settings: settings, registration: registration, keys: keys)
        }

        func connectAll() async {
            hosts.startAll()
            for host in hosts.hosts {
                await waitUntil { if case .connected = host.store.connection { true } else { false } }
            }
        }

        func settled() async {
            for host in hosts.hosts { await host.store.pushSettled() }
        }

        func registers(_ link: ScriptedLink) -> [PushRegisterParams] {
            DaemonStorePushTests.pushRequests(link).compactMap { if case .pushRegister(let params) = $0 { params } else { nil } }
        }
    }

    @Test func nothingIsSentBeforeTheRelayGaveAnId() async throws {
        let rig = try Rig()
        defer { rig.harness.cleanUp() }
        rig.coordinator.start()
        await rig.connectAll()
        await rig.settled()
        #expect(DaemonStorePushTests.pushRequests(rig.linkA).isEmpty)
        #expect(try rig.harness.secrets.get(PushHostKeys.account(rig.a.id)) == nil)
        rig.coordinator.stop()
    }

    @Test func registersEveryHostWithItsOwnKeyOnceTheRelayAnswers() async throws {
        let rig = try Rig()
        defer { rig.harness.cleanUp() }
        rig.relay.answer(.ok(id: "dev-1", secret: "s"))
        rig.coordinator.start()
        await rig.connectAll()
        await rig.registration.tokenReceived(Data([1, 2]))
        await waitUntil { rig.hosts.hosts.allSatisfy { $0.store.pushState == .registered } }
        let sentA = try #require(rig.registers(rig.linkA).last)
        let sentB = try #require(rig.registers(rig.linkB).last)
        #expect(sentA.relay == "https://push.butitworks.com" && sentA.id == "dev-1")
        #expect(sentA.kinds == PushSettings().kinds)
        #expect(!sentA.muted)
        #expect(sentA.keyBytes == (try rig.keys.existing(for: rig.a.id)))
        #expect(sentB.keyBytes == (try rig.keys.existing(for: rig.b.id)))
        #expect(sentA.key != sentB.key)
        rig.coordinator.stop()
    }

    @Test func settingsChangesReachTheHosts() async throws {
        let rig = try Rig()
        defer { rig.harness.cleanUp() }
        rig.relay.answer(.ok(id: "dev-1", secret: "s"))
        await rig.registration.tokenReceived(Data([1]))
        rig.coordinator.start()
        await rig.connectAll()
        _ = await waitFor { rig.registers(rig.linkA).count == 1 }
        let key = try #require(rig.registers(rig.linkA).first?.key)
        // Mute A: only A hears it, with the same key.
        rig.settings.setMuted(true, host: rig.a.id)
        _ = await waitFor { rig.registers(rig.linkA).count == 2 }
        #expect(rig.registers(rig.linkA).last?.muted == true)
        #expect(rig.registers(rig.linkA).last?.key == key)
        await rig.settled()
        #expect(rig.registers(rig.linkB).count == 1)
        // A kind group: both.
        rig.settings.set(.terminal, on: true)
        _ = await waitFor { rig.registers(rig.linkB).count == 2 }
        #expect(rig.registers(rig.linkB).last?.kinds.contains(.terminal) == true)
        // Master off: unregister.
        rig.settings.value.enabled = false
        _ = await waitFor { DaemonStorePushTests.pushRequests(rig.linkB).last == .pushUnregister }
        _ = await waitFor { DaemonStorePushTests.pushRequests(rig.linkA).last == .pushUnregister }
        rig.coordinator.stop()
    }

    @Test func aRemovedHostLosesItsKeyAndMute() async throws {
        let rig = try Rig()
        defer { rig.harness.cleanUp() }
        rig.relay.answer(.ok(id: "dev-1", secret: "s"))
        await rig.registration.tokenReceived(Data([1]))
        rig.settings.setMuted(true, host: rig.a.id)
        rig.coordinator.start()
        await rig.connectAll()
        _ = await waitFor { rig.registers(rig.linkA).count == 1 }
        #expect(try rig.keys.existing(for: rig.a.id) != nil)
        try await rig.hosts.removeHost(rig.a.id)
        await waitUntil { rig.settings.value.mutedHosts.isEmpty }
        #expect(try rig.keys.existing(for: rig.a.id) == nil)
        #expect(try rig.keys.existing(for: rig.b.id) != nil)
        rig.coordinator.stop()
    }

    @Test func aHostAddedLaterIsRegistered() async throws {
        let rig = try Rig()
        defer { rig.harness.cleanUp() }
        rig.relay.answer(.ok(id: "dev-1", secret: "s"))
        await rig.registration.tokenReceived(Data([1]))
        rig.coordinator.start()
        await rig.connectAll()
        let linkC = ScriptedLink(welcome: HostFixtures.welcome(host: "c", sessions: [], seq: 1))
        let added = try rig.hosts.addHost(name: "C", url: HostFixtures.url("c"))
        rig.harness.box.connector(try #require(added.remote?.id)).enqueue(linkC)
        await waitUntil { added.store.pushState == .registered }
        #expect(rig.registers(linkC).count == 1)
        rig.coordinator.stop()
    }

    /// A keychain that refuses the host's key: nothing is sent to that host (it keeps what it had).
    @Test func aHostWhoseKeyCantBeStoredGetsNothing() async throws {
        let rig = try Rig()
        defer { rig.harness.cleanUp() }
        rig.relay.answer(.ok(id: "dev-1", secret: "s"))
        await rig.registration.tokenReceived(Data([1]))
        let refusing = PushCoordinator(
            hosts: rig.hosts, settings: rig.settings, registration: rig.registration,
            keys: PushHostKeys(secrets: RefusingStore()))
        refusing.apply()
        await rig.connectAll()
        await rig.settled()
        #expect(rig.hosts.hosts.allSatisfy { $0.store.pushState == .off })
        #expect(DaemonStorePushTests.pushRequests(rig.linkA).isEmpty)
    }

    @Test func registrationsInFlightAreShared() async throws {
        let rig = try Rig()
        defer { rig.harness.cleanUp() }
        rig.relay.answer(.ok(id: "dev-1", secret: "s"))
        async let first: Void = rig.registration.tokenReceived(Data([1]))
        async let second: Void = rig.registration.registerIfNeeded()
        _ = await (first, second)
        #expect(rig.relay.requests.count == 1)
        #expect(rig.registration.deviceID == "dev-1")
    }

    /// #1127: a link exists only while the app is in the foreground, so every connect tells the host the phone is in use.
    @Test func everyHostHearsThePhoneIsActiveOnConnect() async throws {
        let rig = try Rig()
        defer { rig.harness.cleanUp() }
        rig.coordinator.start()
        await rig.connectAll()
        for host in rig.hosts.hosts { await host.store.activitySettled() }
        #expect(DaemonStoreActivityTests.sent(rig.linkA) == [ClientActivityParams(state: .active)])
        #expect(DaemonStoreActivityTests.sent(rig.linkB) == [ClientActivityParams(state: .active)])
        rig.coordinator.stop()
    }
}
