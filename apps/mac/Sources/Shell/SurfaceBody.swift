import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// The content of the selected tab. The agent, diff and terminal bodies are the real surfaces.
struct SurfaceBody: View {
    let surface: Surface?
    let session: Session
    let scene: SceneModel
    let host: HostScope

    var body: some View {
        switch surface {
        case nil:
            ContentUnavailableView(
                "No Open Tabs", systemImage: "rectangle.dashed",
                description: Text("Press ⌘D for the diff or ⌘T for a terminal.")
            )
        case .agent(let id)?:
            AgentTab(
                agentID: id, activity: AgentActivity(agent: id, in: session), session: session, scene: scene, host: host
            )
                .id(id)
        case .diff?:
            DiffTab(session: session, scene: scene, host: host).id(session.id)
        case .terminal(let id)?:
            terminal(id)
        case .home?:
            HomeSurface(session: session, scene: scene, host: host).id(session.id)
        case .settings?:
            SettingsSurface(session: session, scene: scene, host: host).id(session.id)
        case .tasks(let id)?:
            TasksTab(agentID: id, scene: scene, host: host).id(id)
        case .files?:
            FilesTab(session: session, scene: scene, host: host).id(session.id)
        case .browser(let id)?:
            switch BrowserBackend.kind(isLocal: host.ref == .local) {
            case .localHost: BrowserHostTabView(tabID: id, session: session, scene: scene, host: host).id(id)
            case .remoteMedia: BrowserRemoteTabView(tabID: id, session: session, scene: scene, host: host).id(id)
            }
        case .simulator(let id)?:
            SimulatorTab(tabID: id, session: session, scene: scene, host: host).id(id)
        case .preview(let id)?:
            PreviewTab(tabID: id, session: session, scene: scene, host: host).id(id)
        case .unknown(let kind, _, _)?:
            ContentUnavailableView(
                "Unsupported Tab", systemImage: "questionmark.square.dashed",
                description: Text("This version of Percolator can't show a \(kind) tab.")
            )
        }
    }

    @ViewBuilder
    private func terminal(_ id: TerminalID) -> some View {
        if let info = session.terminals.first(where: { $0.id == id }) {
            TerminalTab(info: info, session: session, scene: scene, host: host).id(id)
        } else {
            ContentUnavailableView("Terminal Closed", systemImage: "xmark.circle")
        }
    }
}

/// Holds the agent's shared `AgentSession` (`AgentSessionRegistry`) while the tab is on screen: every window showing
/// the agent uses the same session, and the last one to go stops it.
private struct AgentTab: View {
    let agentID: AgentID
    let activity: AgentActivity
    let session: Session
    let scene: SceneModel
    let host: HostScope
    @Environment(AppModel.self) private var app
    @Environment(\.openSettings) private var openSettings
    @State private var lease: SessionLease<AgentSession>?
    /// Opens the transcript's links for this session's window (`HostScope.linkPreviewer(scene:session:)`); made on appear.
    @State private var linkPreviewer: LinkPreviewer?
    /// File links, inline images and the picture viewer (`HostScope.transcriptFiles(scene:session:)`); made on appear.
    @State private var transcriptFiles: TranscriptFiles?
    /// Decided once, when the tab appears: a later focus change must not re-trigger the restore.
    @State private var wantsFocus: Bool?

