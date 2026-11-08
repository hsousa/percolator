import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

@MainActor @Suite(.timeLimit(.minutes(1))) struct DaemonStoreSettingsTests {
    static let usage = AccountUsage(fiveHour: UsageWindow(utilization: 42, resetsAt: Date(timeIntervalSince1970: 100)), updatedAt: Date(timeIntervalSince1970: 50))
    static let models = [ModelInfo(value: "opus", displayName: "Opus", effortLevels: ["low", "high"]), ModelInfo(value: "sonnet", displayName: "Sonnet")]

    private func connected(_ welcome: Welcome, _ handler: @escaping @Sendable (Request) -> Response = { _ in .failure(ProtocolError(code: .invalidRequest, message: "unexpected")) }) async -> (DaemonStore, ScriptedLink) {
        let link = ScriptedLink(welcome: welcome, responder: handler)
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        return (store, link)
    }

    @Test(.timeLimit(.minutes(1)))
    func welcomeFillsUsageAndCatalogAndEventsReplaceThem() async {
        let (store, link) = await connected(Fixtures.welcome(usage: ["default": Self.usage], modelCatalog: Self.models))
        #expect(store.usage == ["default": Self.usage])
        #expect(store.modelCatalog == Self.models)
        let newer = AccountUsage(sevenDay: UsageWindow(utilization: 9), updatedAt: Date(timeIntervalSince1970: 60))
        link.emit(1, .usageUpdated(["work": newer]))
        link.emit(2, .modelCatalogUpdated(provider: .claude, models: [Self.models[1]]))
        await waitUntil { store.lastSeq == 2 }
        #expect(store.usage == ["work": newer])
        #expect(store.modelCatalog == [Self.models[1]])
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func welcomeFillsTheHostsSlashCommandsAndTheEventReplacesThem() async {
        let (store, link) = await connected(Fixtures.welcome(slashCommands: ["compact"]))
        #expect(store.slashCommands == ["compact"])
        link.emit(1, .slashCommandsUpdated(provider: .claude, names: ["compact", "review"]))
        await waitUntil { store.lastSeq == 1 }
        #expect(store.slashCommands == ["compact", "review"])
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aProjectUpsertCarriesItsSlashCommands() async {
        let project = Fixtures.project()
        let (store, link) = await connected(Fixtures.welcome(projects: [project]))
        #expect(store.projects.first?.slashCommands == nil)
        var updated = project
        updated.slashCommands = [.claude: ["deploy", "compact"]]
        link.emit(1, .projectUpserted(updated))
        await waitUntil { store.lastSeq == 1 }
        #expect(store.projects.first?.slashCommands == [.claude: ["deploy", "compact"]])
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aWelcomeWithoutTheFieldsLeavesBothEmpty() async throws {
        let json = #"{"projects":[],"sessions":[]}"#
        let snapshot = try JSONDecoder().decode(Snapshot.self, from: Data(json.utf8))
        let welcome = Welcome(protocolVersion: ProtocolVersion.current, daemonVersion: "test", hostID: Fixtures.host, snapshot: snapshot, seq: 0)
        let (store, _) = await connected(welcome)
        #expect(store.usage.isEmpty)
        #expect(store.modelCatalog.isEmpty)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aReconnectToADaemonWithoutTheFieldsClearsThem() async {
        let first = ScriptedLink(welcome: Fixtures.welcome(usage: ["default": Self.usage], modelCatalog: Self.models))
        let second = ScriptedLink(welcome: Fixtures.welcome())
        let connector = ScriptedConnector()
        connector.enqueue(first)
        connector.enqueue(second)
        let gate = SleepGate()
        let store = DaemonStore(connector: connector, sleep: gate.sleeper)
        store.start()
        await waitUntil { store.modelCatalog == Self.models }
        first.drop()
        await waitUntil { store.connection == .reconnecting(attempt: 1) }
        #expect(store.usage == ["default": Self.usage])  // kept while reconnecting
        gate.release()
        await waitUntil { store.connection == .connected(daemonVersion: "test") && store.usage.isEmpty }
        #expect(store.modelCatalog.isEmpty)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func setAgentSettingsSendsTheRequestAndUpsertsTheAgent() async throws {
        let project = Fixtures.project()
        let session = Fixtures.session("main", in: project)
        var updated = session.agents[0]
        let settings = AgentSettings(model: "opus", effort: "high")
        updated.settings = settings
        updated.effective = settings
        let answer = updated
        let (store, link) = await connected(Fixtures.welcome(projects: [project], sessions: [session])) { request in
            if case .agentSetSettings = request { .agent(answer) } else { .failure(ProtocolError(code: .invalidRequest, message: "unexpected")) }
        }
        try await store.setAgentSettings(updated.id, settings)
        #expect(link.intents == [.agentSetSettings(SetAgentSettingsParams(agentID: updated.id, settings: settings))])
        #expect(store.session(session.id)?.agents[0].settings == settings)
        #expect(store.session(session.id)?.agents[0].effective == settings)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func setAgentSettingsForAnUnknownAgentChangesNothing() async throws {
        let project = Fixtures.project()
        let session = Fixtures.session("main", in: project)
        var stranger = session.agents[0]
        stranger.id = AgentID(host: Fixtures.host, local: "gone")
        let answer = stranger
        let (store, _) = await connected(Fixtures.welcome(projects: [project], sessions: [session])) { _ in .agent(answer) }
        try await store.setAgentSettings(stranger.id, AgentSettings(model: "opus"))
        #expect(store.session(session.id) == session)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func updateProjectSettingOfAnAgentDefaultSendsTheRequestAndUpsertsTheProject() async throws {
        let project = Fixtures.project()
        var updated = project
        updated.settings = ProjectSettings(entries: [.permissionMode: ProjectSettingEntry(user: .string("plan"))])
        let answer = updated
        let (store, link) = await connected(Fixtures.welcome(projects: [project])) { request in
            if case .projectUpdateSetting = request { .project(answer) } else { .failure(ProtocolError(code: .invalidRequest, message: "unexpected")) }
        }
        let write = SettingWrite.pick(.string("plan"), key: .permissionMode, in: project.settings)
        try await store.updateProjectSetting(project.id, write)
        #expect(link.intents == [.projectUpdateSetting(UpdateProjectSettingParams(projectID: project.id, key: .permissionMode, user: .set(.string("plan"))))])
        #expect(store.projects.first?.settings?.agentDefaults == AgentSettings(permissionMode: "plan"))
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func updateProjectSettingForwardsBothSidesOfAScopeWrite() async throws {
        let project = Fixtures.project()
        let answer = project
        let (store, link) = await connected(Fixtures.welcome(projects: [project])) { request in
            if case .projectUpdateSetting = request { .project(answer) } else { .failure(ProtocolError(code: .invalidRequest, message: "unexpected")) }
        }
        let userValue = ProjectSettings(
            entries: [.model: ProjectSettingEntry(user: .string("opus"))], sharedAvailable: true)
        let move = try #require(SettingScope(settings: userValue, key: .model).write(for: .useShared))
        try await store.updateProjectSetting(project.id, move)
        let reset = try #require(SettingScope(settings: userValue, key: .model).write(for: .resetToDefault))
        try await store.updateProjectSetting(project.id, reset)
        #expect(link.intents == [
            .projectUpdateSetting(UpdateProjectSettingParams(projectID: project.id, key: .model, user: .remove, shared: .set(.string("opus")))),
            .projectUpdateSetting(UpdateProjectSettingParams(projectID: project.id, key: .model, user: .remove, shared: .remove)),
        ])
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aRefusedCallThrowsAndLeavesStateUntouched() async {
        let project = Fixtures.project()
        let session = Fixtures.session("main", in: project)
        let (store, _) = await connected(Fixtures.welcome(projects: [project], sessions: [session])) { _ in
            .failure(ProtocolError(code: .invalidRequest, message: "refused"))
        }
        await #expect(throws: (any Error).self) { try await store.setAgentSettings(session.agents[0].id, AgentSettings(model: "x")) }
        await #expect(throws: (any Error).self) { try await store.updateProjectSetting(project.id, key: .model, user: .set(.string("x")), shared: nil) }
        #expect(store.session(session.id) == session)
        #expect(store.projects == [project])
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aWrongAnswerKindThrows() async {
        let project = Fixtures.project()
        let session = Fixtures.session("main", in: project)
        let (store, _) = await connected(Fixtures.welcome(projects: [project], sessions: [session])) { _ in .accepted }
        await #expect(throws: ClientError.self) { try await store.setAgentSettings(session.agents[0].id, AgentSettings()) }
        await #expect(throws: ClientError.self) { try await store.updateProjectSetting(project.id, key: .model, user: .remove, shared: nil) }
        await store.stop()
    }
}
