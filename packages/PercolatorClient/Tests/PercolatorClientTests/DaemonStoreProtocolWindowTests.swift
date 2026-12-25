import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// ADR 0036 in `DaemonStore`: the connected daemon's protocol, `supports(method:)`, and an older local daemon inside the
/// window used at once and asked once to restart when idle (no prompt), waiting while a terminal runs.
@MainActor @Suite(.timeLimit(.minutes(1))) struct DaemonStoreProtocolWindowTests {
    private static let newerApp = ProtocolVersion.current + 1
    /// What the app asks of an older daemon that can drain without holding (#1248): new work keeps running.
    private static let restartWhenIdle = Request.daemonShutdown(DaemonShutdownParams(restart: true, whenIdle: true, holdNewWork: false))
    private static func isShutdown(_ request: Request) -> Bool {
        if case .daemonShutdown = request { return true }
        return false
    }

    private static func session(terminal: TerminalState?) -> Session {
        var session = Fixtures.session("s", in: Fixtures.project())
        if let terminal {
            session.terminals = [TerminalInfo(
                id: TerminalID(host: Fixtures.host, local: "t"), name: "zsh", command: nil, cwd: "/", state: terminal,
                createdAt: Date(timeIntervalSince1970: 0))]
        }
        return session
    }

    /// A store connected to a daemon speaking this build's protocol; `hook` makes it the local app's store, `newer` a
    /// newer app's.
    private func connected(_ link: ScriptedLink, hook: Bool, newer: Bool) async -> DaemonStore {
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let replace: (@Sendable (MismatchInfo) async -> Bool)? = hook ? { @Sendable _ in true } : nil
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper, onVersionMismatch: replace)
        if newer { store.appProtocol = Self.newerApp }
        store.start()
        await waitUntil { store.connection == DaemonStore.Connection.connected(daemonVersion: "test") }
        return store
    }

    @Test func theDaemonsProtocolIsKeptForTheLink() async {
        let store = await connected(ScriptedLink(welcome: Fixtures.welcome()), hook: false, newer: false)
        #expect(store.peerProtocol == ProtocolVersion.current)
        #expect(store.supports(method: "slots.timelines"))
        await store.stop()
        #expect(store.peerProtocol == nil)
    }

    /// #1566: only a daemon that runs no `then` for it is asked to load a detail again without a click.
    @Test func aPanelsDetailIsReloadedFrom234On() async {
        for (version, reloads) in [(ProtocolVersion.panelDetailReload - 1, false), (ProtocolVersion.current, true)] {
            var welcome = Fixtures.welcome()
            welcome.protocolVersion = version
            let store = await connected(ScriptedLink(welcome: welcome), hook: false, newer: false)
            #expect(store.reloadsPanelDetails == reloads)
            await store.stop()
            #expect(!store.reloadsPanelDetails, "not connected")
        }
    }

    @Test func anOlderLocalDaemonInTheWindowIsAskedOnceToRestartWhenIdle() async {
        let link = ScriptedLink(welcome: Fixtures.welcome(sessions: [Self.session(terminal: .exited)]))
        let store = await connected(link, hook: true, newer: true)
        #expect(await waitFor { link.requests.contains(Self.restartWhenIdle) })
        // Once per link: later session changes don't ask again.
        link.emit(1, .sessionUpserted(Self.session(terminal: nil)))
        await waitUntil { store.sessions.first?.terminals.isEmpty == true }
        #expect(await staysFalse(for: .milliseconds(100)) { link.requests.filter { $0 == Self.restartWhenIdle }.count > 1 })
        #expect(store.connection == DaemonStore.Connection.connected(daemonVersion: "test"))
        #expect(!store.olderDaemonUpdatePending)
        await store.stop()
    }

    @Test func anOlderDaemonThatWouldHoldAllWorkIsNotAskedButReportedPending() async {
        var welcome = Fixtures.welcome(sessions: [Self.session(terminal: .exited)])
        welcome.protocolVersion = DaemonDrain.firstNonHoldingProtocol - 1
        let link = ScriptedLink(welcome: welcome)
        let store = await connected(link, hook: true, newer: true)
        #expect(store.olderDaemonUpdatePending)
        #expect(store.olderDaemonDrainHolds)
        #expect(await staysFalse(for: .milliseconds(100)) { link.requests.contains(where: Self.isShutdown) })
        // The person asks: a drain starts (that daemon holds), and nothing is pending any more.
        link.emit(1, .daemonDrain(DaemonDrainEvent(drain: DaemonDrain(action: .restart, blockers: []))))
        await waitUntil { store.drain != nil }
        #expect(!store.olderDaemonUpdatePending)
        await store.stop()
        #expect(!store.olderDaemonUpdatePending)
    }

    @Test func aCancelledAutomaticRestartLeavesTheUpdatePending() async {
        let link = ScriptedLink(welcome: Fixtures.welcome(sessions: [Self.session(terminal: .exited)]))
        let store = await connected(link, hook: true, newer: true)
        #expect(await waitFor { link.requests.contains(Self.restartWhenIdle) })
        // Asked, no drain yet: nothing to offer (the drain is on its way).
        #expect(!store.olderDaemonUpdatePending)
        link.emit(1, .daemonDrain(DaemonDrainEvent(drain: DaemonDrain(action: .restart, blockers: [], blockerCount: 1, holdsNewWork: false))))
        await waitUntil { store.drain != nil }
        #expect(!store.olderDaemonUpdatePending)
        // The person cancelled it: the update is offered again.
        link.emit(2, .daemonDrain(DaemonDrainEvent(drain: nil)))
        await waitUntil { store.drain == nil }
        #expect(store.olderDaemonUpdatePending)
        #expect(!store.olderDaemonDrainHolds)
        await store.stop()
    }

    @Test func aRunningTerminalOffersTheUpdateInsteadOfAsking() async {
        let link = ScriptedLink(welcome: Fixtures.welcome(sessions: [Self.session(terminal: .running)]))
        let store = await connected(link, hook: true, newer: true)
        #expect(store.olderDaemonUpdatePending)
        await store.stop()
    }

    @Test func theDrainsHoldIsRetargetedKeepingItsAction() async throws {
        var welcome = Fixtures.welcome()
        welcome.snapshot.drain = DaemonDrain(action: .quit, blockers: [], holdsNewWork: true)
        let link = ScriptedLink(welcome: welcome)
        let store = await connected(link, hook: false, newer: false)
        try await store.setDrainHold(false)
        #expect(link.requests.contains(.daemonShutdown(DaemonShutdownParams(restart: false, whenIdle: true, holdNewWork: false))))
        await store.stop()
    }

    @Test func retargetingWithoutADrainIsRefusedLocally() async {
        let link = ScriptedLink(welcome: Fixtures.welcome())
        let store = await connected(link, hook: false, newer: false)
        await #expect(throws: ProtocolError.self) { try await store.setDrainHold(true) }
        #expect(!link.requests.contains(where: Self.isShutdown))
        await store.stop()
    }

    @Test func aRunningTerminalHoldsTheAskUntilItEnds() async {
        let link = ScriptedLink(welcome: Fixtures.welcome(sessions: [Self.session(terminal: .running)]))
        let store = await connected(link, hook: true, newer: true)
        #expect(await staysFalse(for: .milliseconds(100)) { link.requests.contains(Self.restartWhenIdle) })
        link.emit(1, .sessionUpserted(Self.session(terminal: .exited)))
        #expect(await waitFor { link.requests.contains(Self.restartWhenIdle) })
        await store.stop()
    }

    @Test func aSameVersionDaemonOrARemoteHostIsNeverAsked() async {
        let same = ScriptedLink(welcome: Fixtures.welcome())
        let local = await connected(same, hook: true, newer: false)
        let remoteLink = ScriptedLink(welcome: Fixtures.welcome())
        let remote = await connected(remoteLink, hook: false, newer: true)
        #expect(await staysFalse(for: .milliseconds(100)) {
            same.requests.contains(Self.restartWhenIdle) || remoteLink.requests.contains(Self.restartWhenIdle)
        })
        await local.stop()
        await remote.stop()
    }

    @Test func theMismatchNamesTheOutdatedSide() {
        let app = ProtocolWindow(current: 170, minimumPeer: 165)
        let newerHost = MismatchInfo(message: "m", details: VersionMismatch(daemonVersion: "9", protocolVersion: 180, minimumPeer: 172))
        let olderHost = MismatchInfo(message: "m", details: VersionMismatch(daemonVersion: "1", protocolVersion: 160, minimumPeer: 150))
        #expect(newerHost.outdated(app: app) == .this)
        #expect(olderHost.outdated(app: app) == .peer)
        // No details (a daemon before 26): the host is the old one.
        #expect(MismatchInfo(message: "m", details: nil).outdated(app: app) == .peer)
    }
}
