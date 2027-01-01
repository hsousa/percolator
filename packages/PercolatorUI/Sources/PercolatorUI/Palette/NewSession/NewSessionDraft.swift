import Foundation
import Observation
import PercolatorClient
import PercolatorProtocol

/// One window's New Session on one host (#866): the project, the workspace, provider + account, the settings picked, the
/// prompt (in its composer) and the last create's error. Kept by the window in memory while it lives (⌘N reopens it, lost
/// on quit); emptied once a create succeeds. The palette page only draws it; every rule is here or in `NewSessionRules`.
/// With a `sessionID` it is New Agent (#1454): the same page adds an agent to that session, without a project or workspace
/// to pick.
@MainActor @Observable public final class NewSessionDraft {
    public typealias Workspace = NewSessionRules.Workspace
    public typealias BranchList = NewSessionRules.BranchList
    public typealias Field = AgentDefaultsPresentation.Field

    public let host: HostRef
    /// The session the agent joins; nil = New Session.
    public let sessionID: SessionID?
    /// The issue the session is started on (#1617): sent with the create, shown above the message; nil = plain New Session.
    public let workItem: WorkItem?
    /// The issue's title, once known.
    public private(set) var workItemTitle: String?
    /// The issue prompt this draft last filled in: while the composer still holds it, nobody edited it.
    @ObservationIgnored private var filledPrompt: String?
    /// Where a new agent's tab goes (Open…'s chip); nil = main.
    @ObservationIgnored public var region: LayoutRegion?
    public private(set) var projectID: ProjectID
    public private(set) var workspace: Workspace = .projectDefault
    /// The fields picked here (status bar menus, `/model`, `/effort`, `/mode`); nil fields resolve on the daemon.
    public private(set) var picks = AgentSettings()
    /// The last create's refusal, shown in the palette until the next change.
    public private(set) var error: String?
    public private(set) var isCreating = false
    /// The last create was asked to start in the background: `onListed` isn't called and `onCreated` must not open the session.
    @ObservationIgnored public private(set) var createdInBackground = false
    public private(set) var branches: BranchList = .loading
    /// The provider + account picked here; nil = the project's (`openingTarget`).
    private var pickedTarget: ProviderAccountChoice?

    /// A create passed validation and is on its way to the daemon: the host closes the palette now (no waiting on the answer).
    @ObservationIgnored public var onCommitted: (() -> Void)?
    /// The new session is listed (its event arrived, before the create's answer): the host opens it at once.
    @ObservationIgnored public var onListed: (@MainActor (Session) -> Void)?
    /// New Agent's: the agent is listed in its session.
    @ObservationIgnored public var onAgentListed: (@MainActor (AgentID, Session) -> Void)?
    /// A create succeeded: the session and the prompt sent with it (the host opens it, the palette closes).
    @ObservationIgnored public var onCreated: ((CreatedSession, String?) -> Void)?
    /// A create was refused (the text is also `error`): the host shows it when the page no longer does.
    @ObservationIgnored public var onRefused: ((String) -> Void)?
    /// "Set up <provider>…" from the account menu (the app's Settings); nil offers none.
    @ObservationIgnored public var onSetUp: (@MainActor (ProviderID) -> Void)?
    /// UI-test seam (`-PercolatorUITestAttachFile`, #909): the composer's Files / Add Files… attaches this without the picker.
    @ObservationIgnored public var testAttachFile: URL?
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
    /// The composer's text and attachments (#908). Its uploads stage under `pendingAgent`, the core agent id the next
    /// create claims; replaced by a fresh one (new id) once a create succeeds.
    private(set) var composerDraft: ComposerDraft!
    /// The last create's refusal as the protocol sent it (`attachmentNotFound` marks a chip missing).
    @ObservationIgnored private var refusal: ProtocolError?
    /// Moves and discards of the staged files, one after another.
    @ObservationIgnored private var attachmentsWork: Task<Void, Never>?

