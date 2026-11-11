import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// #475: `DaemonStore.openPreviewTab` (topic held around the request on a remote store).
@MainActor @Suite(.timeLimit(.minutes(1))) struct DaemonStorePreviewTabTests {
    nonisolated static let tab = PreviewTab(id: PreviewTabID(host: Fixtures.host, local: "p"), path: "a.md")

    private func store(_ link: ScriptedLink, joinsTopics: Bool) async -> DaemonStore {
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper, joinsTopics: joinsTopics)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        return store
    }

    @Test func aRemoteOpenHoldsTheSessionsTopicAndAnswersTheTab() async throws {
        let project = Fixtures.project()
        let session = Fixtures.session("main", in: project)
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: [project], sessions: [session]), responder: { request in
            if case .previewOpen = request { return .previewTab(Self.tab) }
            return .accepted
        })
        let store = await store(link, joinsTopics: true)
        #expect(try await store.openPreviewTab(session: session.id, path: "./a.md", region: .main) == Self.tab)
        let open = Request.previewOpen(PreviewOpenParams(sessionID: session.id, path: "./a.md", region: .main))
        #expect(link.intents == [.sub(.session(session.id)), open, .unsub(.session(session.id))])
        #expect(store.topicHolds.isEmpty)
        await store.stop()
    }

    @Test func refusalsAndWrongAnswersThrowAndReleaseTheTopic() async throws {
        let project = Fixtures.project()
        let session = Fixtures.session("main", in: project)
        let refusal = ProtocolError(code: .outsideWorkspace, message: "That path is outside the session's folder.")
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: [project], sessions: [session]), responder: { request in
            guard case .previewOpen(let params) = request else { return .accepted }
            return params.path == "out" ? .failure(refusal) : .accepted
        })
        let store = await store(link, joinsTopics: true)
        await #expect(throws: refusal) { _ = try await store.openPreviewTab(session: session.id, path: "out", region: nil) }
        await #expect(throws: ClientError.unexpectedResponse) { _ = try await store.openPreviewTab(session: session.id, path: "a.md", region: nil) }
        #expect(store.topicHolds.isEmpty)
        await store.stop()
    }
}
