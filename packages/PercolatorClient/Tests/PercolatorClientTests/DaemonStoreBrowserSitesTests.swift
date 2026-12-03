import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

@MainActor @Suite(.timeLimit(.minutes(1))) struct DaemonStoreBrowserSitesTests {
    nonisolated private static let project = Fixtures.project()
    nonisolated private static let main = Fixtures.session("main", in: project)

    private func connected(seq: UInt64 = 5, responder: @escaping @Sendable (Request) -> Response = { _ in .accepted })
        async -> (DaemonStore, ScriptedLink) {
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: [Self.project], sessions: [Self.main], seq: seq), responder: responder)
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        return (store, link)
    }

    @Test func clearSendsTheRightRequest() async throws {
        let (store, link) = await connected()
        try await store.clearBrowserSiteData(project: "/p", site: "evil.org")
        #expect(link.intents == [.browserSitesClear(BrowserSitesClearParams(project: "/p", site: "evil.org"))])
        await store.stop()
    }

    @Test func aWrongAnswerKindIsUnexpected() async {
        let (store, _) = await connected { _ in .project(Self.project) }
        await #expect(throws: ClientError.self) { try await store.clearBrowserSiteData(project: "/p", site: "a.dev") }
        await store.stop()
    }

    @Test func anOlderDaemonsBrowserApprovalEventsAreIgnored() async {
        let (store, link) = await connected(seq: 5)
        link.emit(6, .browserApprovalRequested(BrowserApprovalRequest(id: "a", sessionID: Self.main.id, project: "/p", site: "a.dev")))
        link.emit(7, .browserApprovalResolved("a"))
        await waitUntil { store.lastSeq == 7 }
        #expect(store.needsYouCount == 0)
        await store.stop()
    }
}