    var body: some View {
        // A stable container: the lifecycle modifiers must sit on a view that exists while `session` is still nil.
        ZStack {
            Color.clear
            if let agentSession = lease?.session {
                let providerBlock = self.providerBlock
                // `/terminal` and Open in Terminal launch the provider's binary: none while it can't run (#235).
                let offersTerminal = providerInfo.terminalHandoff && providerBlock == nil
                AgentSurfaceView(
                    session: agentSession, activity: activity, onReturn: { scene.returnConfirmation = agentID },
                    wantsFocus: wantsFocus ?? false,
                    hasSurfaceFocus: scene.hasFocus(.agent(agentID), in: session),
                    onFocusGained: { [scene, session] in scene.setFocus(.agent(agentID), in: session) },
                    draft: scene.unobservedState.draft(for: agentID),  // the composer's initial text only (#632)
                    onDraftChange: { [scene] in scene.setDraft($0, for: agentID) },
                    limitAccountName: LimitBannerModel.accountName(for: activity.limit, in: host.store.accounts),
                    accountChoices: LimitBannerModel.switchChoices(
                        accounts: ProviderAccounts.accounts(for: ProviderAccounts.provider(of: session), in: host.store.accounts),
                        current: session.accountID),
                    // Same path as the sidebar's Account menu: a started session asks before the switch ends its conversation.
                    onSwitchAccount: { [scene, store = host.store, sessionID = session.id] id in
                        SessionAccountMenu.setAccount(id, for: sessionID, store: store, scene: scene)
                    },
                    // Get more usage's page (claude.ai): always the system browser, where the person is signed in; not the link setting.
                    onOpenURL: { [isUITesting = host.isUITesting] url in
                        guard AccountLoginFlow.opensInBrowser(url, isUITesting: isUITesting) else { return }
                        NSWorkspace.shared.open(url)
                    },
                    onOpenTasks: !providerInfo.backgroundTasks ? nil : { [scene, store = host.store, sessionID = session.id] key in
                        // The session as it is when clicked, not as it was when this body ran.
                        Task {
                            guard let current = store.session(sessionID) else { return }
                            await WorkspaceActions(store: store, scene: scene).openTasks(agent: agentID, selecting: key, in: current)
                        }
                    },
                    statusBar: statusBarInput,
                    // Read by the status bar itself: a machine-wide queue push must not re-run this tab.
                    slot: { [slots = host.slots, sessionID = session.id] in slots.status(for: sessionID) },
                    onPick: { [scene, store = host.store, agentID] settings in
                        await StatusBarPicks.apply(settings, agentID: agentID, store: store, scene: scene)
                    },
                    onOpenTerminal: !offersTerminal ? nil : { [scene, store = host.store, sessionID = session.id, agentID] in
                        // The session as it is when run, not as it was when this body ran. A running turn asks first
                        // (`scene.handoffConfirmation`); other refusals end in the window's alert.
                        Task {
                            guard let current = store.session(sessionID) else { return }
                            await WorkspaceActions(store: store, scene: scene).openAgentInTerminal(agentID, in: current)
                        }
                    },
                    onClear: { [store = host.store, agentID] in
                        // A refusal (`turnActive`, `inTerminal`, …) throws into the composer, which shows it inline.
                        try await store.clearAgent(agentID)
                    },
                    projectCommands: providerInfo.slashCommands ? host.store.projects.first { $0.id == session.projectID }?.slashCommands?[provider] : nil,
                    hostCommands: providerInfo.slashCommands ? host.store.slashCommands(for: provider) : [],
                    providerID: provider.rawValue,
                    commandDetails: providerInfo.slashCommands ? host.store.slashCommandDetails(for: provider) : [:],
                    // New Session's first prompt couldn't start: said above the composer until the next send.
                    startError: startErrorSlot.message,
                    onSent: startErrorSlot.onSent,
                    provider: providerInfo,
                    // One per tab, kept while it is shown: the transcript compares it by identity.
                    linkPreviewer: linkPreviewer,
                    files: transcriptFiles,
                    // Fork from Here (#147): the sheet asks for the workspace and name. The surface offers it only for a
                    // provider that can fork, outside terminal mode.
                    onFork: { [scene, store = host.store, sessionID = session.id, agentID] target in
                        // The session as it is when clicked (its current name pre-fills the sheet).
                        guard let current = store.session(sessionID),
                              let request = ForkRequest(session: current, agentID: agentID, target: target) else { return }
                        scene.forkingSession = request
                    },
                    attachments: attachmentsInput,
                    providerBlock: providerBlock,
                    // New Session… (#235): the same project, prefilled with the last prompt; the sheet's picker lists
                    // unavailable providers disabled (`ProviderAccountChoices`, #457).
                    onNewSessionInstead: { [scene, projectID = session.projectID] prompt in
                        scene.requestNewSession(in: projectID, prompt: prompt)
                    },
                    // Archive… goes through the window's confirmation, as the sidebar's does; never for the project's home.
                    onArchiveInstead: isHome ? nil : { [scene, store = host.store, sessionID = session.id] in
                        guard let current = store.session(sessionID) else { return }
                        scene.confirmingArchive = current
                    },
                    providerRecovery: providerRecovery
                )
                .id(agentID)
            }
        }
        .onAppear {
            guard lease == nil else { return }
            if wantsFocus == nil { wantsFocus = scene.hasFocus(.agent(agentID), in: session) }
            if linkPreviewer == nil { linkPreviewer = host.linkPreviewer(scene: scene, session: session.id) }
            if transcriptFiles == nil { transcriptFiles = host.transcriptFiles(scene: scene, session: session.id) }
            lease = SessionLease.acquire(agentID, from: host.agentSessions)
        }
        .onDisappear {
            guard let held = lease else { return }
            lease = nil
            held.release()
        }
    }

