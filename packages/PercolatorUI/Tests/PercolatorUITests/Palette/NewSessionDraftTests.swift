import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// The host New Session reads: projects, providers, accounts, defaults; records what was asked.
@MainActor final class FakeNewSessionSource: NewSessionSource {
    var projects: [Project] = []
    var providers: [ProviderInfo] = []
    var accounts: [Account] = []
    var defaultAccountIDs: [ProviderID: AccountID] = [:]
    var hostSettings: HostSettings?
    var usage: [AccountID: AccountUsage] = [:]
    var slashCommandUsageByProvider: [ProviderID: [String: SlashCommandUse]] = [:]
    var branches: [ProjectID: ProjectBranches] = [:]
    /// Thrown by the next create (then cleared).
    var refusal: ProtocolError?
    /// Held until released: a create in flight.
    var holdsCreate = false
    private var held: CheckedContinuation<Void, Never>?
    /// The connection uploads and pending moves go over (#908); nil = none.
    var attachmentTransport: (any AttachmentTransport)?
    private(set) var created: [SessionCreateParams] = []
    private(set) var branchReads = 0
    private(set) var usedCommands: [String] = []

    func providerInfo(for id: ProviderID?) -> ProviderInfo { settingsProvider(for: id) ?? .unknown(id ?? .claude) }
    func settingsProvider(for id: ProviderID?) -> ProviderInfo? { providers.first { $0.id == (id ?? .claude) } }
    func modelCatalog(for id: ProviderID?) -> [ModelInfo] { [] }
    func slashCommands(for id: ProviderID?) -> [String] { [] }
    func slashCommandDetails(for id: ProviderID?) -> [String: SlashCommandDetail] { [:] }
    func recordSlashCommandUse(_ name: String, provider: ProviderID?) async throws { usedCommands.append(name) }

    func projectBranches(_ projectID: ProjectID) async throws -> ProjectBranches {
        branchReads += 1
        await Task.yield()
        guard let list = branches[projectID] else { throw ProtocolError(code: .gitFailed, message: "no") }
        return list
    }

    // swiftlint:disable:next function_parameter_count - the protocol's: one value per create field
    func createSession(
        projectID: ProjectID, name: String, prompt: String?, workspace: WorkspaceRequest?, accountID: AccountID?, autoName: Bool?,
        provider: ProviderID?, settings: AgentSettings?, agentID: AgentID?, attachments: [PromptAttachment]?,
        sessionID: SessionID?, workItem: WorkItem?, onListed: (@MainActor (Session) -> Void)?
    ) async throws -> CreatedSession {
        created.append(SessionCreateParams(
            projectID: projectID, name: name, workspace: workspace, accountID: accountID, prompt: prompt, autoName: autoName, provider: provider,
            settings: settings, agentID: agentID, attachments: attachments, sessionID: sessionID, workItem: workItem))
        if holdsCreate { await withCheckedContinuation { held = $0 } }
        if let refusal {
            self.refusal = nil
            throw refusal
        }
        let session = PaletteFixtures.session("new", name: "New", project: projectID.local)
        onListed?(session)
        return CreatedSession(session: session)
    }

    private(set) var createdAgents: [AgentCreateParams] = []
    func createAgent(_ params: AgentCreateParams, onListed: (@MainActor (Session) -> Void)?) async throws -> CreatedSession {
        createdAgents.append(params)
        if holdsCreate { await withCheckedContinuation { held = $0 } }
        if let refusal {
            self.refusal = nil
            throw refusal
        }
        let session = PaletteFixtures.session("s", name: "S", project: "p1")
        onListed?(session)
        return CreatedSession(session: session)
    }

    func release() {
        holdsCreate = false
        held?.resume()
        held = nil
    }
}

