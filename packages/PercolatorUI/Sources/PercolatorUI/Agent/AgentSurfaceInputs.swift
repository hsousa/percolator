import PercolatorClient
import PercolatorProtocol

/// Everything the agent surface shows that comes from the session and the host's store (#634). Equal across upserts
/// that change none of it (git, terminals, other tabs, activity times), so `AgentSurfaceHost` is skipped then.
public struct AgentSurfaceInputs: Equatable, Sendable {
    public let activity: AgentActivity
    public let wantsFocus: Bool
    public let hasSurfaceFocus: Bool
    public let limitAccountName: String?
    /// The session's agents continue on their own once the limit resets (#1399): the banner says so.
    public let limitAutoResumes: Bool
    public let accountChoices: [AccountPickerEntry]
    /// The status bar's input from the host's store: the agent, its project's defaults, the catalog and the session's
    /// account's usage. Nil while the agent isn't in the session (it is being removed).
    public let statusBar: StatusBarModel.Input?
    public let projectCommands: [String]?
    public let hostCommands: [String]
    /// The agent's provider (Claude for an agent no longer in the session).
    public let provider: ProviderID
    public let commandDetails: [String: SlashCommandDetail]
    /// The host's slash command run counts for the provider (#824): the popover ranks the most used first. Native
    /// commands count too, so this doesn't follow `providerInfo.slashCommands`.
    public let commandUsage: [String: SlashCommandUse]
    /// New Session's first prompt couldn't start: said above the composer until the next send.
    public let startError: String?
    /// What the agent's provider supports (`ProviderInfo.effective`, the one rule: Claude while unreported or unavailable
    /// keeps every built-in feature). The gates here, the surface's chip, cost and usage link and the Add menu all read it.
    public let providerInfo: ProviderInfo
    /// Why the agent can't take prompts (#235), from the host's raw provider list: never `providerInfo`, which reads an
    /// unavailable Claude as the built-in one.
    public let providerBlock: ProviderBlock?
    /// The provider banner's Switch offer (#457); nil while the agent isn't in the session (no recovery at all).
    public let switchOffer: ProviderSwitchOffer?
    /// The session's folder on its host (#851): a diff block's file under it offers Open in Diff Tab; nil while the
    /// project is unknown.
    public let workspaceRoot: String?
    public let isArchived: Bool
    /// A project's workspace (#1635): no Archive, Rename or Fork.
    public let isProjectWorkspace: Bool

    @MainActor
    public init(
        agentID: AgentID, activity: AgentActivity, session: Session, store: DaemonStore, wantsFocus: Bool, hasSurfaceFocus: Bool,
        startError: String?
    ) {
        let agent = session.agents.first { $0.id == agentID }
        let provider = agent?.provider ?? .claude
        let providerInfo = ProviderInfo.effective(store.providerInfo(for: provider))
        let providerBlock = ProviderAvailability.composerBlock(provider: provider, providers: store.providers)
        let project = store.projects.first { $0.id == session.projectID }
        self.activity = activity
        isArchived = session.status == .archived
        isProjectWorkspace = session.isProjectWorkspace
        self.wantsFocus = wantsFocus
        self.hasSurfaceFocus = hasSurfaceFocus
        limitAccountName = LimitBannerModel.accountName(for: activity.limit, in: store.accounts)
        // The daemon never resumes a missing or archived session (`SessionManager.resumeAfterLimit`).
        limitAutoResumes = session.status != .missing && session.status != .archived
            && LimitResumeSetting.applies(project: project, host: store.hostSettings)
        accountChoices = LimitBannerModel.switchChoices(
            accounts: ProviderAccounts.accounts(for: provider, in: store.accounts),
            current: agent?.accountID)
        statusBar = agent.map { agent in
            let usageKey = Account.usageKey(pin: agent.accountID, provider: agent.resolvedProvider)
            var input = StatusBarModel.Input(
                agent: agent,
                projectDefaults: SettingsModel.agentDefaults(
                    project?.settings, provider: store.settingsProvider(for: agent.resolvedProvider)),
                catalog: store.modelCatalog(for: agent.provider),
                usage: store.usage[usageKey],
                accountName: AccountDisplay.label(for: agent.accountID, in: store.accounts),
                limitActive: agent.limit?.isActive(at: .now) ?? false,
                provider: store.providerInfo(for: agent.resolvedProvider),
                usageAccount: usageKey,
                limitResetsAt: agent.limit?.resetsAt)
            input.newSessionDefaults = AgentDefaultsPresentation.newSession(
                project: project?.settings, provider: agent.resolvedProvider,
                providerInfo: store.settingsProvider(for: agent.resolvedProvider), hostSettings: store.hostSettings,
                catalog: store.modelCatalog(for: agent.resolvedProvider))
            return input
        }
        projectCommands = providerInfo.slashCommands ? project?.slashCommands?[provider] : nil
        hostCommands = providerInfo.slashCommands ? store.slashCommands(for: provider) : []
        self.provider = provider
        commandDetails = providerInfo.slashCommands ? store.slashCommandDetails(for: provider) : [:]
        commandUsage = store.slashCommandUsageByProvider[provider] ?? [:]
        self.startError = startError
        self.providerInfo = providerInfo
        self.providerBlock = providerBlock
        switchOffer = agent.map {
            ProviderSwitchOffer.offer(for: $0, providers: store.providers)
        }
        workspaceRoot = Self.workspaceRoot(of: session, projects: store.projects)
    }

    /// The folder a session works in on its host: its project's, or its worktree's; nil while the project is unknown.
    public static func workspaceRoot(of session: Session, projects: [Project]) -> String? {
        switch session.workspace {
        case .root: projects.first { $0.id == session.projectID }?.path
        case .worktree(let path, _, _, _): path
        }
    }
}
