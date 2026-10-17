import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

@MainActor @Suite struct StoreIntentTests {
    @Test(.timeLimit(.minutes(1)))
    func markSeenSendsTheRequestAndReturnsTheDaemonsSession() async throws {
        let project = Fixtures.project()
        var draft = Fixtures.session("main", in: project)
        draft.unread = true
        let session = draft
        draft.unread = false
        let seen = draft
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: [project], sessions: [session])) { request in
            if case .sessionMarkSeen(let target) = request, target.sessionID == session.id { return .session(seen) }
            return .failure(ProtocolError(code: .invalidRequest, message: "unexpected"))
        }
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }

        let result = try await store.markSeen(session.id)
        #expect(result.unread == false)
        #expect(link.requests == [.sessionMarkSeen(SessionTarget(sessionID: session.id))])
        await store.stop()
    }
}
