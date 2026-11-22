import Foundation
import Observation
import PercolatorClient
import PercolatorProtocol

/// One window's New Session on one host (#866): the project, the workspace, provider + account, the settings picked, the
/// prompt (in its composer) and the last create's error. Kept by the window in memory while it lives (⌘N reopens it, lost
/// on quit); emptied once a create succeeds. The palette page only draws it; every rule is here or in `NewSessionRules`.
@MainActor @Observable public final class NewSessionDraft {
    public typealias Workspace = NewSessionRules.Workspace
    public typealias BranchList = NewSessionRules.BranchList
    public typealias Field = AgentDefaultsPresentation.Field

    public let host: HostRef
    public private(set) var projectID: ProjectID
    public private(set) var workspace: Workspace = .projectDefault
    /// The fields picked here (status bar menus, `/model`, `/effort`, `/mode`); nil fields resolve on the daemon.
    public private(set) var picks = AgentSettings()
    /// The last create's refusal, shown in the palette until the next change.
    public private(set) var error: String?
    public private(set) var isCreating = false
    public private(set) var branches: BranchList = .loading
    /// The provider + account picked here; nil = the project's (`openingTarget`).
    private var pickedTarget: ProviderAccountChoice?

    /// A create succeeded: the session and the prompt sent with it (the host opens it, the palette closes).
    @ObservationIgnored public var onCreated: ((CreatedSession, String?) -> Void)?
    /// A create was refused (the text is also `error`): the host shows it when the page no longer does.
    @ObservationIgnored public var onRefused: ((String) -> Void)?
    /// "Set up <provider>…" from the account menu (the app's Settings); nil offers none.
    @ObservationIgnored public var onSetUp: ((ProviderID) -> Void)?
    @ObservationIgnored let source: any NewSessionSource
    /// The composer's own state (text, caret, popover), kept with the draft so a reopened palette shows it again.
    @ObservationIgnored let composer: ComposerModel
    @ObservationIgnored let statusBarState = StatusBarState()
    /// The text the composer last wrote (debounced): the stored prompt while no composer shows it.
    @ObservationIgnored var storedPrompt = ""
    @ObservationIgnored private var branchLoad = 0
    /// The current project's branch load, shared by whoever asks while it runs.
    @ObservationIgnored private var branchTask: (project: ProjectID, task: Task<Void, Never>)?
    @ObservationIgnored private lazy var agent = NewSessionComposerAgent(draft: self)

    public init(host: HostRef, project: ProjectID, source: any NewSessionSource, clock: any Clock<Duration> = ContinuousClock()) {
        self.host = host
        self.projectID = project
        self.source = source
        composer = ComposerModel(clock: clock)
    }

    /// The draft reads `other` (a host's store replaced since: a new draft).
    public func reads(_ other: any NewSessionSource) -> Bool { source === other }

    // MARK: Derived

    public var project: Project? { source.projects.first { $0.id == projectID } }
    public var isGitRepository: Bool { project?.isGitRepository ?? false }

    /// The provider + account the session runs with: the pick while its provider is still listed (or nothing is listed
    /// yet), else the project's opening choice.
    public var target: ProviderAccountChoice {
        let listed = source.providers
        if let pickedTarget, listed.isEmpty || listed.contains(where: { $0.id == pickedTarget.provider && $0.available }) {
            return pickedTarget
        }
        return openingTarget
    }

    private var openingTarget: ProviderAccountChoice {
        guard let project else { return ProviderAccountChoice(provider: .claude, accountID: Account.systemID(for: .claude)) }
        return ProviderAccountChoices.newSessionSelection(
            project: project, providers: source.providers, accounts: source.accounts, globalDefaults: source.defaultAccountIDs)
    }

    /// What the provider supports, as an agent surface reads it (`ProviderInfo.effective`: Claude's built-ins until reported).
    public var providerInfo: ProviderInfo { ProviderInfo.effective(source.providerInfo(for: target.provider)) }

    /// The provider/account menu's groups (`ProviderAccountPicker`).
    public var accountGroups: [ProviderAccountGroup] {
        ProviderAccountChoices.groups(
            providers: source.providers, accounts: source.accounts, globalDefaults: source.defaultAccountIDs, offersInherit: false,
            selection: target)
    }

