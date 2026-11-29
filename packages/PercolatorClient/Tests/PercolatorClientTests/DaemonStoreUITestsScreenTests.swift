import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// The UI-tests-on-this-screen choice and the user shims request (#1011): plain requests; the values arrive with
/// `project.upserted` / `host.settings`.
@MainActor @Suite(.timeLimit(.minutes(1))) struct DaemonStoreUITestsScreenTests {
    private func connected(_ link: ScriptedLink) async -> DaemonStore {
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        return store
    }

    @Test func settingTheChoiceSendsItAndLeavesTheMirrorToEvents() async throws {
        let project = Fixtures.project()
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: [project]), responder: { _ in .project(project) })
        let store = await connected(link)
        try await store.setProjectUITestsScreen(project.id, allowed: true)
        try await store.setProjectUITestsScreen(project.id, allowed: nil)
        #expect(link.intents.contains(.projectSetUITestsScreen(ProjectUITestsScreenParams(projectID: project.id, allowed: true))))
        #expect(link.intents.contains(.projectSetUITestsScreen(ProjectUITestsScreenParams(projectID: project.id, allowed: nil))))
        await store.stop()
    }

    @Test func installingOrRemovingTheUserShimsSendsTheRequest() async throws {
        let link = ScriptedLink(welcome: Fixtures.welcome(), responder: { _ in .accepted })
        let store = await connected(link)
        try await store.setUserShims(installed: true)
        try await store.setUserShims(installed: false)
        #expect(link.intents.contains(.hostSetUserShims(HostUserShimsParams(installed: true))))
        #expect(link.intents.contains(.hostSetUserShims(HostUserShimsParams(installed: false))))
        await store.stop()
    }

    @Test func aRefusalOrAnotherAnswerIsThrown() async {
        let link = ScriptedLink(welcome: Fixtures.welcome(), responder: { request in
            if case .hostSetUserShims = request { return .failure(ProtocolError(code: .invalidRequest, message: "foreign")) }
            return .accepted
        })
        let store = await connected(link)
        await #expect(throws: ProtocolError.self) { try await store.setUserShims(installed: true) }
        await #expect(throws: ClientError.self) { try await store.setProjectUITestsScreen(Fixtures.project().id, allowed: true) }
        await store.stop()
    }

    @Test func theUserShimsRequestRefusesAnotherAnswer() async {
        let project = Fixtures.project()
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: [project]), responder: { _ in .project(project) })
        let store = await connected(link)
        await #expect(throws: ClientError.unexpectedResponse) { try await store.setUserShims(installed: true) }
        await store.stop()
    }
}