    public init(
        host: HostRef, project: ProjectID, session: SessionID? = nil, workItem: WorkItem? = nil, source: any NewSessionSource,
        clock: any Clock<Duration> = ContinuousClock()
    ) {
        self.host = host
        sessionID = session
        self.workItem = workItem
        self.projectID = project
        self.source = source
        composer = ComposerModel(clock: clock)
        composerDraft = makeComposerDraft(text: "")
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

    /// The options list offers the account step with two or more providers, or accounts beyond System.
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
        var input = StatusBarModel.Input(
            agent: agent, projectDefaults: shownDefaults, catalog: source.modelCatalog(for: target.provider), usage: source.usage[usageKey],
            accountName: AccountDisplay.label(for: accountToSend, in: source.accounts), limitActive: false,
            provider: source.providerInfo(for: target.provider), usageAccount: usageKey)
        input.newSessionDefaults = AgentDefaultsPresentation.newSession(
            project: project?.settings, provider: target.provider, providerInfo: source.settingsProvider(for: target.provider),
            hostSettings: source.hostSettings, catalog: source.modelCatalog(for: target.provider))
        return input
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

    /// The composer's text target: the composer's draft holds the text (#395); the draft keeps what it writes.
    var composerTarget: ComposerModel.Target {
        ComposerModel.Target(draft: composerDraft, initialText: storedPrompt, write: { [weak self] in self?.storedPrompt = $0 })
    }

    /// What the composer gets for attachments (#908): + menu, paste and drop stage files under `pendingAgent`. No previews
    /// (the agent doesn't exist yet): a chip shows its local original or an icon.
    public var attachmentsInput: ComposerAttachmentsInput {
        ComposerAttachmentsInput(
            draft: composerDraft, previews: nil,
            previewFile: { _, source in if case .file(let url)? = source { url } else { nil } },
            testAttachFile: testAttachFile)
    }

    /// The core agent id the staged files are under and the next create claims (a UUID minted with the draft).
    var pendingAgent: AgentID { composerDraft.uploads.agentID }

    private func makeComposerDraft(text: String) -> ComposerDraft {
        // Lowercase: the only spelling the daemon accepts for a pending id (`AttachmentService.checkPendingShape`).
        let agent = AgentID(host: projectID.host, local: UUID().uuidString.lowercased())
        let uploads = AttachmentUploads(agent: agent, pendingIn: projectID, transport: { [weak source] in source?.attachmentTransport })
        let hooks = ComposerDraft.Hooks(
            send: { [weak self] text, attachments, terms in
                guard let self else { return .refused(nil) }
                return await create(prompt: text, attachments: attachments, inBackground: terms.inBackground) ? .sent : .refused(refusal)
            },
            persistText: { [weak self] in self?.storedPrompt = $0 },
            persistAttachments: { _ in })
        let draft = ComposerDraft(text: text, attachments: ComposerAttachments(), uploads: uploads, hooks: hooks)
        draft.onEmptied = { [weak self, uploads] in self?.discard(uploads) }
        return draft
    }

    /// Runs `work` after the moves and discards before it.
    private func chain(_ work: @escaping @MainActor () async -> Void) {
        let previous = attachmentsWork
        attachmentsWork = Task {
            await previous?.value
            await work()
        }
    }

    /// Returns once every move and discard asked so far has been answered.
    func settled() async {
        while let work = attachmentsWork {
            await work.value
            if attachmentsWork == work { return }
        }
    }

    /// The last file went: its staged dir goes (best effort; the daemon's sweep takes what this misses).
    private func discard(_ uploads: AttachmentUploads) {
        guard uploads === composerDraft.uploads else { return }
        chain { [weak self] in
            guard let transport = self?.source.attachmentTransport, let project = uploads.projectID else { return }
            try? await transport.discardPendingAttachments(agent: uploads.agentID, project: project)
        }
    }

    /// The draft is dropped (its window or host store went): what it staged is discarded, its chips go.
    public func close() async {
        let draft = composerDraft!
        var text = draft.text
        for number in draft.attachments.items.map(\.number) { text = draft.remove(number, from: text) }
        await settled()
    }

    /// The project changed: the staged files move with it (`attachment.movePending`), uploads in flight start again there.
    private func moveStaged(to new: ProjectID) {
        let draft = composerDraft!, uploads = draft.uploads
        guard let old = uploads.projectID, old != new else { return }
        let agent = uploads.agentID
        let hasFiles = !draft.attachments.items.isEmpty
        let move = uploads.relocate(to: new) { [weak self] in
            guard hasFiles else { return }
            guard let transport = self?.source.attachmentTransport else { throw ClientError.connectionClosed }
            try await transport.movePendingAttachments(agent: agent, from: old, to: new)
        }
        chain { [weak self] in
            do { try await move.value } catch {
                // The files stayed where they were: the chips can't be sent. Dropped (the last one's discard clears the dir).
                guard let self, draft === self.composerDraft else { return }
                var text = draft.text
                for number in draft.attachments.items.map(\.number) { text = draft.remove(number, from: text) }
                self.error = String(localized: "The attachments couldn't move to this project. Attach them again.", bundle: #bundle)
            }
        }
    }

    /// The prompt in the composer now.
    public var prompt: String { composer.text(in: composerTarget) }

    /// Nothing typed or attached: reopened, it follows the project the window shows.
    public var isBlank: Bool { NewSessionRules.promptToSend(prompt) == nil && composerDraft.attachments.items.isEmpty }

    // MARK: Changes

    /// Puts `prompt` in the composer (the unavailable-provider banner's last prompt, #235), over what it held.
    public func seed(_ prompt: String) {
        guard !prompt.isEmpty else { return }
        composer.setText(prompt, in: composerTarget)
        composer.flushDraftWrite()
    }

    /// Start Session on this draft's issue was asked (#1617): the project's issue prompt goes in the composer, unless the
    /// person wrote something there.
    public func startWorkItem(title: String?) {
        guard workItem != nil else { return }
        if let title { workItemTitle = title }
        if NewSessionRules.promptToSend(prompt) == nil || prompt == filledPrompt { fillIssuePrompt() }
    }

    /// Nothing of the person's in an issue's draft: another issue's may take its place.
    public var holdsOnlyFilledPrompt: Bool {
        workItem != nil && composerDraft.attachments.items.isEmpty && (NewSessionRules.promptToSend(prompt) == nil || prompt == filledPrompt)
    }

    private func fillIssuePrompt() {
        guard let workItem else { return }
        let template = IssuePromptSetting.template(project: project, host: source.hostSettings)
        let filled = IssuePrompt.fill(template, item: workItem, title: workItemTitle)
        filledPrompt = filled
        // Not `seed`: a template may fill to nothing, and the last project's prompt goes all the same.
        composer.setText(filled, in: composerTarget)
        composer.flushDraftWrite()
    }

    /// Another project: the workspace starts over (its branches differ) and so does provider + account (the project's).
    /// Picks are kept while the provider stays the same. An issue's prompt nobody edited is filled again (each project may
    /// have its own).
    public func setProject(_ id: ProjectID) {
        guard sessionID == nil, id != projectID, source.projects.contains(where: { $0.id == id }) else { return }
        let provider = target.provider
        projectID = id
        moveStaged(to: id)
        if let filledPrompt, prompt == filledPrompt { fillIssuePrompt() }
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
        guard sessionID == nil, branches == .loading else { return }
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

    /// Why `prompt` can't create a session (`forAgent`: an agent) yet; nil when it can.
    public static func problem(prompt: String, forAgent: Bool = false) -> String? {
        if NewSessionRules.promptToSend(prompt) == nil {
            return forAgent
                ? String(localized: "Type a prompt to start the agent.", bundle: #bundle)
                : String(localized: "Type a prompt to start the session.", bundle: #bundle)
        }
        return NewSessionRules.promptProblem(prompt)
    }

    /// Creates the session with `prompt` (prompt first, #209: the daemon names it). A refusal stays inline; a second ↵ while
    /// one is in flight does nothing. True once created: the draft is then empty for the next ⌘N. `inBackground`: the host
    /// leaves the window where it is.
    @discardableResult
    public func create(prompt: String, attachments: [PromptAttachment] = [], inBackground: Bool = false) async -> Bool {
        guard !isCreating else { return false }
        if let problem = Self.problem(prompt: prompt, forAgent: sessionID != nil) {
            error = problem
            return false
        }
        isCreating = true
        createdInBackground = inBackground
        error = nil
        let sent = NewSessionRules.promptToSend(prompt)
        let target = target
        onCommitted?()
        // A move of the staged files (a project switch) lands first: the create names the project they are in.
        await settled()
        let claimed = attachments.isEmpty ? nil : pendingAgent
        do {
            let created = try await request(sent, target: target, agent: claimed, attachments: attachments.isEmpty ? nil : attachments)
            isCreating = false
            reset()
            onCreated?(created, sent)
            return true
        } catch {
            let text = ErrorMessage.text(for: error)
            refusal = error as? ProtocolError
            self.error = text
            isCreating = false
            onRefused?(text)
            return false
        }
    }

    private func request(
        _ prompt: String?, target: ProviderAccountChoice, agent: AgentID?, attachments: [PromptAttachment]?
    ) async throws -> CreatedSession {
        let provider = NewSessionRules.providerToSend(target.provider, choiceOffered: source.providers.count >= 2)
        let settings = NewSessionRules.settingsToSend(picks)
        if let sessionID {
            let agent = agent ?? AgentID(host: sessionID.host), listed = onAgentListed
            return try await source.createAgent(
                AgentCreateParams(
                    sessionID: sessionID, agentID: agent, prompt: prompt ?? "", attachments: attachments, provider: provider,
                    accountID: accountToSend, settings: settings),
                onListed: { listed?(agent, $0) })
        }
        return try await source.createSession(
            projectID: projectID, name: "", prompt: prompt, workspace: workspace.request, accountID: accountToSend, autoName: nil,
            provider: provider, settings: settings, agentID: agent, attachments: attachments,
            sessionID: SessionID(host: projectID.host), workItem: workItem, onListed: createdInBackground ? nil : onListed)
    }

    /// After a create: the next ⌘N starts over on this project (the composer emptied as the send started).
    private func reset() {
        workspace = .projectDefault
        pickedTarget = nil
        picks = AgentSettings()
        error = nil
        // The staged files belong to the session now: a fresh id for the next one (the old composer draft empties itself).
        storedPrompt = ""
        filledPrompt = nil
        composerDraft = makeComposerDraft(text: "")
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
    var sendNotConnected: Bool { false }
    var pendingRequestID: String? { nil }

    func sendTyped(_ text: String, attachments: [PromptAttachment], declining: String?, delivery: PromptDelivery) async -> Bool {
        await draft?.create(prompt: text, attachments: attachments) ?? false
    }

    func interrupt() async {}
}