    /// The menu is offered with two or more providers, or accounts beyond System.
    public var offersAccountMenu: Bool {
        let groups = accountGroups
        return groups.count > 1 || (groups.first?.rows.count ?? 0) > 1
    }

    /// The project's layered defaults the provider accepts.
    private var projectDefaults: AgentSettings {
        SettingsModel.agentDefaults(project?.settings, provider: source.settingsProvider(for: target.provider))
    }

    /// One field's shown value and where it comes from: picked, the project's, else what the project's Default stands
    /// for (global config, host default, CLI).
    public func shown(_ field: Field) -> (value: String, source: NewSessionRules.Source)? {
        if let value = picks[field] { return (value, .picked) }
        if let value = projectDefaults[field] { return (value, .project) }
        let provider = target.provider
        return AgentDefaultsPresentation.inherited(
            field, provider: provider, providerInfo: source.settingsProvider(for: provider), hostSettings: source.hostSettings,
            catalog: source.modelCatalog(for: provider)
        ).map { ($0.value, .inherited($0.source)) }
    }

    /// The status bar item's hover text.
    public func sourceText(_ field: Field) -> String? { NewSessionRules.sourceText(field, shown(field)?.source) }

    /// The defaults the status bar shows under the picks: each field's inherited value when the project sets none.
    private var shownDefaults: AgentSettings {
        AgentSettings(model: shown(.model)?.value, effort: shown(.effort)?.value, permissionMode: shown(.permissionMode)?.value)
    }

    /// The account sent (System explicit: nil would mean the project's default).
    private var accountToSend: AccountID { target.accountID ?? Account.systemID(for: target.provider) }

    /// What the session's own status bar shows: the new agent as it would start, its account's usage.
    var statusBarInput: StatusBarModel.Input {
        var agent = Agent(id: NewSessionComposerAgent.agentID, conversationID: nil, previousConversationIDs: [], provider: target.provider)
        agent.settings = NewSessionRules.settingsToSend(picks)
        let usageKey = Account.usageKey(pin: accountToSend, provider: target.provider)
        return StatusBarModel.Input(
            agent: agent, projectDefaults: shownDefaults, catalog: source.modelCatalog(for: target.provider), usage: source.usage[usageKey],
            accountName: AccountDisplay.label(for: accountToSend, in: source.accounts), limitActive: false,
            provider: source.providerInfo(for: target.provider), usageAccount: usageKey)
    }

    var composerAgent: any ComposerAgent { agent }

    // The composer's slash commands, as an agent of the provider in the project would have them.
    var projectCommands: [String]? { providerInfo.slashCommands ? project?.slashCommands?[target.provider] : nil }
    var hostCommands: [String] { providerInfo.slashCommands ? source.slashCommands(for: target.provider) : [] }
    var commandDetails: [String: SlashCommandDetail] {
        providerInfo.slashCommands ? source.slashCommandDetails(for: target.provider) : [:]
    }
    var commandUsage: [String: SlashCommandUse] { source.slashCommandUsageByProvider[target.provider] ?? [:] }

    /// A send ran a slash command: counted on the host like an agent's (#824).
    func slashCommandUsed(_ name: String) {
        let provider = target.provider
        Task { [source] in try? await source.recordSlashCommandUse(name, provider: provider) }
    }

    /// The composer's text target: the composer model holds the text; the draft keeps what it writes.
    var composerTarget: ComposerModel.Target {
        ComposerModel.Target(draft: nil, initialText: storedPrompt, write: { [weak self] in self?.storedPrompt = $0 })
    }

    /// The prompt in the composer now.
    public var prompt: String { composer.text(in: composerTarget) }

    // MARK: Changes

    /// Puts `prompt` in the composer (the unavailable-provider banner's last prompt, #235), over what it held.
    public func seed(_ prompt: String) {
        guard !prompt.isEmpty else { return }
        composer.setText(prompt, in: composerTarget)
        composer.flushDraftWrite()
    }

