import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// What the supervisor hands the host cache (#139 task 5 builds the real one).
actor RecordingHostCache: HostCaching {
    struct Usage: Equatable {
        var fiveHour: UsageWindow?
        var sevenDay: UsageWindow?
        var account: AccountID
        var at: Date
        var modelWeekly: [ModelUsageWindow]?
    }

    private(set) var usage: [Usage] = []
    /// Every catalog recorded, with the provider it was recorded under.
    private(set) var catalogRecords: [(provider: ProviderID, models: [ModelInfo])] = []
    var catalogs: [[ModelInfo]] { catalogRecords.map(\.models) }

    func recordUsage(_ fiveHour: UsageWindow?, _ sevenDay: UsageWindow?, modelWeekly: [ModelUsageWindow]?, account: AccountID, at date: Date) {
        usage.append(Usage(fiveHour: fiveHour, sevenDay: sevenDay, account: account, at: date, modelWeekly: modelWeekly))
    }

    func usageUpdatedAt(account: AccountID) -> Date? {
        usage.last { $0.account == account }?.at
    }

    func recordCatalog(_ models: [ModelInfo], provider: ProviderID) {
        catalogRecords.append((provider, models))
    }

    private(set) var plans: [(plan: String?, account: AccountID)] = []

    func recordPlan(_ plan: String?, account: AccountID, at date: Date) {
        plans.append((plan, account))
    }

    /// Set by a test to say a catalog is already stored, per provider.
    var storedCatalogs: Set<ProviderID> = []

    /// Windows by model; `recordContextWindow` stores here too.
    private(set) var windows: [String: Int] = [:]

    func recordContextWindow(_ window: Int, model: String) { windows[model] = window }

    func contextWindow(for model: String) -> Int? { windows[model] }

    func setStoredCatalog(_ stored: Bool, provider: ProviderID = .claude) {
        if stored { storedCatalogs.insert(provider) } else { storedCatalogs.remove(provider) }
    }

    func hasCatalog(provider: ProviderID) -> Bool { storedCatalogs.contains(provider) || catalogRecords.contains { $0.provider == provider } }

    /// Every slash command list recorded, with its provider.
    private(set) var commandRecords: [(provider: ProviderID, names: [String])] = []
    var commandLists: [[String]] { commandRecords.map(\.names) }
    /// Set by a test to say a slash command list is already stored, per provider.
    var storedCommands: Set<ProviderID> = []

    func setStoredCommands(_ stored: Bool, provider: ProviderID = .claude) {
        if stored { storedCommands.insert(provider) } else { storedCommands.remove(provider) }
    }

    func recordSlashCommands(_ names: [String], provider: ProviderID) { commandRecords.append((provider, names)) }

    /// Every slash command detail list recorded, with its provider.
    private(set) var detailRecords: [(provider: ProviderID, details: [SlashCommandDetail])] = []

    func recordSlashCommandDetails(_ details: [SlashCommandDetail], provider: ProviderID) { detailRecords.append((provider, details)) }

    func hasSlashCommands(provider: ProviderID) -> Bool {
        storedCommands.contains(provider) || commandRecords.contains { $0.provider == provider && !$0.names.isEmpty }
    }
}

extension ManagerFixture {
    /// One project agent default in the User layer (`project.updateSetting`); nil removes it.
    @discardableResult
    func setAgentDefault(_ project: ProjectID, _ key: ProjectSettingKey, _ value: String?) async throws -> Project {
        try await manager.updateProjectSetting(UpdateProjectSettingParams(projectID: project, key: key, user: value.map { .set(.string($0)) } ?? .remove))
    }

    /// The one field `settings` sets, as a setting key and value; nil unless exactly one is set.
    static func onlyField(_ settings: AgentSettings) -> (ProjectSettingKey, String)? {
        let fields: [(ProjectSettingKey, String?)] = [(.model, settings.model), (.effort, settings.effort), (.permissionMode, settings.permissionMode)]
        let set = fields.compactMap { key, value in value.map { (key, $0) } }
        return set.count == 1 ? set[0] : nil
    }
}

