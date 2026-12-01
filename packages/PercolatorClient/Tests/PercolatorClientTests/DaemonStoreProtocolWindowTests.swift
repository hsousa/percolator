import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// ADR 0036 in `DaemonStore`: the connected daemon's protocol, `supports(method:)`, and an older local daemon inside the
/// window used at once and asked once to restart when idle (no prompt), waiting while a terminal runs.
@MainActor @Suite(.timeLimit(.minutes(1))) struct DaemonStoreProtocolWindowTests {
    private static let newerApp = ProtocolVersion.current + 1
    private static let restartWhenIdle = Request.daemonShutdown(DaemonShutdownParams(restart: true, whenIdle: true))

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

    @Test func anOlderLocalDaemonInTheWindowIsAskedOnceToRestartWhenIdle() async {
        let link = ScriptedLink(welcome: Fixtures.welcome(sessions: [Self.session(terminal: .exited)]))
        let store = await connected(link, hook: true, newer: true)
        #expect(await waitFor { link.requests.contains(Self.restartWhenIdle) })
        // Once per link: later session changes don't ask again.
        link.emit(1, .sessionUpserted(Self.session(terminal: nil)))
        await waitUntil { store.sessions.first?.terminals.isEmpty == true }
        #expect(await staysFalse(for: .milliseconds(100)) { link.requests.filter { $0 == Self.restartWhenIdle }.count > 1 })
        #expect(store.connection == DaemonStore.Connection.connected(daemonVersion: "test"))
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