    /// Another project: the workspace starts over (its branches differ) and so does provider + account (the project's).
    /// Picks are kept while the provider stays the same.
    public func setProject(_ id: ProjectID) {
        guard id != projectID, source.projects.contains(where: { $0.id == id }) else { return }
        let provider = target.provider
        projectID = id
        workspace = .projectDefault
        pickedTarget = nil
        if target.provider != provider { picks = AgentSettings() }
        error = nil
        branches = .loading
        Task { await ensureBranches() }
    }

    public func setWorkspace(_ new: Workspace) {
        if case .existingBranch(let name) = new, !branches.isSelectable(name) { return }
        workspace = new
        error = nil
    }

    /// Another provider drops the picks (they were that provider's: the daemon does the same on a switch, #530).
    public func setTarget(_ choice: ProviderAccountChoice) {
        if choice.provider != target.provider { picks = AgentSettings() }
        pickedTarget = choice
        error = nil
    }

    /// A status bar pick or a settings command: the full settings to keep (`StatusBarModel.pick*` merges them).
    public func pick(_ settings: AgentSettings) {
        picks = settings
        error = nil
    }

    /// Reads the project's branches unless they are read or being read (once per project: `setProject` and the page
    /// appearing ask the same load). Returns once they are in, whoever asked first.
    public func ensureBranches() async {
        guard branches == .loading else { return }
        if let running = branchTask, running.project == projectID { return await running.task.value }
        let task = Task { await loadBranches() }
        branchTask = (projectID, task)
        await task.value
    }

    /// Reads the project's branches again (a newer load wins). A branch pick no longer selectable resets.
    public func loadBranches() async {
        branchLoad += 1
        let load = branchLoad, project = projectID
        guard isGitRepository else {
            branches = .loaded(ProjectBranches(branches: [], defaultBase: "HEAD"))
            return
        }
        let list: BranchList
        do { list = .loaded(try await source.projectBranches(project)) } catch { list = .failed }
        guard load == branchLoad, project == projectID else { return }
        branches = list
        if case .existingBranch(let name) = workspace, !list.isSelectable(name) { workspace = .projectDefault }
    }

    // MARK: Create

    /// Why `prompt` can't create a session yet; nil when it can.
    public static func problem(prompt: String) -> String? {
        if NewSessionRules.promptToSend(prompt) == nil { return String(localized: "Type a prompt to start the session.", bundle: #bundle) }
        return NewSessionRules.promptProblem(prompt)
    }

    /// Creates the session with `prompt` (prompt first, #209: the daemon names it). A refusal stays inline; a second ↵ while
    /// one is in flight does nothing. True once created: the draft is then empty for the next ⌘N.
    @discardableResult
    public func create(prompt: String) async -> Bool {
        guard !isCreating else { return false }
        if let problem = Self.problem(prompt: prompt) {
            error = problem
            return false
        }
        isCreating = true
        error = nil
        let sent = NewSessionRules.promptToSend(prompt)
        let target = target
        do {
            let created = try await source.createSession(
                projectID: projectID, name: "", prompt: sent, workspace: workspace.request, accountID: accountToSend, autoName: nil,
                provider: NewSessionRules.providerToSend(target.provider, choiceOffered: source.providers.count >= 2),
                settings: NewSessionRules.settingsToSend(picks))
            isCreating = false
            reset()
            onCreated?(created, sent)
            return true
        } catch {
            let text = ErrorMessage.text(for: error)
            self.error = text
            isCreating = false
            onRefused?(text)
            return false
        }
    }

    /// After a create: the next ⌘N starts over on this project (the composer empties itself once the send returns).
    private func reset() {
        workspace = .projectDefault
        pickedTarget = nil
        picks = AgentSettings()
        error = nil
    }
}

/// The composer's stand-in for an agent that doesn't exist yet: its send creates the session.
@MainActor final class NewSessionComposerAgent: ComposerAgent {
    static let agentID = AgentID(host: HostID(rawValue: "new-session"), local: "draft")
    private weak var draft: NewSessionDraft?

    init(draft: NewSessionDraft) {
        self.draft = draft
    }

    var agentID: AgentID { Self.agentID }
    var slashCommands: [String] { [] }
    var failure: String? { nil }

    func send(_ text: String, attachments: [PromptAttachment]) async -> Bool {
        await draft?.create(prompt: text) ?? false
    }

    func interrupt() async {}
}