@MainActor @Suite(.timeLimit(.minutes(1))) struct NewSessionDraftTests {
    static let codex = ProviderInfo(id: .codex, displayName: "Codex", available: true)
    static let claude = ProviderInfo(id: .claude, displayName: "Claude", available: true)

    let source = FakeNewSessionSource()
    let app = PaletteFixtures.project("p1", name: "App")
    let site = PaletteFixtures.project("p2", name: "Site", path: "/Users/me/Code/site")

    func draft(_ project: Project? = nil) -> NewSessionDraft {
        source.projects = [app, site]
        return NewSessionDraft(host: .local, project: (project ?? app).id, source: source)
    }

    static func settings(_ values: [ProjectSettingKey: String], defaultWorkspace: DefaultWorkspace? = nil) -> ProjectSettings {
        var entries = values.mapValues { ProjectSettingEntry(user: .string($0)) }
        if let defaultWorkspace { entries[.defaultWorkspace] = ProjectSettingEntry(user: .string(defaultWorkspace.rawValue)) }
        return ProjectSettings(entries: entries)
    }

    // MARK: Create

    @Test func aCreateMintsTheSessionIdAndHandsOverTheListedCallback() async throws {
        let draft = draft()
        #expect(await draft.create(prompt: "Fix the login"))
        let sent = try #require(source.created.first)
        #expect(sent.sessionID?.host == app.id.host)
    }

    @Test func aPromptCreatesWithTheEffectiveDefaultsAndNothingPicked() async throws {
        let draft = draft()
        var opened: [(CreatedSession, String?)] = []
        draft.onCreated = { opened.append(($0, $1)) }
        #expect(await draft.create(prompt: "Fix the login"))
        let sent = try #require(source.created.first)
        #expect(sent.projectID == app.id)
        #expect(sent.prompt == "Fix the login")
        #expect(sent.name == "")
        #expect(sent.workspace == nil)  // the project's default workspace
        #expect(sent.settings == nil)  // the daemon resolves every layer
        // The account is explicit (System included): nil would mean the project's default.
        #expect(sent.accountID == Account.systemID(for: .claude))
        #expect(sent.provider == nil)  // a single-provider host's wire is unchanged
        #expect(opened.map(\.1) == ["Fix the login"])
        #expect(draft.error == nil && !draft.isCreating)
    }

    /// ⌘↵: the palette still closes (`onCommitted`), nothing opens the session, and the next ↵ opens its own again.
    @Test func aBackgroundCreateIsNeverOpened() async {
        let draft = draft()
        var events: [String] = []
        draft.onCommitted = { events.append("committed") }
        draft.onListed = { _ in events.append("listed") }
        draft.onCreated = { [weak draft] _, _ in events.append(draft?.createdInBackground == true ? "background" : "created") }
        #expect(await draft.create(prompt: "p", inBackground: true))
        #expect(events == ["committed", "background"])
        events = []
        #expect(await draft.create(prompt: "q"))
        #expect(events == ["committed", "listed", "created"])
    }

    /// The composer's ⌘Return reaches the create; a popover row still to complete is completed first. New Agent leaves the key.
    @Test func commandReturnInTheComposerStartsInTheBackground() async {
        let draft = draft()
        func composer(_ background: Bool = true) -> Composer {
            Composer(
                session: draft.composerAgent, isTurnActive: false, focus: .constant(false), model: draft.composer,
                hostCommands: ["review"], attachments: draft.attachmentsInput, startsInBackground: background)
        }
        draft.seed("/rev")
        #expect(composer().handleBackgroundKey(.commandReturn))
        #expect(draft.prompt == "/review " && source.created.isEmpty)
        draft.seed("Fix it")
        #expect(!composer(false).handleBackgroundKey(.commandReturn))
        #expect(!composer().handleBackgroundKey(.returnKey))
        #expect(composer().handleBackgroundKey(.commandReturn))
        #expect(await waitFor { source.created.count == 1 && !draft.isCreating })
        #expect(draft.createdInBackground)
    }

    @Test func picksAreSentAndDropOutAfterACreate() async {
        source.providers = [Self.claude]
        let draft = draft()
        draft.pick(AgentSettings(model: "opus", permissionMode: "plan"))
        draft.setWorkspace(.root)
        #expect(await draft.create(prompt: "p"))
        #expect(source.created.last?.settings == AgentSettings(model: "opus", permissionMode: "plan"))
        #expect(source.created.last?.workspace == .root)
        // The next ⌘N starts over.
        #expect(draft.picks == AgentSettings())
        #expect(draft.workspace == .projectDefault)
    }

    @Test(arguments: ["", "  \n ", "/clear", "/model opus", "/diff"])
    func aPromptThatCantStartASessionIsRefusedInline(prompt: String) async {
        let draft = draft()
        #expect(await draft.create(prompt: prompt) == false)
        #expect(draft.error != nil)
        #expect(source.created.isEmpty)
    }

    @Test func otherSlashTextIsSentAsTyped() async {
        let draft = draft()
        #expect(await draft.create(prompt: "/ptr:issue 866"))
        #expect(source.created.map(\.prompt) == ["/ptr:issue 866"])
    }

    @Test func aRefusalStaysInlineAndKeepsTheDraft() async {
        let draft = draft()
        draft.pick(AgentSettings(effort: "high"))
        source.refusal = ProtocolError(code: .branchExists, message: "A branch named x already exists")
        var opened = 0
        draft.onCreated = { _, _ in opened += 1 }
        #expect(await draft.create(prompt: "p") == false)
        #expect(draft.error == ErrorMessage.text(for: ProtocolError(code: .branchExists, message: "A branch named x already exists")))
        #expect(draft.picks == AgentSettings(effort: "high"))
        #expect(opened == 0 && !draft.isCreating)
        // Any change clears the error; the retry goes through.
        draft.setWorkspace(.root)
        #expect(draft.error == nil)
        #expect(await draft.create(prompt: "p"))
    }

    @Test func aRefusalIsReportedToTheHost() async {
        let draft = draft()
        var refused: [String] = []
        draft.onRefused = { refused.append($0) }
        source.refusal = ProtocolError(code: .personDenied, message: "Denied")
        #expect(await draft.create(prompt: "p") == false)
        #expect(refused == [draft.error])
        #expect(await draft.create(prompt: "/clear") == false)
        #expect(refused.count == 1, "a refusal on the page itself (a built-in) isn't reported")
    }

    @Test func aValidCreateIsCommittedBeforeTheDaemonAnswers() async {
        let draft = draft()
        source.holdsCreate = true
        var events: [String] = []
        draft.onCommitted = { events.append("committed") }
        draft.onCreated = { _, _ in events.append("created") }
        let create = Task { await draft.create(prompt: "p") }
        _ = await waitFor { draft.isCreating && source.created.count == 1 }
        #expect(events == ["committed"], "committed while the answer is still pending")
        source.release()
        #expect(await create.value)
        #expect(events == ["committed", "created"])
    }

    @Test func aCreateThatNeverStartsIsNotCommitted() async {
        let draft = draft()
        var committed = 0
        draft.onCommitted = { committed += 1 }
        #expect(await draft.create(prompt: "/clear") == false)
        #expect(committed == 0)
        // A second ↵ while one is in flight doesn't commit again.
        source.holdsCreate = true
        let first = Task { await draft.create(prompt: "p") }
        _ = await waitFor { draft.isCreating && source.created.count == 1 }
        #expect(await draft.create(prompt: "p") == false)
        #expect(committed == 1)
        source.release()
        _ = await first.value
    }

    /// The page appearing and a project switch ask the same load: one read per project.
    @Test func branchesAreReadOncePerProject() async {
        source.branches[app.id] = ProjectBranches(branches: [BranchInfo(name: "feature")], defaultBase: "main")
        source.branches[site.id] = ProjectBranches(branches: [], defaultBase: "main")
        let draft = draft()
        async let first: Void = draft.ensureBranches()
        async let second: Void = draft.ensureBranches()
        _ = await (first, second)
        #expect(source.branchReads == 1)
        await draft.ensureBranches()
        #expect(source.branchReads == 1, "already read")
        draft.setProject(site.id)
        await draft.ensureBranches()
        #expect(source.branchReads == 2)
        #expect(draft.branches.defaultBase == "main" && draft.branches.existingChoices.isEmpty)
    }

    @Test func aSecondCreateWhileOneIsInFlightDoesNothing() async {
        let draft = draft()
        source.holdsCreate = true
        let first = Task { await draft.create(prompt: "p") }
        _ = await waitFor { draft.isCreating && source.created.count == 1 }
        #expect(await draft.create(prompt: "p") == false)
        source.release()
        #expect(await first.value)
        #expect(source.created.count == 1)
    }

    // MARK: Provider and account

    @Test func theProjectsProviderAndAccountAreTheOpeningChoice() {
        source.providers = [Self.claude, Self.codex]
        source.accounts = [Account(id: "work", provider: "codex", label: "Work", createdAt: .now)]
        var codexProject = app
        codexProject.defaultProvider = .codex
        codexProject.defaultAccountID = "work"
        let draft = draft(codexProject)
        source.projects = [codexProject, site]
        #expect(draft.target == ProviderAccountChoice(provider: .codex, accountID: "work"))
        #expect(draft.offersAccountMenu)
    }

    @Test func switchingProviderDropsThePicksAnAccountSwitchKeepsThem() async {
        source.providers = [Self.claude, Self.codex]
        let draft = draft()
        draft.pick(AgentSettings(model: "opus"))
        draft.setTarget(ProviderAccountChoice(provider: .claude, accountID: "default"))
        #expect(draft.picks == AgentSettings(model: "opus"))
        draft.setTarget(ProviderAccountChoice(provider: .codex, accountID: Account.systemID(for: .codex)))
        #expect(draft.picks == AgentSettings())
        #expect(await draft.create(prompt: "p"))
        #expect(source.created.last?.provider == .codex)
        #expect(source.created.last?.accountID == Account.systemID(for: .codex))
    }

    @Test func aPickedProviderThatGoesAwayFallsBackToTheProjects() {
        source.providers = [Self.claude, Self.codex]
        let draft = draft()
        draft.setTarget(ProviderAccountChoice(provider: .codex, accountID: nil))
        source.providers = [Self.claude, ProviderInfo(id: .codex, displayName: "Codex", available: false)]
        #expect(draft.target.provider == .claude)
    }

    // MARK: Shown settings and sources (#668)

    @Test func eachFieldSaysWhereItComesFrom() {
        var project = app
        project.settings = Self.settings([.model: "sonnet"])
        source.hostSettings = HostSettings(
            autoName: .init(enabled: true, model: []), xcslotShims: true, agentDefaults: [.claude: AgentSettings(effort: "max")])
        let draft = draft(project)
        source.projects = [project]
        #expect(draft.shown(.model)?.value == "sonnet")
        #expect(draft.shown(.model)?.source == .project)
        #expect(draft.shown(.effort)?.value == "max")
        #expect(draft.shown(.effort)?.source == .inherited(.host))
        draft.pick(AgentSettings(model: "opus"))
        #expect(draft.shown(.model)?.value == "opus")
        #expect(draft.shown(.model)?.source == .picked)
        #expect(draft.sourceText(.model) == "Model picked here")
        #expect(draft.sourceText(.effort) == "Effort from this host's default")
        // The status bar shows those values without sending them: only the pick is the agent's own.
        let input = draft.statusBarInput
        #expect(input.agent.settings == AgentSettings(model: "opus"))
        #expect(input.projectDefaults?.effort == "max")
    }

    /// #1072: the chip's baseline is a new session in the project, never what was picked here.
    @Test func aPickDoesNotMoveTheNewSessionDefaults() {
        source.hostSettings = HostSettings(
            autoName: .init(enabled: true, model: []), xcslotShims: true, agentDefaults: [.claude: AgentSettings(effort: "max")])
        let draft = draft()
        draft.pick(AgentSettings(effort: "low"))
        let input = draft.statusBarInput
        #expect(input.newSessionDefaults?.effort == "max")
        #expect(StatusBarModel(input, now: .now).chipText(compact: false).hasSuffix("Low"))
    }

    // MARK: Project and workspace

    @Test func anotherProjectStartsTheWorkspaceOver() async {
        source.branches[app.id] = ProjectBranches(branches: [BranchInfo(name: "feature")], defaultBase: "main")
        source.branches[site.id] = ProjectBranches(branches: [], defaultBase: "main")
        let draft = draft()
        await draft.loadBranches()
        draft.setWorkspace(.existingBranch("feature"))
        #expect(draft.workspace == .existingBranch("feature"))
        draft.setProject(site.id)
        #expect(draft.projectID == site.id)
        #expect(draft.workspace == .projectDefault)
        #expect(draft.branches == .loading)
        _ = await waitFor { draft.branches != .loading }
        #expect(await draft.create(prompt: "p"))
        #expect(source.created.last?.projectID == site.id)
    }

    @Test func aGoneProjectIsNotChosen() {
        let draft = draft()
        draft.setProject(ProjectID(host: PaletteFixtures.localID, local: "gone"))
        #expect(draft.projectID == app.id)
    }

    @Test func aBranchCheckedOutElsewhereCantBePickedAndAPickThatStopsBeingSelectableResets() async {
        source.branches[app.id] = ProjectBranches(branches: [
            BranchInfo(name: "free"), BranchInfo(name: "main", checkedOutIn: "/Users/me/Code/app"),
        ], defaultBase: "main")
        let draft = draft()
        await draft.loadBranches()
        draft.setWorkspace(.existingBranch("main"))
        #expect(draft.workspace == .projectDefault)
        draft.setWorkspace(.existingBranch("free"))
        #expect(draft.workspace == .existingBranch("free"))
        source.branches[app.id] = ProjectBranches(branches: [BranchInfo(name: "free", checkedOutIn: "/x/wt-01")], defaultBase: "main")
        await draft.loadBranches()
        #expect(draft.workspace == .projectDefault)
    }

    @Test func aFailedBranchListLeavesTheOtherWorkspaces() async {
        let draft = draft()
        await draft.loadBranches()
        #expect(draft.branches == .failed)
        guard case .list(let items) = draft.workspacePage.content else { Issue.record("not a list"); return }
        #expect(items.map(\.title) == ["Project default", "Project folder", "New worktree", "Couldn't list branches"])
        #expect(items.last?.actions.isEmpty == true)
    }

    @Test func theWorkspaceListOffersBasesAndBranches() async {
        source.branches[app.id] = ProjectBranches(branches: [
            BranchInfo(name: "main", checkedOutIn: "/Users/me/Code/app"), BranchInfo(name: "feature"),
        ], defaultBase: "main")
        var project = app
        project.settings = Self.settings([:], defaultWorkspace: .worktree)
        let draft = draft(project)
        source.projects = [project]
        await draft.loadBranches()
        guard case .list(let items) = draft.workspacePage.content else { Issue.record("not a list"); return }
        #expect(items.map(\.title) == [
            "New worktree (default)", "Project folder", "New worktree from main", "New worktree from feature", "Branch main", "Branch feature",
        ])
        #expect(items.map(\.actions.isEmpty) == [false, false, false, false, true, false])
        #expect(items[4].subtitle == "Checked out in the project folder")
        #expect(items.map(\.isChecked) == [true, false, false, false, false, false])
        #expect(items.allSatisfy { $0.symbol != nil && $0.symbol != "checkmark" })
        // Choosing a row applies it to the draft.
        guard case .apply(let apply) = items[3].actions[0].effect else { Issue.record("not an apply"); return }
        apply()
        #expect(draft.workspace == .newWorktree(base: "feature"))
        #expect(draft.workspaceTitle == "New worktree from feature")
    }

    @Test func aFolderProjectOffersOnlyTheFolder() async {
        let folder = Project(id: ProjectID(host: PaletteFixtures.localID, local: "f"), name: "Notes", path: "/n", isGitRepository: false)
        source.projects = [folder]
        let draft = NewSessionDraft(host: .local, project: folder.id, source: source)
        await draft.loadBranches()
        guard case .list(let items) = draft.workspacePage.content else { Issue.record("not a list"); return }
        #expect(items.map(\.title) == ["Project folder"])
        #expect(draft.workspaceTitle == "Project folder")
    }

    @Test func theProjectListChecksTheCurrentOneAndSwitches() {
        let draft = draft()
        guard case .list(let items) = draft.projectPage.content else { Issue.record("not a list"); return }
        #expect(items.map(\.title) == ["App", "Site"])
        #expect(items.map(\.isChecked) == [true, false])
        #expect(items.map(\.symbol) == ["folder", "folder"])
        guard case .apply(let apply) = items[1].actions[0].effect else { Issue.record("not an apply"); return }
        apply()
        #expect(draft.projectID == site.id)
    }

    // MARK: Options (⌘K)

    /// Every option is a list step whose rows apply to the draft; the current value is checked. With one provider and only
    /// its System account there is no provider step.
    @Test func theOptionsStepsApplyToTheDraft() {
        let single = draft()
        #expect(single.optionsItem.actions.map(\.id) == ["project", "workspace", "model", "effort", "mode"])

        // Claude as the daemon reports it: its effort levels (the bare fixture lists none).
        var claude = ProviderInfo.claudeBuiltIn
        claude.effortLevels = AgentSettings.effortLevels
        source.providers = [claude, Self.codex]
        let draft = draft()
        #expect(draft.optionsItem.actions.map(\.id) == ["project", "workspace", "account", "model", "effort", "mode"])
        func page(_ id: String) -> [PaletteItem] {
            guard let action = draft.optionsItem.actions.first(where: { $0.id == id }) else { return [] }
            switch action.effect {
            case .push(let page): if case .list(let items) = page.content { return items }
            case .pushPage(let make): if case .list(let items)? = make()?.content { return items }
            default: break
            }
            return []
        }
        func apply(_ item: PaletteItem?) {
            guard case .apply(let apply)? = item?.actions.first?.effect else { Issue.record("no apply on \(item?.id ?? "nil")"); return }
            apply()
        }
        apply(page("model").first { $0.id == "new-session-model-opus" })
        #expect(draft.picks.model == "opus")
        #expect(page("model").filter(\.isChecked).map(\.id) == ["new-session-model-opus"])
        apply(page("effort").first { $0.id == "new-session-effort-low" })
        apply(page("mode").first { $0.id == "new-session-mode-plan" })
        #expect(draft.picks == AgentSettings(model: "opus", effort: "low", permissionMode: "plan"))
        #expect(page("effort").filter(\.isChecked).map(\.id) == ["new-session-effort-low"])
        #expect(page("mode").filter(\.isChecked).map(\.id) == ["new-session-mode-plan"])
        #expect((page("model") + page("effort") + page("mode")).allSatisfy { $0.symbol == nil })
        #expect(page("workspace").map(\.title).contains("Project folder"))

        // Rows are named after their provider; a provider with only its System account needs no second line.
        #expect(page("account").map(\.title) == ["Claude", "Codex"])
        #expect(page("account").map(\.subtitle) == [nil, nil])
        #expect(page("account").map(\.isChecked) == [true, false])
        #expect(page("account").allSatisfy { $0.providerIcon != nil })
        apply(page("account").last)
        #expect(draft.target.provider == .codex)
        #expect(draft.picks == AgentSettings(), "another provider drops the picks")
    }

    // MARK: Composer

    @Test func severalAccountsOfAProviderAreToldApartInTheProviderStep() {
        source.providers = [Self.claude]
        source.accounts = [Account(id: "work", label: "Work", email: "me@work.test", createdAt: .now)]
        let draft = draft()
        guard case .list(let items) = draft.accountPage.content else { Issue.record("not a list"); return }
        #expect(draft.accountPage.title == "Provider")
        #expect(items.map(\.title) == ["Claude", "Claude"])
        #expect(items.map(\.subtitle) == ["System", "Work · me@work.test"])
    }

    @Test func theComposersSendCreatesAndASeedReplacesTheText() async {
        let draft = draft()
        draft.seed("Old prompt")
        #expect(draft.prompt == "Old prompt")
        draft.seed("From the banner")
        #expect(draft.prompt == "From the banner")
        #expect(await draft.composerAgent.sendTyped("Go", attachments: [], declining: nil, delivery: .now))
        #expect(source.created.map(\.prompt) == ["Go"])
        await draft.composerAgent.interrupt()
        #expect(draft.composerAgent.slashCommands.isEmpty && draft.composerAgent.failure == nil)
        #expect(draft.composerAgent.pendingRequestID == nil)
        #expect(!draft.composerAgent.sendNotConnected, "creating has no link failure of its own: no Retry")
    }

    /// The composer's commands are those an agent of the picked provider in the project would have; a provider without
    /// slash commands gets none.
    @Test func theComposersCommandsFollowTheProviderAndProject() {
        let slashCodex = ProviderInfo(id: .codex, displayName: "Codex", available: true, slashCommands: true)
        let plainClaude = ProviderInfo(id: .claude, displayName: "Claude", available: true, slashCommands: false)
        source.providers = [plainClaude, slashCodex]
        source.slashCommandUsageByProvider[.codex] = ["review": SlashCommandUse(score: 2, at: .now)]
        var project = app
        project.slashCommands = [.codex: ["review"], .claude: ["compact"]]
        let draft = draft(project)
        source.projects = [project]
        #expect(draft.projectCommands == nil && draft.hostCommands.isEmpty && draft.commandDetails.isEmpty)
        draft.setTarget(ProviderAccountChoice(provider: .codex, accountID: nil))
        #expect(draft.projectCommands == ["review"])
        #expect(draft.hostCommands.isEmpty && draft.commandDetails.isEmpty)  // the fake host lists none
        #expect(draft.commandUsage.keys.sorted() == ["review"])
        #expect(draft.reads(source) && !draft.reads(FakeNewSessionSource()))
        #expect(draft.composerAgent.agentID == NewSessionComposerAgent.agentID)
        #expect(NewSessionRules.BranchList.loaded(ProjectBranches(branches: [BranchInfo(name: "x")], defaultBase: "m")).existingChoices.map(\.id) == ["x"])
        // Nothing reported yet: Claude's built-ins, which have slash commands.
        source.providers = []
        draft.setTarget(ProviderAccountChoice(provider: .claude, accountID: nil))
        #expect(draft.projectCommands == ["compact"])
    }

    @Test func aSlashCommandRunIsCountedOnTheHost() async {
        let draft = draft()
        draft.slashCommandUsed("review")
        #expect(await waitFor { source.usedCommands == ["review"] })
    }
}
