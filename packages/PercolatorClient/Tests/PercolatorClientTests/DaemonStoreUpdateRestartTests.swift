import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// #1259: This Mac's store also restarts a daemon on this app's protocol when it runs an older build than the app (an
/// update that kept the protocol) or from an executable that is gone or in the updater's unpacked copy
/// (`Welcome.staleExecutable`). Same flow as an older protocol (#1248): asked to restart when idle without holding work,
/// a running terminal or a refused ask leaves it to the person (`olderDaemonUpdatePending`).
@MainActor @Suite(.timeLimit(.minutes(1))) struct DaemonStoreUpdateRestartTests {
    private static let restartWhenIdle = Request.daemonShutdown(DaemonShutdownParams(restart: true, whenIdle: true, holdNewWork: false))

    private static func session(terminal: TerminalState?) -> Session {
        var session = Fixtures.session("s", in: Fixtures.project())
        if let terminal {
            session.terminals = [TerminalInfo(
                id: TerminalID(host: Fixtures.host, local: "t"), name: "zsh", command: nil, cwd: "/", state: terminal,
                createdAt: Date(timeIntervalSince1970: 0))]
        }
        return session
    }

    private static func welcome(daemon: String = "26.2", stale: Bool = false, terminal: TerminalState? = nil) -> Welcome {
        var welcome = Fixtures.welcome(sessions: terminal.map { [session(terminal: $0)] } ?? [])
        welcome.daemonVersion = daemon
        welcome.staleExecutable = stale ? true : nil
        return welcome
    }

    /// A store connected through `links` in turn (the next after each drop and a released backoff); `hook` = the local
    /// app's store.
    private func connected(
        _ links: [ScriptedLink], hook: Bool = true, app: String? = "26.2", gate: SleepGate = SleepGate()
    ) async -> DaemonStore {
        let connector = ScriptedConnector()
        for link in links { connector.enqueue(link) }
        let replace: (@Sendable (MismatchInfo) async -> Bool)? = hook ? { @Sendable _ in true } : nil
        let store = DaemonStore(connector: connector, sleep: gate.sleeper, onVersionMismatch: replace)
        store.appVersion = app
        store.start()
        let first = links[0].welcome.daemonVersion
        await waitUntil { store.connection == DaemonStore.Connection.connected(daemonVersion: first) }
        return store
    }

    @Test func anOlderBuildOnTheSameProtocolIsAskedToRestartWhenIdle() async {
        let link = ScriptedLink(welcome: Self.welcome(daemon: "26.1"))
        let store = await connected([link])
        #expect(await waitFor { link.requests.contains(Self.restartWhenIdle) })
        #expect(!store.olderDaemonUpdatePending)
        #expect(!store.daemonExecutableStale)
        await store.stop()
    }

    @Test func versionsCompareNumerically() async {
        let link = ScriptedLink(welcome: Self.welcome(daemon: "26.9"))
        let store = await connected([link], app: "26.10")
        #expect(await waitFor { link.requests.contains(Self.restartWhenIdle) })
        await store.stop()
    }

    @Test func theSameOrANewerOrAnUnversionedBuildIsNeverAsked() async {
        let cases: [(daemon: String, app: String?)] = [
            ("26.2", "26.2"), ("26.3", "26.2"), ("dev", "26.2"), ("26.1", "dev"), ("26.1", nil), ("test", "26.2"), ("26.1", "?"),
        ]
        for (daemon, app) in cases {
            let link = ScriptedLink(welcome: Self.welcome(daemon: daemon))
            let store = await connected([link], app: app)
            #expect(await staysFalse(for: .milliseconds(50)) { link.requests.contains(Self.restartWhenIdle) }, "\(daemon) vs \(String(describing: app))")
            #expect(!store.olderDaemonUpdatePending)
            await store.stop()
        }
    }

    @Test func aStaleExecutableIsAskedToRestartWhenIdleEvenOnTheSameBuild() async {
        let link = ScriptedLink(welcome: Self.welcome(stale: true))
        let store = await connected([link])
        #expect(store.daemonExecutableStale)
        #expect(await waitFor { link.requests.contains(Self.restartWhenIdle) })
        await store.stop()
        #expect(!store.daemonExecutableStale)
    }

    /// #1611: an update's unpacked copy may speak a newer protocol than the app still running.
    @Test func aStaleDaemonOnANewerProtocolIsAskedToo() async {
        var stale = Self.welcome(stale: true)
        stale.protocolVersion = ProtocolVersion.current + 1
        let link = ScriptedLink(welcome: stale)
        let store = await connected([link])
        #expect(await waitFor { link.requests.contains(Self.restartWhenIdle) })
        await store.stop()

        var newer = Self.welcome()
        newer.protocolVersion = ProtocolVersion.current + 1
        let healthy = ScriptedLink(welcome: newer)
        let other = await connected([healthy])
        #expect(await staysFalse(for: .milliseconds(50)) { healthy.requests.contains(Self.restartWhenIdle) })
        #expect(!other.olderDaemonUpdatePending)
        await other.stop()
    }

    @Test func aRemoteOrHelperStoreNeverAsksAStaleOrOlderDaemon() async {
        let link = ScriptedLink(welcome: Self.welcome(daemon: "26.1", stale: true))
        let store = await connected([link], hook: false)
        #expect(await staysFalse(for: .milliseconds(100)) { link.requests.contains(Self.restartWhenIdle) })
        #expect(!store.olderDaemonUpdatePending)
        await store.stop()
    }

    @Test func aRunningTerminalOffersTheRestartInsteadOfAsking() async {
        let link = ScriptedLink(welcome: Self.welcome(stale: true, terminal: .running))
        let store = await connected([link])
        #expect(store.olderDaemonUpdatePending)
        #expect(await staysFalse(for: .milliseconds(100)) { link.requests.contains(Self.restartWhenIdle) })
        // The terminal ends: asked then.
        link.emit(1, .sessionUpserted(Self.session(terminal: .exited)))
        #expect(await waitFor { link.requests.contains(Self.restartWhenIdle) })
        await store.stop()
    }

    /// launchd may start the unpacked copy again: after `maxUpdateRestarts` asks the store stops asking on its own and
    /// leaves the restart to the person, never a restart loop.
    @Test func aDaemonStillStaleAfterTheCappedAsksIsLeftToThePerson() async {
        let links = (0...DaemonStore.maxUpdateRestarts).map { _ in ScriptedLink(welcome: Self.welcome(stale: true)) }
        let gate = SleepGate()
        let store = await connected(links, gate: gate)
        for (index, link) in links.enumerated() {
            if index > 0 {
                links[index - 1].drop()
                gate.release()
            }
            if index < DaemonStore.maxUpdateRestarts {
                #expect(await waitFor { link.requests.contains(Self.restartWhenIdle) }, "link \(index)")
                #expect(!store.olderDaemonUpdatePending)
            } else {
                // Adopted (pending shows only while this link is up), never asked.
                #expect(await waitFor { store.olderDaemonUpdatePending })
                #expect(await staysFalse(for: .milliseconds(100)) { link.requests.contains(Self.restartWhenIdle) })
            }
        }
        await store.stop()
    }

    @Test func anOlderProtocolIsStillAskedOnEveryLink() async {
        // The cap is for the update restarts only: an older protocol keeps #1248's once-per-link ask.
        var welcome = Self.welcome()
        welcome.protocolVersion = ProtocolVersion.current - 1
        let links = (0...DaemonStore.maxUpdateRestarts).map { _ in ScriptedLink(welcome: welcome) }
        let gate = SleepGate()
        let store = await connected(links, gate: gate)
        for (index, link) in links.enumerated() {
            if index > 0 {
                links[index - 1].drop()
                gate.release()
            }
            #expect(await waitFor { link.requests.contains(Self.restartWhenIdle) }, "link \(index)")
        }
        await store.stop()
    }

    @Test func aDrainAlreadyRunningIsNeverRetargeted() async {
        // The person chose to quit (holding new work): reconnecting to an older build must not turn it into a restart.
        var welcome = Self.welcome(daemon: "26.1")
        welcome.snapshot.drain = DaemonDrain(action: .quit, blockers: [DrainBlocker(kind: .turn, sessionID: Fixtures.session("s", in: Fixtures.project()).id)], holdsNewWork: true)
        let link = ScriptedLink(welcome: welcome)
        let store = await connected([link])
        #expect(await staysFalse(for: .milliseconds(100)) { link.requests.contains(where: { if case .daemonShutdown = $0 { true } else { false } }) })
        await store.stop()
    }

    @Test func aRefusedAskLeavesTheRestartToThePerson() async {
        let link = ScriptedLink(welcome: Self.welcome(daemon: "26.1"), responder: { request in
            if case .daemonShutdown = request { return .failure(ProtocolError(code: .internalError, message: "no")) }
            return .accepted
        })
        let store = await connected([link])
        #expect(await waitFor { link.requests.contains(Self.restartWhenIdle) })
        #expect(await waitFor { store.olderDaemonUpdatePending })
        await store.stop()
    }

    /// launchd may resolve the job to another, older copy: a restart that brings the same older build back is not
    /// asked again (it would end idle agents for nothing), the person decides.
    @Test func theSameOlderBuildBackAfterARestartIsLeftToThePerson() async {
        let links = [ScriptedLink(welcome: Self.welcome(daemon: "26.1")), ScriptedLink(welcome: Self.welcome(daemon: "26.1"))]
        let gate = SleepGate()
        let store = await connected(links, gate: gate)
        #expect(await waitFor { links[0].requests.contains(Self.restartWhenIdle) })
        links[0].drop()
        gate.release()
        #expect(await waitFor { store.olderDaemonUpdatePending })
        #expect(await staysFalse(for: .milliseconds(100)) { links[1].requests.contains(Self.restartWhenIdle) })
        await store.stop()
    }

    @Test func onlyThisMacsStoreKnowsTheAppVersion() throws {
        let directory = HostFixtures.directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let registry = HostRegistry(file: directory.appending(path: "hosts.json"), secrets: InMemorySecretStore())
        let hosts = HostsStore(
            local: WaitingConnector(), localAppVersion: "26.2", registry: registry, sleep: SleepGate().sleeper, connectorFactory: ConnectorBox().factory
        )
        let remote = try hosts.addHost(name: "Studio", url: URL(string: "wss://studio.example.com/percolator")!)
        #expect(hosts.local?.store.appVersion == "26.2")
        #expect(remote.store.appVersion == nil)
    }
}
