import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// The Xcode choice's requests (#1067, ADR 0031): plain requests; the choices arrive with `project.upserted` /
/// `session.upserted`, the list is the answer's.
@MainActor @Suite(.timeLimit(.minutes(1))) struct DaemonStoreXcodeTests {
    private nonisolated static let installs = [
        XcodeInstall(path: "/Applications/Xcode.app", version: "27.2", build: "27C5050", selected: true),
        XcodeInstall(path: "/Applications/Xcode-beta.app", version: "27.3", build: "27D5", beta: true, betaNumber: 1),
    ]

    private func connected(_ link: ScriptedLink) async -> DaemonStore {
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        return store
    }

    @Test func theListIsTheAnswers() async throws {
        let link = ScriptedLink(welcome: Fixtures.welcome(), responder: { _ in .xcodes(XcodeList(xcodes: Self.installs)) })
        let store = await connected(link)
        #expect(try await store.listXcodes() == Self.installs)
        #expect(link.intents.contains(.xcodeList))
        await store.stop()
    }

    @Test func settingAChoiceSendsItAndLeavesTheMirrorToEvents() async throws {
        let project = Fixtures.project()
        let session = Fixtures.session("s", in: project)
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: [project], sessions: [session]), responder: { request in
            switch request {
            case .projectSetXcode: .project(project)
            default: .session(session)
            }
        })
        let store = await connected(link)
        try await store.setProjectXcode(project.id, xcode: "27.2")
        try await store.setSessionXcode(session.id, xcode: nil)
        #expect(link.intents.contains(.projectSetXcode(ProjectXcodeParams(projectID: project.id, xcode: "27.2"))))
        #expect(link.intents.contains(.sessionSetXcode(SessionXcodeParams(sessionID: session.id, xcode: nil))))
        await store.stop()
    }

    @Test func aRefusalOrAnotherAnswerIsThrown() async {
        let link = ScriptedLink(welcome: Fixtures.welcome(), responder: { request in
            request == .xcodeList ? .accepted : .failure(ProtocolError(code: .notFound, message: "no"))
        })
        let store = await connected(link)
        await #expect(throws: ClientError.self) { try await store.listXcodes() }
        await #expect(throws: ProtocolError.self) { try await store.setProjectXcode(Fixtures.project().id, xcode: "27") }
        await store.stop()
    }
}
