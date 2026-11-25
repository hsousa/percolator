import Foundation
import Synchronization
import Testing
@testable import PercolatorProtocol
@testable import PercolatorCore

/// #967: remote access listens on this Mac's addresses inside the allowed networks, re-resolved when the network changes.
@Suite(.timeLimit(.minutes(1))) struct RemoteNetworksTests {
    /// What the listener sees as this Mac's interfaces; a test changes it like a network change would.
    final class Interfaces: Sendable {
        private let list: Mutex<[RemoteInterface]>
        init(_ list: [RemoteInterface]) { self.list = Mutex(list) }
        func set(_ new: [RemoteInterface]) { list.withLock { $0 = new } }
        var current: [RemoteInterface] { list.withLock { $0 } }
    }

    static func interface(_ name: String, _ address: String, _ kind: RemoteInterfaceKind, _ subnet: String?) -> RemoteInterface {
        RemoteInterface(name: name, address: address, label: name, kind: kind, subnet: subnet)
    }

    static let home = [
        interface("lo0", "127.0.0.1", .loopback, "127.0.0.0/8"),
        interface("en0", "10.6.10.5", .wifi, "10.6.10.0/24"),
        interface("en0", "2001:db8::5", .wifi, "2001:db8::/64"),
        interface("en7", "192.168.5.5", .ethernet, "192.168.5.0/24"),
        interface("utun3", "100.101.1.2", .tailscale, "100.101.1.2/32"),
        interface("utun3", "fd7a:115c:a1e0::2", .tailscale, "fd7a:115c:a1e0::2/128"),
    ]

    private func listener(
        _ f: RemoteFixture, networks: [String], bind: [String] = [], made: MadeListeners, interfaces: Interfaces
    ) -> RemoteListener {
        RemoteListener(
            config: ResolvedRemote(enabled: true, bind: bind, port: 7777, networks: networks), server: f.server, service: f.remote,
            makeListener: { made.make($0, $1) }, retryBackoff: [.seconds(30)], listInterfaces: { interfaces.current }
        )
    }

    @Test func bindsTheAddressesInsideTheAllowedNetworksPlusBind() async throws {
        let f = try await RemoteFixture(listening: nil)
        let made = MadeListeners.onLoopback()
        let listener = listener(
            f, networks: ["tailscale", "10.6.10.0/24"], bind: ["10.6.10.5", "192.0.2.1"], made: made, interfaces: Interfaces(Self.home)
        )
        await listener.start()
        // Bind plus each network's addresses (bound concurrently: any order); never twice, never the other LAN,
        // never loopback.
        #expect(made.addresses.sorted() == ["10.6.10.5", "192.0.2.1", "100.101.1.2", "fd7a:115c:a1e0::2"].sorted())
        await listener.stop()
        await f.finish()
    }

    @Test func aSubnetMatchesOnlyItsFamilyAndTailscaleOnlyItsInterface() async throws {
        let f = try await RemoteFixture(listening: nil)
        let made = MadeListeners.onLoopback()
        // 100.64.0.0/10 names Tailscale's range, so its address matches as a subnet too; `2001:db8::/64` takes only v6.
        let listener = listener(f, networks: ["2001:db8::/64", "100.64.0.0/10"], made: made, interfaces: Interfaces(Self.home))
        await listener.start()
        #expect(made.addresses.sorted() == ["2001:db8::5", "100.101.1.2"].sorted())
        await listener.stop()
        await f.finish()
    }

    /// The Mac joins another Wi-Fi: the old address is unbound, the new one bound, Tailscale's listener is left alone.
    @Test func aNetworkChangeRebindsOnlyTheDifference() async throws {
        let f = try await RemoteFixture(listening: nil)
        let made = MadeListeners.onLoopback()
        let interfaces = Interfaces(Self.home)
        let listener = listener(f, networks: ["tailscale", "10.6.10.0/24", "10.7.0.0/16"], made: made, interfaces: interfaces)
        await listener.start()
        #expect(made.addresses.sorted() == ["10.6.10.5", "100.101.1.2", "fd7a:115c:a1e0::2"].sorted())
        let tailscale = try #require(made.all(for: "100.101.1.2").first)

        interfaces.set(Self.home.map { $0.address == "10.6.10.5" ? Self.interface("en0", "10.7.3.4", .wifi, "10.7.0.0/16") : $0 })
        await listener.networksChanged()
        #expect(made.addresses.count == 4)
        #expect(made.addresses.last == "10.7.3.4")
        #expect(try #require(made.all(for: "10.6.10.5").first).isReleased)
        #expect(!tailscale.isReleased && made.count(for: "100.101.1.2") == 1)
        let listening = await listener.status.listening
        #expect(listening.count == 3 && !listening.contains { $0.hasPrefix("10.6.10.5:") } && listening.contains { $0.hasPrefix("10.7.3.4:") })

        // Nothing changed: nothing rebinds.
        await listener.networksChanged()
        #expect(made.count == 4)
        // Off the network entirely: nothing listens until it is back.
        interfaces.set([Self.home[0]])
        await listener.networksChanged()
        #expect(await listener.status.listening.isEmpty)
        interfaces.set(Self.home)
        await listener.networksChanged()
        #expect(made.count(for: "10.6.10.5") == 2)
        await listener.stop()
        await f.finish()
    }

    @Test func aNetworkChangeWhileOffBindsNothing() async throws {
        let f = try await RemoteFixture(listening: nil)
        let made = MadeListeners.onLoopback()
        let listener = RemoteListener(
            config: ResolvedRemote(enabled: false, bind: [], port: 7777, networks: ["tailscale"]), server: f.server, service: f.remote,
            makeListener: { made.make($0, $1) }, listInterfaces: { Self.home }
        )
        await listener.start()
        await listener.networksChanged()
        #expect(made.count == 0)
        await listener.stop()
        await f.finish()
    }

    // MARK: Service

    /// First enable with nothing configured: Tailscale plus every real LAN (IPv4 subnets of Wi-Fi/Ethernet) now; never
    /// loopback, IPv6 prefixes (they rotate) or anything else. Written, published, and what the listener binds.
    @Test func firstEnableTakesTailscaleAndTheCurrentLANs() async throws {
        let f = try await RemoteFixture(
            enabled: false, listening: nil, bind: [],
            listInterfaces: { Self.home + [Self.interface("en0", "10.6.10.6", .wifi, "10.6.10.0/24"), Self.interface("ppp0", "10.8.0.2", .other, "10.8.0.0/24")] }
        )
        let made = MadeListeners.onLoopback()
        let listener = f.attachListener(made: made)
        await listener.start()
        guard case .remoteStatus(let status) = await f.configure(RemoteConfigureParams(enabled: true)) else {
            Issue.record("expected a status")
            return
        }
        #expect(status.enabled && status.bind == [] && status.networks == ["tailscale", "10.6.10.0/24", "192.168.5.0/24"])
        let bytes = try #require(f.configBytes())
        let written = try #require(try JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        #expect((written["remote"] as? [String: Any])?["networks"] as? [String] == ["tailscale", "10.6.10.0/24", "192.168.5.0/24"])
        #expect(Set(made.addresses) == ["10.6.10.5", "10.6.10.6", "192.168.5.5", "100.101.1.2", "fd7a:115c:a1e0::2"])
        await listener.stop()
        await f.finish()
    }

    @Test func firstEnableWithNoNetworkIsRefused() async throws {
        let f = try await RemoteFixture(enabled: false, listening: nil, bind: [], listInterfaces: { [Self.home[0]] })
        guard case .failure(let error) = await f.configure(RemoteConfigureParams(enabled: true)) else {
            Issue.record("expected a refusal")
            return
        }
        #expect(error.code == .invalidRequest)
        #expect(f.configBytes() == nil)
        await f.finish()
    }

    /// Changing only the networks moves remote access: the open invitation (it names addresses) is cancelled.
    @Test func changingTheNetworksIsPublishedAndRebinds() async throws {
        let f = try await RemoteFixture(listening: nil, bind: [], listInterfaces: { Self.home })
        let made = MadeListeners.onLoopback()
        let listener = f.attachListener(made: made)
        await listener.start()
        guard case .remoteStatus(let status) = await f.configure(RemoteConfigureParams(networks: ["192.168.5.0/24"])) else {
            Issue.record("expected a status")
            return
        }
        #expect(status.networks == ["192.168.5.0/24"])
        #expect(made.addresses == ["192.168.5.5"])
        #expect(await f.remote.status().networks == ["192.168.5.0/24"])
        await listener.stop()
        await f.finish()
    }

    // MARK: Watcher

    final class Fired: Sendable {
        private let count = Mutex(0)
        func fire() { count.withLock { $0 += 1 } }
        var value: Int { count.withLock { $0 } }
    }

    /// Changes in a burst re-resolve once, after `quiet` with no change.
    @Test func theWatcherWaitsForTheNetworkToSettle() async throws {
        let clock = ManualClock()
        let (changes, continuation) = AsyncStream.makeStream(of: Void.self)
        let fired = Fired()
        let watcher = RemoteNetworkWatcher(changes: changes, clock: clock, quiet: .seconds(2)) { fired.fire() }
        await watcher.start()
        continuation.yield()
        #expect(await pollUntil { await watcher.changesSeen == 1 })
        await clock.waitForSleepers(1)
        clock.advance(by: .seconds(1))
        continuation.yield()
        #expect(await pollUntil { await watcher.changesSeen == 2 })
        clock.advance(by: .seconds(1))
        // The first quiet period ended with a change in it: another one.
        await clock.waitForSleepers(1)
        #expect(fired.value == 0)
        clock.advance(by: .seconds(2))
        #expect(await pollUntil { fired.value == 1 })
        // A later change fires again.
        continuation.yield()
        await clock.waitForSleepers(1)
        clock.advance(by: .seconds(2))
        #expect(await pollUntil { fired.value == 2 })
        await watcher.stop()
        continuation.finish()
    }

    @Test func aStoppedWatcherNeverFires() async throws {
        let clock = ManualClock()
        let (changes, continuation) = AsyncStream.makeStream(of: Void.self)
        let fired = Fired()
        let watcher = RemoteNetworkWatcher(changes: changes, clock: clock, quiet: .seconds(2)) { fired.fire() }
        await watcher.start()
        continuation.yield()
        await clock.waitForSleepers(1)
        await watcher.stop()
        clock.advance(by: .seconds(5))
        continuation.yield()
        #expect(await watcher.changesSeen <= 1)
        #expect(fired.value == 0)
        continuation.finish()
    }
}