/// `agent.setSettings` and project agent defaults (`project.updateSetting`, User layer): validation, storage, and the
/// live, launch and terminal paths.
@Suite(.timeLimit(.minutes(1))) struct AgentSettingsManagerTests {
    static let claudeID = "00000000-0000-4000-8000-0000000000cc"

    func handler(_ f: ManagerFixture) -> RequestHandler {
        RequestHandler(manager: f.manager, store: f.store, agents: f.agents, terminals: f.terminals, hostID: ManagerFixture.host, gate: .test)
    }

    /// The control requests written to the fake (startup `initialize`/`get_settings` excluded), by subtype and payload.
    static func changeRequests(_ fake: FakeClaude) -> [String] {
        var afterInitialize = false
        return fake.stdinLines().compactMap { line -> String? in
            guard let json = try? JSONDecoder().decode(JSONValue.self, from: Data(line.utf8)),
                  json["type"]?.stringValue == "control_request", let request = json["request"],
                  let subtype = request["subtype"]?.stringValue else {
                afterInitialize = false
                return nil
            }
            // A spawn asks `initialize` then `get_settings`; those two aren't a change.
            defer { afterInitialize = subtype == "initialize" }
            switch subtype {
            case "set_model": return "set_model \(request["model"]?.stringValue ?? "")"
            case "apply_flag_settings": return "effort \(request["settings"]?["effortLevel"]?.stringValue ?? "")"
            case "set_permission_mode": return "mode \(request["mode"]?.stringValue ?? "")"
            case "get_settings": return afterInitialize ? nil : "get_settings"
            default: return nil
            }
        }
    }

    /// Runs one turn on the session's agent and waits for it to end, leaving Claude running between turns.
    static func runTurn(_ f: ManagerFixture, session: Session, extra: [String] = []) async throws {
        try f.fake.enqueue(FakeLine.textTurn(reply: "Hi") + extra)
        var events = f.hub.subscribe().makeAsyncIterator()
        try await f.manager.prompt(AgentPromptParams(agentID: session.agents[0].id, text: "hello"))
        _ = await events.statuses(of: session.id, from: .idle, until: .idle)
    }

    // MARK: Validation and errors

    @Test(.timeLimit(.minutes(1)))
    func everyInvalidSettingReachesTheClientAsInvalidRequest() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let invalid = [
            AgentSettings(model: ""), AgentSettings(model: String(repeating: "m", count: 129)), AgentSettings(model: "op\nus"),
            AgentSettings(effort: "huge"), AgentSettings(permissionMode: "yolo"),
        ]
        for settings in invalid {
            let agentResponse = await handler(f).handle(.agentSetSettings(SetAgentSettingsParams(agentID: session.agents[0].id, settings: settings)))
            guard case .failure(let error) = agentResponse else { Issue.record("accepted \(settings)"); continue }
            #expect(error.code == .invalidRequest, "\(settings)")
            let (key, value) = try #require(ManagerFixture.onlyField(settings))
            let params = UpdateProjectSettingParams(projectID: session.projectID, key: key, user: .set(.string(value)))
            guard case .failure(let projectError) = await handler(f).handle(.projectUpdateSetting(params)) else { Issue.record("accepted \(settings)"); continue }
            #expect(projectError.code == .invalidRequest, "\(settings)")
        }
        let stored = try #require(await f.store.session(session.id))
        #expect(stored.agents[0].settings == nil)
        #expect(await f.store.project(session.projectID)?.settings?.agentDefaults.isEmpty == true)
    }

    @Test(.timeLimit(.minutes(1)))
    func unknownTargetsAreNotFoundAndArchivedSessionsAreRefused() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        await expectAccountError(.notFound) {
            try await f.manager.setAgentSettings(SetAgentSettingsParams(agentID: AgentID(host: ManagerFixture.host, local: "ghost"), settings: AgentSettings(model: "opus")))
        }
        await expectAccountError(.notFound) {
            try await f.setAgentDefault(ProjectID(host: ManagerFixture.host, local: "ghost"), .model, nil)
        }
        _ = try await f.manager.archiveSession(SessionArchiveParams(sessionID: session.id, removeWorktree: false, force: false))
        await expectAccountError(.invalidRequest) {
            try await f.manager.setAgentSettings(SetAgentSettingsParams(agentID: session.agents[0].id, settings: AgentSettings(model: "opus")))
        }
        #expect(await f.store.session(session.id)?.agents[0].settings == nil)
        // The project's defaults still change; the archived agent is left as it was.
        _ = try await f.setAgentDefault(session.projectID, .model, "sonnet")
        #expect(await f.store.session(session.id)?.agents[0].effective == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func theRequestsAnswerTheAgentAndTheProject() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let pick = AgentSettings(model: "opus", effort: "high", permissionMode: "plan")
        guard case .agent(let agent) = await handler(f).handle(.agentSetSettings(SetAgentSettingsParams(agentID: session.agents[0].id, settings: pick)))
        else { Issue.record("not an agent"); return }
        #expect(agent.id == session.agents[0].id)
        #expect(agent.settings == pick)
        let params = UpdateProjectSettingParams(projectID: session.projectID, key: .effort, user: .set(.string("low")))
        guard case .project(let project) = await handler(f).handle(.projectUpdateSetting(params))
        else { Issue.record("not a project"); return }
        #expect(project.settings?.agentDefaults == AgentSettings(effort: "low"))
    }

    @Test(.timeLimit(.minutes(1)))
    func settingsPersistAcrossAReloadAndClearingStoresNothing() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let pick = AgentSettings(model: "opus", permissionMode: "default")
        _ = try await f.manager.setAgentSettings(SetAgentSettingsParams(agentID: session.agents[0].id, settings: pick))
        _ = try await f.setAgentDefault(session.projectID, .effort, "max")

        await f.store.flush()
        let reloaded = StateStore(paths: f.paths, hub: EventHub())
        _ = try await reloaded.load()
        let agent = try #require(await reloaded.session(session.id)?.agents[0])
        #expect(agent.settings == pick)
        #expect(agent.effective == AgentSettings(model: "opus", effort: "max", permissionMode: "default"))
        // The project default lives in the User layer file, not in project.json.
        #expect(ManagerFixture.value(.effort, in: f.repo.appending(path: ".percolator.local.json")) == "max")

        let cleared = try await f.manager.setAgentSettings(SetAgentSettingsParams(agentID: session.agents[0].id, settings: AgentSettings()))
        #expect(cleared.settings == nil)
        let project = try await f.setAgentDefault(session.projectID, .effort, nil)
        #expect(project.settings?.agentDefaults.isEmpty == true)
    }

    // MARK: Settings at create (#866)

    @Test(.timeLimit(.minutes(1)))
    func settingsGivenAtCreateAreStoredAndTheFirstTurnLaunchesWithThem() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let pick = AgentSettings(model: "opus", effort: "high", permissionMode: "plan")
        try f.fake.enqueue(FakeLine.textTurn(reply: "Hi"))
        var events = f.hub.subscribe().makeAsyncIterator()
        let created = try await f.manager.createSession(
            SessionCreateParams(projectID: project.id, name: "n", workspace: .root, prompt: "hello", settings: pick))
        #expect(created.promptError == nil)
        #expect(created.session.agents[0].settings == pick)
        _ = await events.statuses(of: created.session.id, from: .idle, until: .idle)
        let argv = try #require(f.fake.launches().first)
        #expect(argv.contains("--model=opus"))
        #expect(argv.contains("--effort") && argv[argv.firstIndex(of: "--effort")! + 1] == "high")
        #expect(argv.contains("--permission-mode") && argv[argv.firstIndex(of: "--permission-mode")! + 1] == "plan")
        await f.agents.stop([created.session.agents[0].id])
    }

    @Test(.timeLimit(.minutes(1)))
    func emptyOrNoSettingsAtCreateStoreNone() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let none = try await f.manager.createSession(SessionCreateParams(projectID: project.id, name: "a", workspace: .root))
        let empty = try await f.manager.createSession(
            SessionCreateParams(projectID: project.id, name: "b", workspace: .root, settings: AgentSettings()))
        #expect(none.session.agents[0].settings == nil)
        #expect(empty.session.agents[0].settings == nil)
    }

    /// Refused before any checkout: no session, worktree or branch is left behind.
    @Test(.timeLimit(.minutes(1)))
    func invalidSettingsAtCreateAreRefusedAndLeaveNothingBehind() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let before = await f.store.snapshot.sessions
        for settings in [AgentSettings(effort: "huge"), AgentSettings(permissionMode: "yolo"), AgentSettings(model: "")] {
            await expectAccountError(.invalidRequest) {
                _ = try await f.manager.createSession(SessionCreateParams(
                    projectID: project.id, name: "Refused", workspace: .newWorktree(branch: "refused", baseRef: nil), settings: settings))
            }
        }
        #expect(await f.store.snapshot.sessions.count == before.count)
        #expect(try await WorktreeService().branchExists(repository: f.repo, branch: "refused") == false)
        #expect(try await WorktreeService().list(repository: f.repo).allSatisfy { !$0.path.hasSuffix("/refused") })
    }

    // MARK: Live, launch and terminal paths

    @Test(.timeLimit(.minutes(1)))
    func aPickWhileRunningSendsOnlyTheChangedField() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        try await Self.runTurn(f, session: session, extra: ["#control {}", "#control " + FakeLine.settingsResponse(model: "claude-opus-5", effort: nil)])
        #expect(await f.agents.isProcessRunning(session.agents[0].id))

        let agent = try await f.manager.setAgentSettings(SetAgentSettingsParams(agentID: session.agents[0].id, settings: AgentSettings(model: "opus")))
        #expect(Self.changeRequests(f.fake) == ["set_model opus", "get_settings"])
        // What Claude said it runs with, over what it reported at start (`system/init`).
        #expect(agent.effective == AgentSettings(model: "claude-opus-5", permissionMode: "default"))
        #expect(f.fake.launches().count == 1)
        await f.agents.stop([agent.id])
    }

    @Test(.timeLimit(.minutes(1)))
    func aPickWithNothingRunningSendsNothingAndTheNextLaunchHasIt() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = try await f.manager.setAgentSettings(
            SetAgentSettingsParams(agentID: session.agents[0].id, settings: AgentSettings(model: "opus", effort: "high"))
        )
        #expect(agent.effective == AgentSettings(model: "opus", effort: "high"))
        #expect(f.fake.stdinLines().isEmpty)
        #expect(f.fake.launches().isEmpty)

        try await Self.runTurn(f, session: session)
        let argv = try #require(f.fake.launches().first)
        #expect(argv.contains("--model=opus"))
        #expect(argv.contains("--effort") && argv[argv.firstIndex(of: "--effort")! + 1] == "high")
        await f.agents.stop([agent.id])
    }

    @Test(.timeLimit(.minutes(1)))
    func aPickInTerminalModeIsStoredForTheNextTerminalCommand() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        try await f.store.updateSession(session.id) {
            $0.agents[0].mode = .terminal
            $0.agents[0].conversationID = Self.claudeID
        }
        let agent = try await f.manager.setAgentSettings(
            SetAgentSettingsParams(agentID: session.agents[0].id, settings: AgentSettings(model: "opus", permissionMode: "bypassPermissions"))
        )
        #expect(agent.settings == AgentSettings(model: "opus", permissionMode: "bypassPermissions"))
        #expect(agent.effective == nil)
        #expect(f.fake.stdinLines().isEmpty && f.fake.launches().isEmpty)
        #expect(await f.agents.runnerCount == 0)

        let stored = try #require(await f.store.session(session.id))
        let project = try #require(await f.store.project(session.projectID))
        let program = try await f.agents.terminalCommand(for: stored.agents[0], in: stored, project: project)
        #expect(Array(program.arguments.prefix(6)) == [
            "--resume", Self.claudeID, "--model=opus", "--permission-mode", "bypassPermissions", "--allow-dangerously-skip-permissions",
        ])
    }

    @Test(.timeLimit(.minutes(1)))
    func returningFromAHandoffShowsAPickMadeMeanwhile() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let id = session.agents[0].id
        try await f.store.updateSession(session.id) {
            $0.agents[0].mode = .terminal
            $0.agents[0].conversationID = Self.claudeID
            $0.agents[0].effective = AgentSettings(model: "claude-test", permissionMode: "default")
        }
        let pick = AgentSettings(model: "opus", permissionMode: "bypassPermissions")
        _ = try await f.manager.setAgentSettings(SetAgentSettingsParams(agentID: id, settings: pick))
        #expect(await f.store.session(session.id)?.agents[0].effective == AgentSettings(model: "claude-test", permissionMode: "default"))

        let returned = try await f.manager.returnAgentToRendered(AgentTarget(agentID: id))
        #expect(returned.agents[0].mode == .rendered)
        #expect(returned.agents[0].effective == pick)
        #expect(f.fake.launches().isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func returningFromAHandoffWithoutAPickKeepsWhatWasReported() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let id = session.agents[0].id
        let reported = AgentSettings(model: "claude-test", effort: "high", permissionMode: "plan")
        try await f.store.updateSession(session.id) {
            $0.agents[0].mode = .terminal
            $0.agents[0].conversationID = Self.claudeID
            $0.agents[0].effective = reported
        }
        let returned = try await f.manager.returnAgentToRendered(AgentTarget(agentID: id))
        #expect(returned.agents[0].effective == reported)
    }

    @Test(.timeLimit(.minutes(1)))
    func aProjectDefaultReachesAgentsWithoutTheirOwnPick() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let a = try await f.rootSession(named: "a")
        let b = try await f.manager.createSession(SessionCreateParams(projectID: a.projectID, name: "b", workspace: .root)).session
        let c = try await f.manager.createSession(SessionCreateParams(projectID: a.projectID, name: "c", workspace: .root)).session
        _ = try await f.manager.setAgentSettings(SetAgentSettingsParams(agentID: b.agents[0].id, settings: AgentSettings(model: "opus")))
        try await Self.runTurn(f, session: a, extra: ["#control {}", "#control " + FakeLine.settingsResponse(model: "claude-sonnet-5", effort: nil)])
        try await Self.runTurn(f, session: b)

        let project = try await f.setAgentDefault(a.projectID, .model, "sonnet")
        #expect(project.settings?.agentDefaults == AgentSettings(model: "sonnet"))
        // Only a (running, no pick of its own) is told; b keeps its own model; c isn't running, so it just resolves.
        #expect(Self.changeRequests(f.fake) == ["set_model sonnet", "get_settings"])
        #expect(await f.store.session(a.id)?.agents[0].effective?.model == "claude-sonnet-5")
        #expect(await f.store.session(c.id)?.agents[0].effective == AgentSettings(model: "sonnet"))
        let launches = f.fake.launches()
        #expect(!launches[0].contains { $0.hasPrefix("--model=") })
        #expect(launches[1].contains("--model=opus"))
        await f.agents.stop([a.agents[0].id, b.agents[0].id])
    }

    @Test(.timeLimit(.minutes(1)))
    func clearingAPickFallsBackToTheProjectDefaultLive() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        _ = try await f.setAgentDefault(session.projectID, .model, "sonnet")
        _ = try await f.manager.setAgentSettings(SetAgentSettingsParams(agentID: session.agents[0].id, settings: AgentSettings(model: "opus")))
        try await Self.runTurn(f, session: session, extra: ["#control {}", "#control " + FakeLine.settingsResponse(model: "claude-sonnet-5", effort: nil)])
        #expect(f.fake.launches().first?.contains("--model=opus") == true)

        let agent = try await f.manager.setAgentSettings(SetAgentSettingsParams(agentID: session.agents[0].id, settings: AgentSettings()))
        #expect(agent.settings == nil)
        #expect(Self.changeRequests(f.fake) == ["set_model sonnet", "get_settings"])
        #expect(agent.effective?.model == "claude-sonnet-5")
        await f.agents.stop([agent.id])
    }

    @Test(.timeLimit(.minutes(1)))
    func clearingToTheCLIDefaultRetiresClaudeSoTheNextLaunchHasNoFlag() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let id = session.agents[0].id
        _ = try await f.manager.setAgentSettings(SetAgentSettingsParams(agentID: id, settings: AgentSettings(model: "opus")))
        try await Self.runTurn(f, session: session)

        _ = try await f.manager.setAgentSettings(SetAgentSettingsParams(agentID: id, settings: AgentSettings()))
        #expect(Self.changeRequests(f.fake).isEmpty)
        #expect(await TerminalProbe.eventually { await !f.agents.isProcessRunning(id) })
        try await Self.runTurn(f, session: session)
        let launches = f.fake.launches()
        try #require(launches.count == 2)
        #expect(launches[0].contains("--model=opus"))
        #expect(!launches[1].contains { $0.hasPrefix("--model=") })
        await f.agents.stop([id])
    }

    /// What Claude says to a live switch to Bypass on a process launched without the opt-in (probed on Claude Code).
    static let bypassDisabled = "#control-error Cannot set permission mode to bypassPermissions because it is disabled by settings or configuration"

    /// A refused (or unanswered) live switch keeps showing the old mode; the relaunch it causes has the new one as flags.
    func expectBypassWaitsForTheRelaunch(failure: String) async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let id = session.agents[0].id
        try await Self.runTurn(f, session: session, extra: [failure])
        #expect(await f.store.session(session.id)?.agents[0].effective?.permissionMode == "default")

        let agent = try await f.manager.setAgentSettings(SetAgentSettingsParams(agentID: id, settings: AgentSettings(permissionMode: "bypassPermissions")))
        #expect(Self.changeRequests(f.fake) == ["mode bypassPermissions"])
        #expect(agent.effective?.permissionMode == "default", "Claude didn't switch, so the old mode still applies")
        #expect(await TerminalProbe.eventually { await !f.agents.isProcessRunning(id) })
        #expect(await f.store.session(session.id)?.agents[0].effective?.permissionMode == "default")

        try await Self.runTurn(f, session: session)
        let launches = f.fake.launches()
        #expect(launches.count == 2)
        let argv = try #require(launches.last)
        let flag = try #require(argv.firstIndex(of: "--permission-mode"))
        #expect(Array(argv[flag...].prefix(3)) == ["--permission-mode", "bypassPermissions", "--allow-dangerously-skip-permissions"])
        await f.agents.stop([id])
    }

    @Test(.timeLimit(.minutes(1)))
    func aRefusedLiveSwitchToBypassKeepsTheOldModeUntilTheRelaunch() async throws {
        try await expectBypassWaitsForTheRelaunch(failure: Self.bypassDisabled)
    }

    @Test(.timeLimit(.minutes(1)))
    func anUnansweredLiveSwitchToBypassKeepsTheOldModeUntilTheRelaunch() async throws {
        // The control deadline is 10 s.
        try await expectBypassWaitsForTheRelaunch(failure: "#control-silent")
    }

    @Test(.timeLimit(.minutes(1)))
    func concurrentPicksAreAppliedOneAfterAnotherAndTheLastWins() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let id = session.agents[0].id
        try await Self.runTurn(f, session: session, extra: [
            "#control {}", "#control " + FakeLine.settingsResponse(model: "claude-a", effort: nil),
            "#control {}", "#control " + FakeLine.settingsResponse(model: "claude-b", effort: nil),
        ])
        try await f.store.updateSession(session.id) { $0.agents[0].settings = AgentSettings(model: "a") }
        let first = await f.agents.scheduleReconcile(agent: id, session: session.id)
        try await f.store.updateSession(session.id) { $0.agents[0].settings = AgentSettings(model: "b") }
        let second = await f.agents.scheduleReconcile(agent: id, session: session.id)
        await first.value
        await second.value
        // The first reads what is stored when it runs (`a`, or already `b`); either way the changes never interleave and
        // the last one Claude hears is what was stored last.
        let requests = Self.changeRequests(f.fake)
        #expect(requests == ["set_model a", "get_settings", "set_model b", "get_settings"] || requests == ["set_model b", "get_settings"])
        #expect(await f.agents.pendingSettingsCount == 0)
        await f.agents.stop([id])
    }

    @Test(.timeLimit(.minutes(1)))
    func anArchiveEndsAPickInFlightAndLeavesNothingQueued() async throws {
        let f = try await ManagerFixture.make(controlTimeout: TestTiming.beyondTheTimeLimit)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let id = session.agents[0].id
        // Claude never answers the change: only the archive's stop ends the wait (its deadline is past the time limit).
        try await Self.runTurn(f, session: session, extra: ["#control-silent"])
        let pick = Task { try await f.manager.setAgentSettings(SetAgentSettingsParams(agentID: id, settings: AgentSettings(model: "opus"))) }
        #expect(await TerminalProbe.eventually { Self.changeRequests(f.fake) == ["set_model opus"] })
        let started = ContinuousClock.now
        _ = try await f.manager.archiveSession(SessionArchiveParams(sessionID: session.id, removeWorktree: false, force: false))
        _ = try await pick.value
        #expect(ContinuousClock.now - started < TestTiming.prompt)
        #expect(await f.agents.runnerCount == 0)
        #expect(await f.agents.pendingSettingsCount == 0)
        // A change scheduled after the agent is gone touches nothing.
        let archived = try #require(await f.store.session(session.id)?.agents[0])
        // The unanswered pick reported nothing: it shows as picked if its reconcile wrote before the archive committed,
        // else what `system/init` said. The mode is init's either way.
        let archivedEffective = try #require(archived.effective)
        #expect([AgentSettings(model: "opus", permissionMode: "default"), AgentSettings(model: "claude-test", permissionMode: "default")]
            .contains(archivedEffective))
        try await f.store.updateSession(session.id) { $0.agents[0].settings = AgentSettings(model: "haiku") }
        let late = await f.agents.scheduleReconcile(agent: id, session: session.id)
        await late.value
        #expect(await f.agents.runnerCount == 0)
        #expect(await f.store.session(session.id)?.agents[0].effective == archivedEffective)
    }

    // MARK: Status updates

    @Test(.timeLimit(.minutes(1)))
    func contextLandsOnTheAgentAndSurvivesARestartAndUsageGoesToTheHostCache() async throws {
        let cache = RecordingHostCache()
        let f = try await ManagerFixture.make(hostCache: cache)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        try f.fake.enqueue([
            "#await", FakeLine.initialize(),
            FakeLine.assistantUsage(input: 10, cacheRead: 20, cacheCreation: 30, output: 40),
            FakeLine.rateLimit(status: "allowed", type: "five_hour", resetsAt: 1_792_191_600, fiveHour: (0.25, 1_792_191_600), sevenDay: nil),
            FakeLine.result(contextWindow: 200_000),
        ])
        try await f.manager.prompt(AgentPromptParams(agentID: session.agents[0].id, text: "hi"))
        let expected = ContextUsage(usedTokens: 100, windowTokens: 200_000)
        #expect(await TerminalProbe.eventually { await f.store.session(session.id)?.agents[0].context == expected })
        #expect(await TerminalProbe.eventually { await cache.usage.count == 1 })
        #expect(await cache.usage == [RecordingHostCache.Usage(
            fiveHour: UsageWindow(utilization: 0.25, resetsAt: Date(timeIntervalSince1970: 1_792_191_600), durationMinutes: 300), sevenDay: nil,
            account: Account.defaultID, at: ManagerFixture.now
        )])
        await f.agents.stop([session.agents[0].id])

        await f.store.flush()
        let reloaded = StateStore(paths: f.paths, hub: EventHub())
        _ = try await reloaded.load()
        #expect(await reloaded.session(session.id)?.agents[0].context == expected)
    }

    @Test(.timeLimit(.minutes(1)))
    func statusUpdatesMergeIntoTheAgentAndForwardWithThePinnedAccount() async throws {
        let cache = RecordingHostCache()
        let f = try await ManagerFixture.make(hostCache: cache)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let id = session.agents[0].id
        try await f.store.updateSession(session.id) { $0.accountID = "work" }

        // A window with no usage yet shows nothing (not 0%); the next usage report takes it.
        await f.agents.recordForTesting(.contextWindow(1000, model: nil), agent: id, session: session.id)
        #expect(await f.store.session(session.id)?.agents[0].context == nil)
        await f.agents.recordForTesting(.contextUsage(42), agent: id, session: session.id)
        #expect(await f.store.session(session.id)?.agents[0].context == ContextUsage(usedTokens: 42, windowTokens: 1000))
        await f.agents.recordForTesting(.effective(AgentSettings(model: "opus", permissionMode: "default")), agent: id, session: session.id)
        await f.agents.recordForTesting(.effective(AgentSettings(effort: "high")), agent: id, session: session.id)
        #expect(await f.store.session(session.id)?.agents[0].effective == AgentSettings(model: "opus", effort: "high", permissionMode: "default"))

        let models = [ModelInfo(value: "opus", displayName: "Opus")]
        await f.agents.recordForTesting(.catalog(models), agent: id, session: session.id)
        await f.agents.recordForTesting(.usageWindows(fiveHour: nil, sevenDay: UsageWindow(utilization: 0.5)), agent: id, session: session.id)
        #expect(await cache.catalogs == [models])
        #expect(await cache.usage.map(\.account) == ["work"])

        // A status update never touches the session's lifecycle fields.
        let stored = try #require(await f.store.session(session.id))
        #expect(stored.status == .idle && stored.unread == false && stored.agents[0].turn == nil)
    }

    /// Usage and plan of a session on its provider's System account go under that provider's System id: Claude's
    /// `default`, Codex's `default:codex` (never Claude's); a pinned session's under its pin.
    @Test(.timeLimit(.minutes(1)))
    func usageAndPlanOfTheSystemAccountAreKeyedByTheAgentsProvider() async throws {
        let cache = RecordingHostCache()
        let f = try await ManagerFixture.make(hostCache: cache)
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        func session(_ name: String, provider: ProviderID, pin: AccountID?) async throws -> Session {
            let made = try await f.manager.createSession(SessionCreateParams(projectID: project.id, name: name, workspace: .root)).session
            return try await f.store.updateSession(made.id) { session in
                session.agents[0].provider = provider
                session.accountID = pin
            }
        }
        let claude = try await session("claude", provider: .claude, pin: nil)
        let codex = try await session("codex", provider: .codex, pin: nil)
        let codexPinned = try await session("codex-work", provider: .codex, pin: "work")
        let codexExplicit = try await session("codex-default", provider: .codex, pin: Account.defaultID)
        let window = UsageWindow(utilization: 0.5)
        for target in [claude, codex, codexPinned, codexExplicit] {
            await f.agents.recordForTesting(.usageWindows(fiveHour: window, sevenDay: nil), agent: target.agents[0].id, session: target.id)
            await f.agents.recordForTesting(.plan("plus"), agent: target.agents[0].id, session: target.id)
        }
        let codexSystem = Account.systemID(for: .codex)
        #expect(await cache.usage.map(\.account) == [Account.defaultID, codexSystem, "work", codexSystem])
        #expect(await cache.plans.map(\.account) == [Account.defaultID, codexSystem, "work", codexSystem])
    }

    @Test(.timeLimit(.minutes(1)))
    func aLaunchsInitializePlanIsRecordedForThePinnedAccount() async throws {
        let cache = RecordingHostCache()
        let f = try await ManagerFixture.make(hostCache: cache)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let account = try await f.accounts.create(label: "Work")
        try await f.store.updateSession(session.id) { $0.accountID = account.id }
        try f.fake.enqueue([
            "#control " + FakeLine.initializeResponse(models: [ModelInfo(value: "opus", displayName: "Opus")], mode: "default", plan: "Claude Max"),
            "#control-silent",
            "#await", FakeLine.initialize(), FakeLine.result("ok"),
        ])
        try await f.manager.prompt(AgentPromptParams(agentID: session.agents[0].id, text: "hi"))
        #expect(await TerminalProbe.eventually { await cache.plans.count == 1 })
        #expect(await cache.plans.map(\.plan) == ["Claude Max"])
        #expect(await cache.plans.map(\.account) == [account.id])
        await f.agents.stop([session.agents[0].id])
    }

    @Test(.timeLimit(.minutes(1)))
    func aPlanForAnUnpinnedSessionGoesToTheDefaultAccount() async throws {
        let cache = RecordingHostCache()
        let f = try await ManagerFixture.make(hostCache: cache)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        await f.agents.recordForTesting(.plan("Claude Pro"), agent: session.agents[0].id, session: session.id)
        #expect(await cache.plans.map(\.account) == [Account.defaultID])
    }

    static func transcriptLines() -> Data {
        ConversationRebuildTests.transcript([
            #"{"type":"user","uuid":"u1","permissionMode":"plan","message":{"role":"user","content":"hi"}}"#,
            #"{"type":"assistant","effort":"high","message":{"id":"m1","model":"claude-opus-5","role":"assistant","content":[{"type":"text","text":"hello"}],"usage":{"input_tokens":5,"cache_read_input_tokens":3,"cache_creation_input_tokens":2,"output_tokens":7}}}"#,
        ])
    }

    @Test(.timeLimit(.minutes(1)))
    func aRebuildSeedsMissingContextAndEffectiveFromTheTranscript() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        try await ConversationRebuildTests.install(Self.transcriptLines(), as: Self.claudeID, for: session, in: f)
        _ = try await f.agents.subscribe(session.agents[0].id)
        let agent = try #require(await f.store.session(session.id)?.agents[0])
        #expect(agent.context == ContextUsage(usedTokens: 17))
        #expect(agent.effective == AgentSettings(model: "claude-opus-5", effort: "high", permissionMode: "plan"))
    }

    @Test(.timeLimit(.minutes(1)))
    func aRebuildRefreshesUsedTokensAndKeepsTheStoredWindowAndEffective() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        try await ConversationRebuildTests.install(Self.transcriptLines(), as: Self.claudeID, for: session, in: f)
        try await f.store.updateSession(session.id) {
            $0.agents[0].context = ContextUsage(usedTokens: 900, windowTokens: 1000)
            $0.agents[0].effective = AgentSettings(model: "haiku")
        }
        _ = try await f.agents.subscribe(session.agents[0].id)
        let agent = try #require(await f.store.session(session.id)?.agents[0])
        // The transcript's last reply is newer than what was recorded (a hand-off turn never reaches `record`).
        #expect(agent.context == ContextUsage(usedTokens: 17, windowTokens: 1000))
        #expect(agent.effective == AgentSettings(model: "haiku"))
    }

    // MARK: Context window per model

    @Test(.timeLimit(.minutes(1)))
    func aReportedWindowIsRememberedUnderItsModel() async throws {
        let cache = RecordingHostCache()
        let f = try await ManagerFixture.make(hostCache: cache)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let id = session.agents[0].id
        await f.agents.recordForTesting(.contextWindow(1000, model: "claude-opus-5"), agent: id, session: session.id)
        await f.agents.recordForTesting(.contextWindow(2000, model: nil), agent: id, session: session.id)
        #expect(await cache.windows == ["claude-opus-5": 1000])
    }

    @Test(.timeLimit(.minutes(1)))
    func aSeededAgentWithNoStoredWindowGetsTheCachedOne() async throws {
        let cache = RecordingHostCache()
        await cache.recordContextWindow(1_000_000, model: "claude-opus-5")
        let f = try await ManagerFixture.make(hostCache: cache)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        try await ConversationRebuildTests.install(Self.transcriptLines(), as: Self.claudeID, for: session, in: f)
        _ = try await f.agents.subscribe(session.agents[0].id)
        let agent = try #require(await f.store.session(session.id)?.agents[0])
        #expect(agent.context == ContextUsage(usedTokens: 17, windowTokens: 1_000_000))
    }

    @Test(.timeLimit(.minutes(1)))
    func aSeededAgentOfAnUnknownModelKeepsANilWindow() async throws {
        let cache = RecordingHostCache()
        await cache.recordContextWindow(1_000_000, model: "claude-haiku")
        let f = try await ManagerFixture.make(hostCache: cache)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        try await ConversationRebuildTests.install(Self.transcriptLines(), as: Self.claudeID, for: session, in: f)
        _ = try await f.agents.subscribe(session.agents[0].id)
        #expect(await f.store.session(session.id)?.agents[0].context == ContextUsage(usedTokens: 17))
    }

    @Test(.timeLimit(.minutes(1)))
    func aUsageReportWithNoWindowAnywhereGetsTheCachedOneByEffectiveModel() async throws {
        let cache = RecordingHostCache()
        await cache.recordContextWindow(500_000, model: "opus")
        let f = try await ManagerFixture.make(hostCache: cache)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let id = session.agents[0].id
        await f.agents.recordForTesting(.effective(AgentSettings(model: "opus")), agent: id, session: session.id)
        await f.agents.recordForTesting(.contextUsage(42), agent: id, session: session.id)
        #expect(await f.store.session(session.id)?.agents[0].context == ContextUsage(usedTokens: 42, windowTokens: 500_000))
    }

    @Test(.timeLimit(.minutes(1)))
    func aUsageReportForAnUnknownModelLeavesTheWindowNil() async throws {
        let cache = RecordingHostCache()
        await cache.recordContextWindow(500_000, model: "opus")
        let f = try await ManagerFixture.make(hostCache: cache)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let id = session.agents[0].id
        await f.agents.recordForTesting(.effective(AgentSettings(model: "sonnet")), agent: id, session: session.id)
        await f.agents.recordForTesting(.contextUsage(42), agent: id, session: session.id)
        #expect(await f.store.session(session.id)?.agents[0].context == ContextUsage(usedTokens: 42))
    }

    @Test(.timeLimit(.minutes(1)))
    func aWindowIsRecordedUnderTheLaunchedModelWhenKnown() async throws {
        let cache = RecordingHostCache()
        let f = try await ManagerFixture.make(hostCache: cache)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let id = session.agents[0].id
        await f.agents.recordForTesting(.effective(AgentSettings(model: "claude-opus-5[1m]")), agent: id, session: session.id)
        await f.agents.recordForTesting(.contextWindow(1_000_000, model: "claude-opus-5"), agent: id, session: session.id)
        #expect(await cache.windows == ["claude-opus-5[1m]": 1_000_000])
    }

    @Test(.timeLimit(.minutes(1)))
    func aSeededAgentPrefersItsLaunchedModelsWindowAndKeepsVariantsApart() async throws {
        let cache = RecordingHostCache()
        await cache.recordContextWindow(200_000, model: "claude-opus-5")
        await cache.recordContextWindow(1_000_000, model: "claude-opus-5[1m]")
        let f = try await ManagerFixture.make(hostCache: cache)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        try await ConversationRebuildTests.install(Self.transcriptLines(), as: Self.claudeID, for: session, in: f)
        try await f.store.updateSession(session.id) { $0.agents[0].effective = AgentSettings(model: "claude-opus-5[1m]") }
        _ = try await f.agents.subscribe(session.agents[0].id)
        #expect(await f.store.session(session.id)?.agents[0].context == ContextUsage(usedTokens: 17, windowTokens: 1_000_000))
    }

    @Test(.timeLimit(.minutes(1)))
    func aCachedWindowNeverOverridesAStoredOneOnSeed() async throws {
        let cache = RecordingHostCache()
        await cache.recordContextWindow(1_000_000, model: "claude-opus-5")
        let f = try await ManagerFixture.make(hostCache: cache)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        try await ConversationRebuildTests.install(Self.transcriptLines(), as: Self.claudeID, for: session, in: f)
        try await f.store.updateSession(session.id) { $0.agents[0].context = ContextUsage(usedTokens: 900, windowTokens: 1000) }
        _ = try await f.agents.subscribe(session.agents[0].id)
        #expect(await f.store.session(session.id)?.agents[0].context == ContextUsage(usedTokens: 17, windowTokens: 1000))
    }

    @Test(.timeLimit(.minutes(1)))
    func aCachedWindowNeverOverridesAStoredOneOnAUsageReport() async throws {
        let cache = RecordingHostCache()
        await cache.recordContextWindow(500_000, model: "opus")
        let f = try await ManagerFixture.make(hostCache: cache)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let id = session.agents[0].id
        try await f.store.updateSession(session.id) {
            $0.agents[0].effective = AgentSettings(model: "opus")
            $0.agents[0].context = ContextUsage(usedTokens: 1, windowTokens: 1000)
        }
        await f.agents.recordForTesting(.contextUsage(42), agent: id, session: session.id)
        #expect(await f.store.session(session.id)?.agents[0].context == ContextUsage(usedTokens: 42, windowTokens: 1000))
    }

    @Test(.timeLimit(.minutes(1)))
    func aCachedWindowNeverOverridesAPendingOneOnAUsageReport() async throws {
        let cache = RecordingHostCache()
        await cache.recordContextWindow(500_000, model: "opus")
        let f = try await ManagerFixture.make(hostCache: cache)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let id = session.agents[0].id
        try await f.store.updateSession(session.id) { $0.agents[0].effective = AgentSettings(model: "opus") }
        // A window before any usage stays pending, and the next report takes it, not the cached one.
        await f.agents.recordForTesting(.contextWindow(1000, model: nil), agent: id, session: session.id)
        await f.agents.recordForTesting(.contextUsage(42), agent: id, session: session.id)
        #expect(await f.store.session(session.id)?.agents[0].context == ContextUsage(usedTokens: 42, windowTokens: 1000))
    }
}
