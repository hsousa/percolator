import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// A mobile client's connections (#428): closed in the background, back with a fresh hello snapshot in the foreground,
/// reconnected at once when the network path changes.
@MainActor @Suite(.timeLimit(.minutes(1))) struct HostsLifecycleTests {
    @MainActor private final class Fixture {
        let harness = HostsStoreTests.Harness()
        let paths = AsyncStream.makeStream(of: NetworkPath.self)
        let wakes = AsyncStream.makeStream(of: Void.self)
        let host: RemoteHost
        let hosts: HostsStore
        let lifecycle: HostsLifecycle

        init() throws {
            host = try harness.registry.add(name: "A", url: HostFixtures.url("a"))
            hosts = HostsStore(local: nil, registry: harness.registry, sleep: harness.gate.sleeper, connectorFactory: harness.box.factory)
            lifecycle = HostsLifecycle(hosts: hosts, paths: paths.stream, wakes: wakes.stream)
        }

        var connector: WaitingConnector { harness.box.connector(host.id) }
        var store: DaemonStore { hosts.store(for: host.ref)! }

        func cleanUp() async {
            lifecycle.close()
            await hosts.stopAll()
            harness.cleanUp()
        }
    }

    private static let wifi = NetworkPath.satisfied(interfaces: ["en0"])
    private static let cellular = NetworkPath.satisfied(interfaces: ["pdp_ip0"])

    private func isConnected(_ store: DaemonStore) -> Bool {
        if case .connected = store.connection { true } else { false }
    }

    private func isBlocked(_ store: DaemonStore) -> Bool {
        if case .blocked = store.connection { true } else { false }
    }

    @Test(.timeLimit(.minutes(1)))
    func backgroundClosesAndForegroundResyncsFromANewHello() async throws {
        let fixture = try Fixture()
        let first = ScriptedLink(welcome: HostFixtures.welcome(host: "a", sessions: [HostFixtures.session("old", host: "a")], seq: 3))
        fixture.connector.enqueue(first)
        fixture.lifecycle.start()
        await waitUntil { isConnected(fixture.store) }

        await fixture.lifecycle.enterBackground()
        #expect(fixture.lifecycle.inBackground)
        #expect(fixture.store.link == nil)
        #expect(first.closed)

        let second = ScriptedLink(welcome: HostFixtures.welcome(host: "a", sessions: [HostFixtures.session("new", host: "a")], seq: 9))
        fixture.connector.enqueue(second)
        fixture.lifecycle.enterForeground()
        #expect(!fixture.lifecycle.inBackground)
        await waitUntil { isConnected(fixture.store) && fixture.store.lastSeq == 9 }
        #expect(fixture.store.sessions.map(\.name) == ["new"])
        await fixture.cleanUp()
    }

    /// A scene phase handler can't await: `sceneEnteredBackground` marks the background before it returns, so a
    /// foreground right after (before the links finish closing) still starts them again, never leaving every host
    /// stopped in the foreground.
    @Test(.timeLimit(.minutes(1)))
    func aForegroundRightAfterABackgroundStartsTheHostsAgain() async throws {
        let fixture = try Fixture()
        let first = ScriptedLink(welcome: HostFixtures.welcome(host: "a", seq: 3))
        fixture.connector.enqueue(first)
        fixture.lifecycle.start()
        await waitUntil { isConnected(fixture.store) }

        let closing = fixture.lifecycle.sceneEnteredBackground()
        #expect(fixture.lifecycle.inBackground)
        let second = ScriptedLink(welcome: HostFixtures.welcome(host: "a", seq: 9))
        fixture.connector.enqueue(second)
        fixture.lifecycle.enterForeground()
        await closing.value
        #expect(!fixture.lifecycle.inBackground)
        #expect(first.closed)
        await waitUntil { isConnected(fixture.store) && fixture.store.lastSeq == 9 }
        await fixture.cleanUp()
    }

    @Test(.timeLimit(.minutes(1)))
    func foregroundWithoutABackgroundChangesNothing() async throws {
        let fixture = try Fixture()
        fixture.connector.enqueue(ScriptedLink(welcome: HostFixtures.welcome(host: "a", seq: 1)))
        fixture.lifecycle.start()
        await waitUntil { isConnected(fixture.store) }
        let attempts = fixture.connector.attempts
        fixture.lifecycle.enterForeground()
        await fixture.hosts.connection(for: fixture.host.ref)?.idle()
        #expect(fixture.connector.attempts == attempts)
        #expect(isConnected(fixture.store))
        await fixture.cleanUp()
    }

    /// An interface going away reconnects at once (the old link may be bound to it), without waiting out any backoff;
    /// the first path seen is only the baseline.
    @Test(.timeLimit(.minutes(1)))
    func aChangedPathReconnectsAtOnce() async throws {
        let fixture = try Fixture()
        let first = ScriptedLink(welcome: HostFixtures.welcome(host: "a", seq: 1))
        fixture.connector.enqueue(first)
        fixture.lifecycle.start()
        await waitUntil { isConnected(fixture.store) }
        fixture.paths.continuation.yield(Self.wifi)
        await waitUntil { fixture.lifecycle.handledPaths == 1 }
        #expect(!first.closed, "the first path is the baseline")
        fixture.paths.continuation.yield(Self.wifi)
        await waitUntil { fixture.lifecycle.handledPaths == 2 }
        #expect(!first.closed, "the same interfaces again change nothing")

        let second = ScriptedLink(welcome: HostFixtures.welcome(host: "a", seq: 4))
        fixture.connector.enqueue(second)
        fixture.paths.continuation.yield(Self.cellular)
        await waitUntil { fixture.store.lastSeq == 4 && isConnected(fixture.store) }
        #expect(first.closed)
        #expect(fixture.harness.gate.durations.isEmpty, "no backoff was waited out")
        await fixture.cleanUp()
    }

    /// An interface appearing (cellular while on Wi-Fi, a VPN) strands no link: nothing reconnects.
    @Test(.timeLimit(.minutes(1)))
    func anAddedInterfaceReconnectsNothing() async throws {
        let fixture = try Fixture()
        let first = ScriptedLink(welcome: HostFixtures.welcome(host: "a", seq: 1))
        fixture.connector.enqueue(first)
        fixture.lifecycle.start()
        await waitUntil { isConnected(fixture.store) }
        let attempts = fixture.connector.attempts
        fixture.paths.continuation.yield(Self.wifi)
        fixture.paths.continuation.yield(.satisfied(interfaces: ["en0", "pdp_ip0", "utun3"]))
        await waitUntil { fixture.lifecycle.handledPaths == 2 }
        await fixture.hosts.connection(for: fixture.host.ref)?.idle()
        #expect(!first.closed)
        #expect(fixture.connector.attempts == attempts)
        await fixture.cleanUp()
    }

    /// An interface appearing strands nothing by itself, but the link may still be dead (a Wi-Fi switch that kept the
    /// interface name): every connected link is checked, and a dead one is redialled at once (#842).
    @Test(.timeLimit(.minutes(1)))
    func aPathChangeChecksTheLinkAndRedialsADeadOneAtOnce() async throws {
        let fixture = try Fixture()
        let first = ScriptedLink(welcome: HostFixtures.welcome(host: "a", seq: 1))
        first.answersChecks = false
        fixture.connector.enqueue(first)
        fixture.lifecycle.start()
        await waitUntil { isConnected(fixture.store) }
        fixture.paths.continuation.yield(Self.wifi)
        await waitUntil { fixture.lifecycle.handledPaths == 1 }
        #expect(first.checkCount == 0, "the baseline checks nothing")

        fixture.connector.enqueue(ScriptedLink(welcome: HostFixtures.welcome(host: "a", seq: 5)))
        fixture.paths.continuation.yield(.satisfied(interfaces: ["en0", "utun3"]))
        await waitUntil { fixture.store.lastSeq == 5 && isConnected(fixture.store) }
        #expect(first.checkCount == 1)
        #expect(first.closed) // the gate is never released: no backoff was waited out
        await fixture.cleanUp()
    }

    @Test(.timeLimit(.minutes(1)))
    func aLiveLinkSurvivesAPathChangeCheck() async throws {
        let fixture = try Fixture()
        let first = ScriptedLink(welcome: HostFixtures.welcome(host: "a", seq: 1))
        fixture.connector.enqueue(first)
        fixture.lifecycle.start()
        await waitUntil { isConnected(fixture.store) }
        fixture.paths.continuation.yield(Self.wifi)
        fixture.paths.continuation.yield(.satisfied(interfaces: ["en0", "utun3"]))
        #expect(await waitFor { first.checkCount == 1 })
        await fixture.hosts.connection(for: fixture.host.ref)?.idle()
        #expect(!first.closed)
        #expect(isConnected(fixture.store))
        await fixture.cleanUp()
    }

    /// Waking from sleep: a dead link is redialled at once, and a host waiting out its backoff skips it. The check may
    /// find the store's loop before its backoff (which it then skips) or already sleeping it (which it cuts short):
    /// each order is forced here (#1015).
    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func aWakeChecksLinksAndCutsTheBackoff(alreadyBackingOff: Bool) async throws {
        let fixture = try Fixture()
        // Held in `close()`, the loop can't reach its backoff before the check is over.
        let closing = alreadyBackingOff ? nil : Hold()
        let checking = Hold()
        let first = ScriptedLink(welcome: HostFixtures.welcome(host: "a", seq: 1), closeHold: closing)
        first.answersChecks = false
        first.checkHold = checking
        fixture.connector.enqueue(first)
        fixture.lifecycle.start()
        await waitUntil { isConnected(fixture.store) }
        fixture.connector.enqueue(ScriptedLink(welcome: HostFixtures.welcome(host: "a", seq: 2)))
        fixture.wakes.continuation.yield()
        #expect(await waitFor { first.checkCount == 1 })
        if alreadyBackingOff {
            first.drop()
            #expect(await waitFor { fixture.harness.gate.durations.count == 1 })
        }
        checking.release()
        if let closing {
            // Both the loop and the check are closing the link.
            #expect(await waitFor { first.closeCount == 2 })
            closing.release()
        }
        await waitUntil { fixture.store.lastSeq == 2 && isConnected(fixture.store) }
        #expect(first.closed)
        #expect(fixture.harness.gate.durations.count == (alreadyBackingOff ? 1 : 0))

        // A link lost on its own: the gate is never released, so only the wake gets the host back.
        let second = try #require(fixture.store.link as? ScriptedLink)
        // The first redial may have recorded a backoff of its own: wait for this one.
        let naps = fixture.harness.gate.durations.count
        second.drop()
        #expect(await waitFor { fixture.harness.gate.durations.count > naps })
        #expect(!isConnected(fixture.store), "the wake must find the store backing off")
        fixture.connector.enqueue(ScriptedLink(welcome: HostFixtures.welcome(host: "a", seq: 3)))
        fixture.wakes.continuation.yield()
        await waitUntil { fixture.store.lastSeq == 3 && isConnected(fixture.store) }
        await fixture.cleanUp()
    }

    @Test(.timeLimit(.minutes(1)))
    func aWakeLeavesABlockedHostAlone() async throws {
        let fixture = try Fixture()
        fixture.connector.enqueue(failure: RemoteTrustError.pairingDenied)
        fixture.lifecycle.start()
        await waitUntil { isBlocked(fixture.store) }
        let attempts = fixture.connector.attempts
        fixture.wakes.continuation.yield()
        await fixture.hosts.connection(for: fixture.host.ref)?.idle()
        #expect(isBlocked(fixture.store))
        #expect(fixture.connector.attempts == attempts)
        await fixture.cleanUp()
    }

    /// The network back on the same interfaces after an outage: a host that lost its link skips its backoff; one
    /// whose link survived the blip is left alone.
    @Test(.timeLimit(.minutes(1)))
    func theNetworkBackAfterAnOutageSkipsTheBackoff() async throws {
        let fixture = try Fixture()
        let first = ScriptedLink(welcome: HostFixtures.welcome(host: "a", seq: 1))
        fixture.connector.enqueue(first)
        fixture.lifecycle.start()
        await waitUntil { isConnected(fixture.store) }
        fixture.paths.continuation.yield(Self.wifi)
        fixture.paths.continuation.yield(.unsatisfied)
        fixture.paths.continuation.yield(Self.wifi)
        await waitUntil { fixture.lifecycle.handledPaths == 3 }
        await fixture.hosts.connection(for: fixture.host.ref)?.idle()
        #expect(!first.closed, "a link that survived the outage stays")

        // The link is lost: the store backs off (the gate is never released, so only a reconnect gets it back).
        first.drop()
        await waitUntil { fixture.store.connection == .reconnecting(attempt: 1) }
        fixture.paths.continuation.yield(.unsatisfied)
        fixture.connector.enqueue(ScriptedLink(welcome: HostFixtures.welcome(host: "a", seq: 2)))
        fixture.paths.continuation.yield(Self.wifi)
        await waitUntil { fixture.store.lastSeq == 2 && isConnected(fixture.store) }
        await fixture.cleanUp()
    }

    /// A pairing in progress (its code on screen) is never torn down by a path change.
    @Test(.timeLimit(.minutes(1)))
    func aPairingInProgressIsLeftAlone() async throws {
        let fixture = try Fixture()
        fixture.lifecycle.start()
        let connection = try #require(fixture.hosts.connection(for: fixture.host.ref))
        let info = PairingInfo(id: "pair-1", code: "123456", deviceName: "Phone", expiresAt: Date().addingTimeInterval(60))
        fixture.harness.box.report(.awaitingPairing(info), for: fixture.host.id)
        await waitUntil { connection.status == .awaitingPairing(info) }
        fixture.paths.continuation.yield(Self.wifi)
        fixture.paths.continuation.yield(Self.cellular)
        await waitUntil { fixture.lifecycle.handledPaths == 2 }
        await connection.idle()
        #expect(fixture.store.loopsStarted == 1, "never restarted")
        #expect(connection.status == .awaitingPairing(info))
        await fixture.cleanUp()
    }

    /// A blocked host stays blocked through background and foreground: never asked again.
    @Test(.timeLimit(.minutes(1)))
    func aBlockedHostSurvivesBackgroundAndForeground() async throws {
        let fixture = try Fixture()
        fixture.connector.enqueue(failure: RemoteTrustError.pairingDenied)
        fixture.lifecycle.start()
        await waitUntil { isBlocked(fixture.store) }
        await fixture.lifecycle.enterBackground()
        fixture.lifecycle.enterForeground()
        await fixture.hosts.connection(for: fixture.host.ref)?.idle()
        #expect(fixture.connector.attempts == 1)
        #expect(isBlocked(fixture.store))
        #expect(fixture.hosts.connection(for: fixture.host.ref)?.status == .pairingDenied)
        await fixture.cleanUp()
    }

    /// A host refused for good (changed key, denied pairing) waits for the person, whatever the network does.
    @Test(.timeLimit(.minutes(1)))
    func aBlockedHostIsNotRetriedOnAPathChange() async throws {
        let fixture = try Fixture()
        fixture.connector.enqueue(failure: RemoteTrustError.pairingDenied)
        fixture.lifecycle.start()
        await waitUntil { isBlocked(fixture.store) }
        let attempts = fixture.connector.attempts
        fixture.paths.continuation.yield(Self.wifi)
        fixture.paths.continuation.yield(Self.cellular)
        await waitUntil { fixture.lifecycle.handledPaths == 2 }
        await fixture.hosts.connection(for: fixture.host.ref)?.idle()
        #expect(fixture.connector.attempts == attempts)
        #expect(isBlocked(fixture.store))
        await fixture.cleanUp()
    }

    /// In the background nothing reconnects; the foreground starts every host anyway.
    @Test(.timeLimit(.minutes(1)))
    func pathChangesInTheBackgroundAreIgnored() async throws {
        let fixture = try Fixture()
        fixture.connector.enqueue(ScriptedLink(welcome: HostFixtures.welcome(host: "a", seq: 1)))
        fixture.lifecycle.start()
        await waitUntil { isConnected(fixture.store) }
        fixture.paths.continuation.yield(Self.wifi)
        await fixture.lifecycle.enterBackground()
        let attempts = fixture.connector.attempts
        fixture.paths.continuation.yield(Self.cellular)
        await waitUntil { fixture.lifecycle.handledPaths == 2 }
        await fixture.hosts.connection(for: fixture.host.ref)?.idle()
        #expect(fixture.connector.attempts == attempts)
        #expect(fixture.store.link == nil)
        await fixture.cleanUp()
    }

    /// The system monitor reports the current path first, and stops when the stream is dropped.
    @Test(.timeLimit(.minutes(1)))
    func theSystemMonitorReportsTheCurrentPath() async {
        var iterator = NetworkPathMonitor.paths().makeAsyncIterator()
        let first = await iterator.next()
        #expect(first != nil)
    }

    /// Closing the lifecycle ends its path listening.
    @Test(.timeLimit(.minutes(1)))
    func closeStopsListeningToPaths() async throws {
        let fixture = try Fixture()
        fixture.connector.enqueue(ScriptedLink(welcome: HostFixtures.welcome(host: "a", seq: 1)))
        fixture.lifecycle.start()
        await waitUntil { isConnected(fixture.store) }
        fixture.lifecycle.close()
        fixture.paths.continuation.yield(Self.wifi)
        fixture.paths.continuation.yield(Self.cellular)
        await fixture.hosts.connection(for: fixture.host.ref)?.idle()
        #expect(fixture.lifecycle.handledPaths == 0)
        #expect(isConnected(fixture.store))
        await fixture.cleanUp()
    }

    // MARK: Background answers (#1130)

    /// iOS launched the app in the background (a notification action, a silent push): no host connects until the app
    /// comes to the foreground, which starts them all.
    @Test(.timeLimit(.minutes(1)))
    func aBackgroundLaunchStartsNothingUntilTheForeground() async throws {
        let fixture = try Fixture()
        fixture.connector.enqueue(ScriptedLink(welcome: HostFixtures.welcome(host: "a", seq: 1)))
        fixture.lifecycle.start(inBackground: true)
        #expect(fixture.lifecycle.inBackground)
        await fixture.hosts.connection(for: fixture.host.ref)?.idle()
        #expect(fixture.connector.attempts == 0)
        fixture.lifecycle.enterForeground()
        await waitUntil { isConnected(fixture.store) }
        await fixture.cleanUp()
    }

    /// A notification answer in the background connects only its host, and its release closes that link again (the
    /// daemon never sees a half-open phone link, which would hold back its pushes); the foreground still restarts it.
    @Test(.timeLimit(.minutes(1)))
    func aHeldLinkConnectsInTheBackgroundAndItsReleaseClosesIt() async throws {
        let fixture = try Fixture()
        fixture.lifecycle.start(inBackground: true)
        let link = ScriptedLink(welcome: HostFixtures.welcome(host: "a", seq: 1))
        fixture.connector.enqueue(link)
        let hold = try #require(fixture.lifecycle.holdLink(fixture.host.ref))
        await waitUntil { isConnected(fixture.store) }
        await hold.release()
        #expect(link.closed)
        #expect(fixture.store.link == nil)
        #expect(fixture.lifecycle.inBackground)

        fixture.connector.enqueue(ScriptedLink(welcome: HostFixtures.welcome(host: "a", seq: 2)))
        fixture.lifecycle.enterForeground()
        await waitUntil { isConnected(fixture.store) && fixture.store.lastSeq == 2 }
        await fixture.cleanUp()
    }

    /// Two answers to one host share its link: it closes with the last release; a second release is a no-op.
    @Test(.timeLimit(.minutes(1)))
    func overlappingHoldsShareTheLink() async throws {
        let fixture = try Fixture()
        fixture.lifecycle.start(inBackground: true)
        let link = ScriptedLink(welcome: HostFixtures.welcome(host: "a", seq: 1))
        fixture.connector.enqueue(link)
        let first = try #require(fixture.lifecycle.holdLink(fixture.host.ref))
        let second = try #require(fixture.lifecycle.holdLink(fixture.host.ref))
        await waitUntil { isConnected(fixture.store) }
        await first.release()
        await first.release()
        #expect(isConnected(fixture.store))
        #expect(!link.closed)
        await second.release()
        #expect(link.closed)
        await fixture.cleanUp()
    }

    /// The person opened the app while an answer was under way: its release leaves the foreground link alone. In the
    /// foreground a hold changes nothing.
    @Test(.timeLimit(.minutes(1)))
    func aReleaseInTheForegroundKeepsTheLink() async throws {
        let fixture = try Fixture()
        fixture.lifecycle.start(inBackground: true)
        let link = ScriptedLink(welcome: HostFixtures.welcome(host: "a", seq: 1))
        fixture.connector.enqueue(link)
        let hold = try #require(fixture.lifecycle.holdLink(fixture.host.ref))
        await waitUntil { isConnected(fixture.store) }
        fixture.lifecycle.enterForeground()
        await hold.release()
        #expect(isConnected(fixture.store))
        #expect(!link.closed)

        let foreground = try #require(fixture.lifecycle.holdLink(fixture.host.ref))
        await foreground.release()
        #expect(isConnected(fixture.store))
        await fixture.cleanUp()
    }

    /// Answered from a banner in the foreground, then the app went to the background at once: the answer's link stays
    /// until it is released (else the ack is lost), and is closed then.
    @Test(.timeLimit(.minutes(1)))
    func aHeldLinkOutlivesTheAppGoingToTheBackground() async throws {
        let fixture = try Fixture()
        let link = ScriptedLink(welcome: HostFixtures.welcome(host: "a", seq: 1))
        fixture.connector.enqueue(link)
        fixture.lifecycle.start()
        await waitUntil { isConnected(fixture.store) }
        let hold = try #require(fixture.lifecycle.holdLink(fixture.host.ref))
        await fixture.lifecycle.enterBackground()
        #expect(isConnected(fixture.store))
        #expect(!link.closed)
        await hold.release()
        #expect(link.closed)

        fixture.connector.enqueue(ScriptedLink(welcome: HostFixtures.welcome(host: "a", seq: 2)))
        fixture.lifecycle.enterForeground()
        await waitUntil { isConnected(fixture.store) && fixture.store.lastSeq == 2 }
        await fixture.cleanUp()
    }

    @Test(.timeLimit(.minutes(1)))
    func anUnknownHostIsNotHeld() async throws {
        let fixture = try Fixture()
        fixture.lifecycle.start(inBackground: true)
        #expect(fixture.lifecycle.holdLink(.remote("nope")) == nil)
        await fixture.cleanUp()
    }
}
