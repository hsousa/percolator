import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// The store's mirror of the daemon's Full Disk Access (#243): Welcome, `host.access` event, `host.checkAccess` answer.
@MainActor @Suite(.timeLimit(.minutes(1))) struct DaemonStoreFullDiskAccessTests {
    private static func welcome(_ fullDiskAccess: Bool?) throws -> Welcome {
        let welcome = Welcome(
            protocolVersion: ProtocolVersion.current, daemonVersion: "test", hostID: Fixtures.host,
            snapshot: Snapshot(projects: [], sessions: [], fullDiskAccess: fullDiskAccess), seq: 0)
        return try JSONDecoder().decode(Welcome.self, from: JSONEncoder().encode(welcome))
    }

    private func connected(_ welcome: Welcome, _ handler: @escaping @Sendable (Request) -> Response = { _ in .accepted }) async -> (DaemonStore, ScriptedLink) {
        let link = ScriptedLink(welcome: welcome, responder: handler)
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        return (store, link)
    }

    @Test(.timeLimit(.minutes(1)))
    func theWelcomeSeedsTheValue() async throws {
        let (denied, _) = await connected(try Self.welcome(false))
        #expect(denied.fullDiskAccess == false)
        await denied.stop()
        let (granted, _) = await connected(try Self.welcome(true))
        #expect(granted.fullDiskAccess == true)
        await granted.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aWelcomeWithoutTheFieldLeavesItNil() async throws {
        let (store, _) = await connected(try Self.welcome(nil))
        #expect(store.fullDiskAccess == nil)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func theEventReplacesTheValue() async throws {
        let (store, link) = await connected(try Self.welcome(false))
        link.emit(1, .hostAccessUpdated(HostAccess(fullDiskAccess: true)))
        await waitUntil { store.fullDiskAccess == true }
        #expect(store.fullDiskAccess == true)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func theCheckAnswerSetsTheValueAndSendsHostCheckAccess() async throws {
        let (store, link) = await connected(try Self.welcome(true)) { request in
            if case .hostCheckAccess = request { .hostAccess(HostAccess(fullDiskAccess: false)) } else { .accepted }
        }
        await store.checkFullDiskAccess()
        #expect(store.fullDiskAccess == false)
        #expect(link.intents.contains { if case .hostCheckAccess = $0 { true } else { false } })
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aFailedCheckKeepsTheValue() async throws {
        let (store, _) = await connected(try Self.welcome(true)) { _ in
            .failure(ProtocolError(code: .invalidRequest, message: "unknown"))
        }
        await store.checkFullDiskAccess()
        #expect(store.fullDiskAccess == true)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aCheckWhileNotConnectedKeepsTheValue() async throws {
        let store = DaemonStore(connector: ScriptedConnector(), sleep: SleepGate().sleeper)
        #expect(store.fullDiskAccess == nil)
        await store.checkFullDiskAccess()
        #expect(store.fullDiskAccess == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func aReconnectWhoseWelcomeLacksTheFieldResetsToNil() async throws {
        let first = ScriptedLink(welcome: try Self.welcome(true))
        let second = ScriptedLink(welcome: try Self.welcome(nil))
        let connector = ScriptedConnector()
        connector.enqueue(first)
        connector.enqueue(second)
        let gate = SleepGate()
        let store = DaemonStore(connector: connector, sleep: gate.sleeper)
        store.start()
        await waitUntil { store.fullDiskAccess == true }
        first.drop()
        await waitUntil { store.connection == .reconnecting(attempt: 1) }
        gate.release()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        #expect(store.fullDiskAccess == nil)
        await store.stop()
    }
}
