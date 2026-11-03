import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

@MainActor @Suite struct DaemonStoreBrowserTests {
    private func connected(_ welcome: Welcome, _ handler: @escaping @Sendable (Request) -> Response) async -> (DaemonStore, ScriptedLink) {
        let link = ScriptedLink(welcome: welcome, responder: handler)
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        return (store, link)
    }

    @Test(.timeLimit(.minutes(1)))
    func openAndUpdateSendTheirRequests() async throws {
        let project = Fixtures.project()
        let session = Fixtures.session("main", in: project)
        let tab = BrowserTabID(host: Fixtures.host, local: "b")
        let (store, link) = await connected(Fixtures.welcome(projects: [project], sessions: [session])) { request in
            switch request {
            case .browserOpen: .browserTab(tab)
            case .browserUpdate: .accepted
            default: .failure(ProtocolError(code: .invalidRequest, message: "unexpected"))
            }
        }
        #expect(try await store.openBrowser(session: session.id, url: "", region: nil) == tab)
        let update = BrowserUpdateParams(tabID: tab, url: "http://localhost:1/", title: nil)
        try await store.updateBrowser(update)
        #expect(link.intents == [.browserOpen(BrowserOpenParams(sessionID: session.id, url: "", region: nil)), .browserUpdate(update)])
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aRefusalIsThrown() async {
        let project = Fixtures.project()
        let (store, _) = await connected(Fixtures.welcome(projects: [project])) { _ in
            .failure(ProtocolError(code: .notFound, message: "No such session"))
        }
        await #expect(throws: ProtocolError.self) {
            try await store.openBrowser(session: SessionID(host: Fixtures.host, local: "x"), url: "", region: .side)
        }
        await store.stop()
    }
}
