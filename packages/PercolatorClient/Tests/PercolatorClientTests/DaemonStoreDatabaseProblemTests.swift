import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// The store's mirror of why the host's stored projects are missing (#1515): each Welcome replaces it.
@MainActor @Suite(.timeLimit(.minutes(1))) struct DaemonStoreDatabaseProblemTests {
    private static func welcome(_ problem: DatabaseProblem?) -> Welcome {
        Welcome(
            protocolVersion: ProtocolVersion.current, daemonVersion: "test", hostID: Fixtures.host,
            snapshot: Snapshot(projects: [], sessions: [], databaseProblem: problem), seq: 0)
    }

    @Test func aRestartedDaemonsWelcomeClearsIt() async {
        let connector = ScriptedConnector()
        let first = ScriptedLink(welcome: Self.welcome(DatabaseProblem(reason: .openFailed, detail: "locked")))
        connector.enqueue(first)
        connector.enqueue(ScriptedLink(welcome: Self.welcome(nil)))
        let gate = SleepGate()
        let store = DaemonStore(connector: connector, sleep: gate.sleeper)
        store.start()
        await waitUntil { store.databaseProblem != nil }
        #expect(store.databaseProblem == DatabaseProblem(reason: .openFailed, detail: "locked"))
        first.drop()
        await waitUntil { store.connection == .reconnecting(attempt: 1) }
        gate.release()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        #expect(store.databaseProblem == nil)
        await store.stop()
    }

    @Test func aRemoteHostsDetailIsCleanedButKeepsALongPath() {
        let path = "/" + String(repeating: "a", count: 300)
        let cleaned = RemoteNames.clean(Self.welcome(DatabaseProblem(reason: .startedEmpty, detail: "\u{202E}" + path)))
        #expect(cleaned.snapshot.databaseProblem == DatabaseProblem(reason: .startedEmpty, detail: path))
        let endless = DatabaseProblem(reason: .openFailed, detail: String(repeating: "a", count: 5000))
        #expect(RemoteNames.clean(Self.welcome(endless)).snapshot.databaseProblem?.detail?.count == 1024)
    }
}