    /// The composer's attachments (#130): the window's draft for the agent (kept in `SceneModel`, outliving this tab: a
    /// kept press sends with the tab gone), this host's previews, and Quick Look files (the local original while known,
    /// else the stored bytes in `AttachmentPreviewFiles`).
    private var attachmentsInput: ComposerAttachmentsInput {
        let previews = host.attachmentPreviews
        let draft = scene.composerDraft(for: agentID) { ComposerDraftHost.make(agent: agentID, scene: scene, host: host) }
        // The stored bytes of an attachment as a Quick Look file; the composer and the transcript share it.
        // Quarantined when the host is remote (#536); a copy that can't be is no preview.
        let storedFile: @MainActor (AttachmentInfo) async -> URL? = { [agentID, host] info in
            guard case .data(let data) = await previews.outcome(agent: agentID, id: info.id) else { return nil }
            return try? await AttachmentPreviewFiles.shared.file(for: data, from: host)
        }
        return ComposerAttachmentsInput(
            draft: draft, previews: previews,
            previewFile: { item, source in
                if case .file(let url)? = source { return url }
                guard let info = item.info else { return nil }
                return await storedFile(info)
            },
            testAttachFile: app.options.uiTestAttachFile,
            transcriptPreviewFile: storedFile
        )
    }

    /// New Session's first-prompt error for this agent and the hook that clears it on the next send.
    private var startErrorSlot: SceneModel.StartErrorSlot { scene.startErrorSlot(for: agentID) }

    /// The agent's provider (Claude for an agent no longer in the session).
    private var provider: ProviderID { session.agents.first { $0.id == agentID }?.provider ?? .claude }

    /// Why the agent can't take prompts (#235), from the host's raw provider list: never `providerInfo`, which reads an
    /// unavailable Claude as the built-in one.
    private var providerBlock: ProviderBlock? {
        ProviderAvailability.composerBlock(provider: provider, providers: host.store.providers)
    }

    /// The banner's Check Again, Open Settings (this host's Agents pane, at the agent's provider) and Switch (#457).
    private var providerRecovery: ProviderRecovery {
        guard let agent = session.agents.first(where: { $0.id == agentID }) else { return ProviderRecovery() }
        let store = host.store
        return ProviderRecovery(
            checkAgain: { [store] in
                do { try await store.checkProviders(); return nil } catch { return ErrorMessage.text(for: error) }
            },
            openSettings: { [app, openSettings, hostRef = host.ref, provider] in
                app.openAgentsSettings(host: hostRef, provider: provider, open: openSettings)
            },
            offer: ProviderSwitchOffer.offer(for: agent, in: session, isHome: isHome, providers: store.providers),
            onSwitch: { [store, agentID] target, clearing in
                do { try await store.setAgentProvider(agentID, to: target, clearConversation: clearing); return nil } catch {
                    return ErrorMessage.text(for: error)
                }
            }
        )
    }

    /// The project's home is never archived from its own tab (as in the sidebar).
    private var isHome: Bool { SettingsModel.isHome(session, in: host.store.projects) }

    /// What the agent's provider supports (`ProviderInfo.effective`, the one rule: Claude while unreported or unavailable
    /// keeps every built-in feature). The gates here, the surface's chip, cost and usage link and the Add menu all read it.
    private var providerInfo: ProviderInfo { .effective(host.store.providerInfo(for: provider)) }

    /// The status bar's input from the host's store: the agent, its project's defaults, the catalog and the session's
    /// account's usage. Nil while the agent isn't in the session (it is being removed).
    private var statusBarInput: StatusBarModel.Input? {
        guard let agent = session.agents.first(where: { $0.id == agentID }) else { return nil }
        let store = host.store
        return StatusBarModel.Input(
            agent: agent,
            projectDefaults: SettingsModel.agentDefaults(
                store.projects.first { $0.id == session.projectID }?.settings, provider: store.settingsProvider(for: agent.resolvedProvider)),
            catalog: store.modelCatalog(for: agent.provider),
            usage: store.usage[Account.usageKey(pin: session.accountID, provider: agent.resolvedProvider)],
            accountName: AccountDisplay.label(for: session.accountID, in: store.accounts),
            limitActive: agent.limit?.isActive(at: .now) ?? false,
            provider: store.providerInfo(for: agent.resolvedProvider))
    }
}

/// Sends a status bar pick to the host; a refusal shows in the window's alert.
@MainActor
enum StatusBarPicks {
    static func apply(
        _ settings: AgentSettings, agentID: AgentID, store: DaemonStore, scene: SceneModel
    ) async {
        do {
            try await store.setAgentSettings(agentID, settings)
        } catch {
            scene.errorMessage = ErrorMessage.text(for: error)
        }
    }
}
