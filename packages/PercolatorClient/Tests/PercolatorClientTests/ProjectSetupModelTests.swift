import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// When a project offers setup, and the calls behind it (#1383).
@MainActor @Suite(.timeLimit(.minutes(1))) struct ProjectSetupModelTests {
    private nonisolated static let chat = AgentID(host: Fixtures.host, local: "chat")
    private nonisolated static let workspace = SessionID(host: Fixtures.host, local: "s-ws")

    private nonisolated static func project(configured: Bool? = false, git: Bool = true, setup: ProjectSetup? = nil) -> Project {
        var project = Fixtures.project("alpha")
        project.isGitRepository = git
        project.workspaceSessionID = workspace
        project.settings = ProjectSettings(entries: [:], sharedAvailable: git, isConfigured: configured)
        project.setup = setup
        return project
    }

    private nonisolated static func session(chatOpen: Bool) -> Session {
        var session = Fixtures.session("ws", in: project())
        if chatOpen { session.agents.append(Agent(id: chat, conversationID: nil, previousConversationIDs: [])) }
        return session
    }

    private func connected(
        _ project: Project, chatOpen: Bool = false, version: Int = ProtocolVersion.current, responder: @escaping @Sendable (Request) -> Response = { _ in .accepted }
    ) async -> (DaemonStore, ScriptedLink) {
        var welcome = Fixtures.welcome(projects: [project], sessions: [Self.session(chatOpen: chatOpen)])
        welcome.protocolVersion = version
        let link = ScriptedLink(welcome: welcome, responder: responder), connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        return (store, link)
    }

    private struct Case: Sendable, CustomTestStringConvertible {
        let testDescription: String
        let project: Project
        var chatOpen = false
        var version = ProtocolVersion.current
        let card: Bool
        let command: Bool
    }

    private nonisolated static let cases = [
        Case(testDescription: "nothing set, or only the look", project: project(), card: true, command: true),
        Case(testDescription: "something set", project: project(configured: true), card: false, command: true),
        Case(testDescription: "not git", project: project(git: false), card: false, command: false),
        Case(testDescription: "dismissed on another device", project: project(setup: ProjectSetup(dismissed: true)), card: false, command: true),
        Case(testDescription: "its chat is open", project: project(setup: ProjectSetup(agentID: chat)), chatOpen: true, card: false, command: true),
        Case(testDescription: "its chat was closed with nothing saved", project: project(setup: ProjectSetup(agentID: chat)), card: true, command: true),
        Case(testDescription: "a daemon that says nothing", project: project(configured: nil), card: false, command: true),
        Case(testDescription: "an older daemon", project: project(), version: ProtocolVersion.projectSetup - 1, card: false, command: false),
    ]

    @Test(arguments: cases) private func theCardAndTheCommandShowWhenTheyApply(_ sample: Case) async {
        let (store, _) = await connected(sample.project, chatOpen: sample.chatOpen, version: sample.version)
        #expect(store.offersSetup(sample.project) == sample.card)
        #expect(store.canSetUp(sample.project) == sample.command)
        await store.stop()
    }

    /// #1731: also while the chat that fixes it is open, and never beside the first-time card.
    @Test func whatBrokeGoesBeforeWhatChangedAndADismissedChangeSaysNothing() async {
        let change = ProjectSetupChange(id: "c", files: [ProjectSetupFileChange(path: "a", kind: .added)])
        let failure = ProjectSetupFailure(command: "make", session: "s", exitCode: 1)
        let (store, _) = await connected(Self.project(), chatOpen: true)
        func notice(_ setup: ProjectSetup?, git: Bool = true) -> ProjectSetupNotice? { store.setupNotice(Self.project(configured: true, git: git, setup: setup)) }
        #expect(notice(nil) == nil && notice(ProjectSetup(dismissed: true)) == nil)
        #expect(notice(ProjectSetup(agentID: Self.chat, change: change)) == .outOfDate(change))
        #expect(notice(ProjectSetup(change: change, dismissedChange: "c")) == nil)
        #expect(notice(ProjectSetup(change: change, dismissedChange: "b")) == .outOfDate(change))
        #expect(notice(ProjectSetup(change: change, failure: failure)) == .broken(failure, missing: []))
        #expect(notice(ProjectSetup(missing: [".env"])) == .broken(nil, missing: [".env"]))
        #expect(notice(ProjectSetup(missing: [".env"]), git: false) == nil)
        #expect(!store.offersSetup(Self.project(setup: ProjectSetup(failure: failure))))
        await store.stop()
    }

    @Test func dismissingAChangeNamesIt() async throws {
        let project = Self.project()
        let (store, link) = await connected(project) { _ in .project(project) }
        try await store.dismissSetupChange(project.id, change: "c")
        #expect(link.intents.contains(.projectDismissSetupChange(DismissSetupChangeParams(projectID: project.id, change: "c"))))
        await store.stop()
        let (other, _) = await connected(project)
        await #expect(throws: ClientError.self) { try await other.dismissSetupChange(project.id, change: "c") }
        await other.stop()
    }

    @Test func settingUpAnswersTheChatAndDismissingAsksTheDaemon() async throws {
        let project = Self.project(), session = Self.session(chatOpen: true)
        let (store, link) = await connected(project) { request in
            if case .projectSetUp = request { return .sessionCreated(SessionCreated(session: session, agentID: Self.chat)) }
            return .project(project)
        }
        let opened = try await store.setUpProject(project.id)
        #expect(opened.agent == Self.chat && opened.workspace.id == session.id)
        try await store.dismissProjectSetup(project.id)
        #expect(link.intents.contains(.projectSetUp(ProjectTarget(projectID: project.id))))
        #expect(link.intents.contains(.projectDismissSetup(ProjectTarget(projectID: project.id))))
        await store.stop()
    }

    @Test func anUnexpectedAnswerThrows() async {
        let (store, _) = await connected(Self.project())
        await #expect(throws: ClientError.self) { _ = try await store.setUpProject(Self.project().id) }
        await #expect(throws: ClientError.self) { try await store.dismissProjectSetup(Self.project().id) }
        await store.stop()
    }

    /// The notice appears in the chat right after the agent saved a command.
    @Test func trustIsReadAgainWhenTheProjectsSettingsChange() async {
        let (store, link) = await connected(Self.project())
        let scope = TrustScope(projectID: Self.project().id, sessionID: Self.workspace)
        let before = TrustRefreshKey(scope, in: store)
        #expect(before == TrustRefreshKey(scope, in: store) && before != TrustRefreshKey(nil, in: store))
        var changed = Self.project(configured: true)
        changed.settings?.entries[.setupCommand] = ProjectSettingEntry(user: .string("make"), userApplied: false)
        link.emit(1, .projectUpserted(changed))
        await waitUntil { store.lastSeq == 1 }
        #expect(TrustRefreshKey(scope, in: store) != before)
        await store.stop()
    }
}
