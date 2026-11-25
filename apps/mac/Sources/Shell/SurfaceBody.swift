import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// The content of the selected tab. The agent, diff and terminal bodies are the real surfaces. The one layer of the
/// workspace that follows the whole session (#634): it re-runs on every upsert of it, the workspace and strips above
/// don't; the agent tab below rebuilds its surface only when that surface's inputs changed.
struct SurfaceBody: View {
    let surface: Surface?
    let sessionID: SessionID
    let scene: SceneModel
    let host: HostScope
    @Environment(\.bodyProbe) private var bodyProbe

    var body: some View {
        // swiftlint:disable:next redundant_discardable_let - a view builder takes no Void statement
        let _ = bodyProbe?.hit(.surfaceBody)
        // swiftlint:disable:next redundant_discardable_let - a view builder takes no Void statement
        let _ = Perf.client.emitEvent(Perf.Name.viewBody, "surface.body")
        // Gone: the window's detail replaces the workspace on its next pass.
        if let session = host.store.session(sessionID) {
            content(session)
        }
    }

    @ViewBuilder
    private func content(_ session: Session) -> some View {
        switch surface {
        case nil:
            ContentUnavailableView(
                "No Open Tabs", systemImage: "rectangle.dashed",
                description: Text("Press ⌘D for the diff or ⌘T for a terminal.")
            )
            // Fills its region (#819): sized to its content, the region's stack centered in the panel and left blank
            // space above the tab strip.
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .agent(let id)?:
            // No `.id`: one surface and transcript table for every agent this region shows (ADR 0016).
            AgentTab(
                agentID: id, activity: AgentActivity(agent: id, in: session), session: session, scene: scene, host: host
            )
        case .diff?:
            DiffTab(session: session, scene: scene, host: host).id(session.id)
        case .terminal(let id)?:
            terminal(id, in: session)
        case .settings?:
            SettingsSurface(session: session, scene: scene).id(session.id)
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
    private func terminal(_ id: TerminalID, in session: Session) -> some View {
        if let info = session.terminals.first(where: { $0.id == id }) {
            TerminalTab(info: info, session: session, scene: scene, host: host).id(id)
        } else {
            ContentUnavailableView("Terminal Closed", systemImage: "xmark.circle")
        }
    }
}

/// Holds the shown agent's shared `AgentSession` (`AgentSessionRegistry`) while the tab is on screen: every window
/// showing the agent uses the same session, and the last one to go stops it. One tab for every agent its region shows
/// (ADR 0016): `AgentTabTarget` retargets the lease and the per-session objects in the pass that shows another agent.
/// Re-runs on every upsert of the session (it is handed the whole `Session`) but only computes `AgentSurfaceInputs`:
/// the surface's body re-runs when those changed (#634).
private struct AgentTab: View {
    let agentID: AgentID
    let activity: AgentActivity
    let session: Session
    let scene: SceneModel
    let host: HostScope
    /// Unobserved: retargeting from the body invalidates nothing.
    @State private var target = AgentTabTarget()

    var body: some View {
        // swiftlint:disable:next redundant_discardable_let - a view builder takes no Void statement
        let _ = Perf.client.emitEvent(Perf.Name.viewBody, "agent.tab")
        let shown = target.resolve(agent: agentID, session: session, scene: scene, host: host)
        AgentSurfaceHost(
            agentSession: shown.session,
            inputs: AgentSurfaceInputs(
                agentID: agentID, activity: activity, session: session, store: host.store,
                wantsFocus: shown.wantsFocus, hasSurfaceFocus: scene.hasFocus(.agent(agentID), in: session),
                startError: scene.startError(for: agentID)
            ),
            actions: AgentSurfaceActions(
                agentID: agentID, sessionID: session.id, projectID: session.projectID, scene: scene, host: host
            ),
            draft: scene.unobservedState.draft(for: agentID),  // the composer's initial text only (#632)
            linkPreviewer: shown.linkPreviewer, transcriptFiles: shown.transcriptFiles
        )
        .equatable()
        // Shown again without a body pass (a tab moved back): the lease released on disappear is taken again.
        .onAppear { [target, registry = host.agentSessions] in target.lease.reacquire(from: registry) }
        .onDisappear { [target] in
            Perf.client.emitEvent(Perf.Name.viewTeardown, "agent.tab")
            target.lease.release()
        }
    }
}

/// What a kept `AgentTab` holds for the agent it shows (ADR 0016, #794), resolved from its body in the pass that first
/// shows an agent, never a frame later (`onChange`): the agent's lease (the previous agent's released next turn, kept
/// warm by the registry), a `LinkPreviewer` and `TranscriptFiles` for its session (the transcript compares them by
/// identity: new per agent shown or host), and the focus restore, decided once per agent shown. A plain class: nothing
/// here is observed.
@MainActor
final class AgentTabTarget {
    struct Shown {
        let session: AgentSession
        let linkPreviewer: LinkPreviewer
        let transcriptFiles: TranscriptFiles
        let wantsFocus: Bool
    }

    /// The objects of one agent shown: its session's previewer and files, made for that agent (their hover and viewer
    /// state is its own) on that host scope (held weakly: a freed scope's address may come back).
    private struct Objects {
        let agent: AgentID
        let session: SessionID
        weak var host: HostScope?
        let previewer: LinkPreviewer
        let files: TranscriptFiles
    }

    let lease: RetargetingLease<AgentID, AgentSession>
    private var objects: Objects?
    private var focus: (agent: AgentID, wants: Bool)?

    init(schedule: @escaping RetargetingLease<AgentID, AgentSession>.Schedule = { work in Task { @MainActor in work() } }) {
        lease = RetargetingLease(schedule: schedule)
    }

    func resolve(agent: AgentID, session: Session, scene: SceneModel, host: HostScope) -> Shown {
        let agentSession = lease.session(for: agent, from: host.agentSessions)
        let objects: Objects
        if let kept = self.objects, kept.agent == agent, kept.session == session.id, kept.host === host {
            objects = kept
        } else {
            objects = Objects(
                agent: agent, session: session.id, host: host, previewer: host.linkPreviewer(scene: scene, session: session.id),
                files: host.transcriptFiles(scene: scene, session: session.id))
            self.objects = objects
        }
        // Decided when the agent is first shown: a later focus change must not re-trigger the restore.
        let wantsFocus: Bool
        if let focus, focus.agent == agent {
            wantsFocus = focus.wants
        } else {
            wantsFocus = scene.hasFocus(.agent(agent), in: session)
            focus = (agent, wantsFocus)
        }
        return Shown(session: agentSession, linkPreviewer: objects.previewer, transcriptFiles: objects.files, wantsFocus: wantsFocus)
    }
}

/// Everything the agent surface shows that comes from the session and the host's store (#634). Equal across upserts
/// that change none of it (git, terminals, other tabs, activity times), so `AgentSurfaceHost` is skipped then.
struct AgentSurfaceInputs: Equatable, Sendable {
    let activity: AgentActivity
    let wantsFocus: Bool
    let hasSurfaceFocus: Bool
    let limitAccountName: String?
    let accountChoices: [AccountPickerEntry]
    /// The status bar's input from the host's store: the agent, its project's defaults, the catalog and the session's
    /// account's usage. Nil while the agent isn't in the session (it is being removed).
    let statusBar: StatusBarModel.Input?
    let projectCommands: [String]?
    let hostCommands: [String]
    /// The agent's provider (Claude for an agent no longer in the session).
    let provider: ProviderID
    let commandDetails: [String: SlashCommandDetail]
    /// The host's slash command run counts for the provider (#824): the popover ranks the most used first. Native
    /// commands count too, so this doesn't follow `providerInfo.slashCommands`.
    let commandUsage: [String: SlashCommandUse]
    /// New Session's first prompt couldn't start: said above the composer until the next send.
    let startError: String?
    /// What the agent's provider supports (`ProviderInfo.effective`, the one rule: Claude while unreported or unavailable
    /// keeps every built-in feature). The gates here, the surface's chip, cost and usage link and the Add menu all read it.
    let providerInfo: ProviderInfo
    /// Why the agent can't take prompts (#235), from the host's raw provider list: never `providerInfo`, which reads an
    /// unavailable Claude as the built-in one.
    let providerBlock: ProviderBlock?
    /// `/terminal` and Open in Terminal launch the provider's binary: none while it can't run (#235).
    let offersTerminal: Bool
    /// The provider banner's Switch offer (#457); nil while the agent isn't in the session (no recovery at all).
    let switchOffer: ProviderSwitchOffer?
    /// The session's folder on its host (#851): a diff block's file under it offers Open in Diff Pane; nil while the
    /// project is unknown.
    let workspaceRoot: String?

    @MainActor
    init(
        agentID: AgentID, activity: AgentActivity, session: Session, store: DaemonStore, wantsFocus: Bool, hasSurfaceFocus: Bool,
        startError: String?
    ) {
        let agent = session.agents.first { $0.id == agentID }
        let provider = agent?.provider ?? .claude
        let providerInfo = ProviderInfo.effective(store.providerInfo(for: provider))
        let providerBlock = ProviderAvailability.composerBlock(provider: provider, providers: store.providers)
        let project = store.projects.first { $0.id == session.projectID }
        self.activity = activity
        self.wantsFocus = wantsFocus
        self.hasSurfaceFocus = hasSurfaceFocus
        limitAccountName = LimitBannerModel.accountName(for: activity.limit, in: store.accounts)
        accountChoices = LimitBannerModel.switchChoices(
            accounts: ProviderAccounts.accounts(for: ProviderAccounts.provider(of: session), in: store.accounts),
            current: session.accountID)
        statusBar = agent.map { agent in
            let usageKey = Account.usageKey(pin: session.accountID, provider: agent.resolvedProvider)
            return StatusBarModel.Input(
                agent: agent,
                projectDefaults: SettingsModel.agentDefaults(
                    project?.settings, provider: store.settingsProvider(for: agent.resolvedProvider)),
                catalog: store.modelCatalog(for: agent.provider),
                usage: store.usage[usageKey],
                accountName: AccountDisplay.label(for: session.accountID, in: store.accounts),
                limitActive: agent.limit?.isActive(at: .now) ?? false,
                provider: store.providerInfo(for: agent.resolvedProvider),
                usageAccount: usageKey,
                limitResetsAt: agent.limit?.resetsAt)
        }
        projectCommands = providerInfo.slashCommands ? project?.slashCommands?[provider] : nil
        hostCommands = providerInfo.slashCommands ? store.slashCommands(for: provider) : []
        self.provider = provider
        commandDetails = providerInfo.slashCommands ? store.slashCommandDetails(for: provider) : [:]
        commandUsage = store.slashCommandUsageByProvider[provider] ?? [:]
        self.startError = startError
        self.providerInfo = providerInfo
        self.providerBlock = providerBlock
        offersTerminal = providerInfo.terminalHandoff && providerBlock == nil
        switchOffer = agent.map {
            ProviderSwitchOffer.offer(for: $0, in: session, providers: store.providers)
        }
        workspaceRoot = FilesTab.workspaceRoot(of: session, projects: store.projects)
    }
}

/// The agent surface's one stable action object (#634): ids and the window's and host's objects, compared by identity,
/// so it is equal on every pass of `AgentTab`. Each action reads the session as the store has it when it runs.
struct AgentSurfaceActions: Equatable {
    let agentID: AgentID
    let sessionID: SessionID
    let projectID: ProjectID
    let scene: SceneModel
    let host: HostScope

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.agentID == rhs.agentID && lhs.sessionID == rhs.sessionID && lhs.projectID == rhs.projectID
            && lhs.scene === rhs.scene && lhs.host === rhs.host
    }
}

/// Builds `AgentSurfaceView` from `AgentSurfaceInputs` and the stable `AgentSurfaceActions`. Equatable over those (and
/// the shared objects' identity), so an `AgentTab` pass that changed nothing it shows leaves the surface alone (#634).
private struct AgentSurfaceHost: View, Equatable {
    let agentSession: AgentSession
    let inputs: AgentSurfaceInputs
    let actions: AgentSurfaceActions
    /// The composer's initial text only (#632): not compared, a later value never reaches a composer already shown.
    let draft: String
    let linkPreviewer: LinkPreviewer
    let transcriptFiles: TranscriptFiles
    @Environment(AppModel.self) private var app
    @Environment(\.openSettings) private var openSettings
    @Environment(\.bodyProbe) private var bodyProbe

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.agentSession === rhs.agentSession && lhs.inputs == rhs.inputs && lhs.actions == rhs.actions
            && lhs.linkPreviewer === rhs.linkPreviewer && lhs.transcriptFiles === rhs.transcriptFiles
    }

    var body: some View {
        // swiftlint:disable:next redundant_discardable_let - a view builder takes no Void statement
        let _ = bodyProbe?.hit(.agentSurface)
        // swiftlint:disable:next redundant_discardable_let - a view builder takes no Void statement
        let _ = Perf.client.emitEvent(Perf.Name.viewBody, "agent.host")
        let inputs = self.inputs
        let (scene, store, agentID, sessionID) = (actions.scene, actions.host.store, actions.agentID, actions.sessionID)
        AgentSurfaceView(
            session: agentSession, activity: inputs.activity, onReturn: { scene.returnConfirmation = agentID },
            wantsFocus: inputs.wantsFocus,
            hasSurfaceFocus: inputs.hasSurfaceFocus,
            onFocusGained: {
                guard let current = store.session(sessionID) else { return }
                scene.setFocus(.agent(agentID), in: current)
            },
            draft: draft,
            onDraftChange: { scene.setDraft($0, for: agentID) },
            limitAccountName: inputs.limitAccountName,
            accountChoices: inputs.accountChoices,
            // Same path as the sidebar's Account menu: a started session asks before the switch ends its conversation.
            onSwitchAccount: { id in SessionAccountMenu.setAccount(id, for: sessionID, store: store, scene: scene) },
            // Get more usage's page (claude.ai): always the system browser, where the person is signed in; not the link setting.
            onOpenURL: { [isUITesting = actions.host.isUITesting] url in
                guard AccountLoginFlow.opensInBrowser(url, isUITesting: isUITesting) else { return }
                NSWorkspace.shared.open(url)
            },
            onOpenTasks: !inputs.providerInfo.backgroundTasks ? nil : { key in
                // The session as it is when clicked, not as it was when this body ran.
                Task {
                    guard let current = store.session(sessionID) else { return }
                    await WorkspaceActions(store: store, scene: scene).openTasks(agent: agentID, selecting: key, in: current)
                }
            },
            statusBar: inputs.statusBar,
            // Read by the status bar itself: a machine-wide queue push must not re-run this tab.
            slot: { [slots = actions.host.slots] in slots.status(for: sessionID) },
            // Read by the status bar too (#630): `agent.context` ticks with every reply.
            context: { [weak store] in store?.context(ofAgent: agentID) },
            onPick: { settings in await StatusBarPicks.apply(settings, agentID: agentID, store: store, scene: scene) },
            onOpenTerminal: !inputs.offersTerminal ? nil : {
                // The session as it is when run, not as it was when this body ran. A running turn asks first
                // (`scene.handoffConfirmation`); other refusals end in the window's alert.
                Task {
                    guard let current = store.session(sessionID) else { return }
                    await WorkspaceActions(store: store, scene: scene).openAgentInTerminal(agentID, in: current)
                }
            },
            onClear: {
                // A refusal (`turnActive`, `inTerminal`, …) throws into the composer, which shows it inline.
                try await store.clearAgent(agentID)
            },
            sessionHooks: sessionHooks(store: store, scene: scene, sessionID: sessionID, agentID: agentID),
            projectCommands: inputs.projectCommands,
            hostCommands: inputs.hostCommands,
            providerID: inputs.provider.rawValue,
            commandDetails: inputs.commandDetails,
            commandUsage: inputs.commandUsage,
            // Counted by the host (#824); a refusal or lost link only costs that one count.
            onSlashCommandUsed: { [provider = inputs.provider] name in
                Task { try? await store.recordSlashCommandUse(name, provider: provider) }
            },
            startError: inputs.startError,
            // A draft's sends clear it from the draft (`ComposerDraftHost.hooks` `didSend`, #800); this covers the rest.
            onSent: { scene.clearStartError(agentID) },
            provider: inputs.providerInfo,
            // One per tab, kept while it is shown: the transcript compares it by identity.
            linkPreviewer: linkPreviewer,
            files: transcriptFiles,
            // Fork from Here (#147): the palette's Fork Session step asks for the workspace and name. The surface offers it
            // only for a provider that can fork, outside terminal mode.
            onFork: { target in
                // The session as it is when clicked (its current name pre-fills the step).
                guard let current = store.session(sessionID),
                      let request = ForkRequest(session: current, agentID: agentID, target: target) else { return }
                scene.requestFork(request)
            },
            attachments: attachmentsInput,
            providerBlock: inputs.providerBlock,
            // New Session… (#235): the same project, prefilled with the last prompt; the sheet's picker lists
            // unavailable providers disabled (`ProviderAccountChoices`, #457).
            onNewSessionInstead: { [projectID = actions.projectID] prompt in
                scene.requestNewSession(in: projectID, prompt: prompt)
            },
            // Archive asks only when something still runs, as the sidebar's does (#836).
            onArchiveInstead: {
                guard let current = store.session(sessionID) else { return }
                let actions = WorkspaceActions(store: store, scene: scene)
                Task { await actions.requestArchive(current) }
            },
            providerRecovery: providerRecovery,
            // The window's per-agent state (ADR 0016): fetched here, never an `AgentTab` input (#634).
            state: scene.surfaceState(for: agentID),
            // Agents of this session asking to start a child session (#699): answered in the card, person-only.
            spawnApprovals: store.pendingSpawnApprovals.filter { $0.sessionID == sessionID },
            onAnswerSpawn: { [weak store] id, answer in try await store?.answerSpawnApproval(id, answer) },
            // Messages this session's agents sent that the hop guard holds (#701): released or dropped in the card, person-only.
            heldMessages: store.heldMessages.filter { $0.from == sessionID },
            onAnswerHeld: { [weak store] id, release in try await store?.answerHeldMessage(id, release: release) },
            // The host's spawn budget (ADR 0023), named on a spawn card (#941).
            spawnBudget: SpawnBudgetSetting(host: store.hostSettings).total,
            // A refused model (#814): the write goes to the layer it came from (`ModelProblemFix`), read when clicked.
            onFixModel: { action in
                guard let current = store.session(sessionID), let agent = current.agents.first(where: { $0.id == agentID }),
                      let problem = agent.modelProblem,
                      let fixes = ModelProblemFix.write(
                          action, for: problem, agent: agent, project: current.projectID,
                          projectProvider: store.project(current.projectID)?.defaultProvider) else { return }
                Task {
                    do { try await store.apply(fixes) } catch { scene.errorMessage = ErrorMessage.text(for: error) }
                }
            }
        )
        // The agent's transcript layouts (ADR 0014), kept with its warm session: a switch back lays nothing out.
        .environment(\.transcriptLayouts, TranscriptLayoutSource(scope: actions.host, agent: agentID))
        // The usage popover re-reads its account's usage when it opens (#826); best effort (an older daemon refuses).
        .environment(\.usageRefresh, UsageRefreshAction { [weak store] key in Task { try? await store?.refreshUsage(key) } })
        // A diff block's Open in Diff Pane (#851): the Diff tab on the file, the session as it is when clicked.
        .environment(\.diffOpener, inputs.workspaceRoot.map { root in
            DiffOpener(root: root) { [weak store] path in
                guard let current = store?.session(sessionID), let store,
                      let relative = DiffBlock(path: path, lines: []).displayPath(root: root) else { return }
                Task { await WorkspaceActions(store: store, scene: scene).openDiff(in: current, selecting: relative) }
            }
        })
    }

    /// `/archive`, `/rename`, `/diff` and `/fork` (#923): each reads the session as it is when run, like the other surface
    /// closures. Archive asks only when something still runs (#836); a bare `/rename` opens the palette's form; `/fork`
    /// opens the fork step at the agent's latest forkable reply (the palette's Fork Session…).
    private func sessionHooks(store: DaemonStore, scene: SceneModel, sessionID: SessionID, agentID: AgentID) -> SessionSlashHooks {
        let scope = actions.host
        return SessionSlashHooks(
            archive: {
                guard let current = store.session(sessionID) else { return }
                Task { await WorkspaceActions(store: store, scene: scene).requestArchive(current) }
            },
            rename: { title in
                guard let title else { scene.requestRename(sessionID); return }
                _ = try await store.renameSession(sessionID, name: title, branch: nil)
            },
            openDiff: {
                guard let current = store.session(sessionID) else { return }
                Task { await WorkspaceActions(store: store, scene: scene).openDiff(in: current) }
            },
            fork: {
                guard let current = store.session(sessionID), let agent = current.agents.first(where: { $0.id == agentID }),
                      let loaded = scope.agentSessions.existing(agentID),
                      let request = ForkPoint.request(
                        session: current, agent: agent, conversation: loaded.conversation,
                        provider: store.providerInfo(for: agent.resolvedProvider))
                else { throw SessionSlashError.nothingToFork }
                scene.requestFork(request)
            })
    }

    /// The composer's attachments (#130): the window's draft for the agent (kept in `SceneModel`, outliving this tab: a
    /// kept press sends with the tab gone), this host's previews, and Quick Look files (the local original while known,
    /// else the stored bytes in `AttachmentPreviewFiles`).
    private var attachmentsInput: ComposerAttachmentsInput {
        let (scene, host, agentID) = (actions.scene, actions.host, actions.agentID)
        let previews = host.attachmentPreviews
        let draft = scene.composerDraft(for: agentID) { ComposerDraftHost.make(agent: agentID, scene: scene, host: host) }
        // The stored bytes of an attachment as a Quick Look file; the composer and the transcript share it.
        // Quarantined when the host is remote (#536); a copy that can't be is no preview.
        let storedFile: @MainActor (AttachmentInfo) async -> URL? = { info in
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

    /// The banner's Check Again, Open Settings (this host's Agents pane, at the agent's provider) and Switch (#457).
    private var providerRecovery: ProviderRecovery {
        guard let offer = inputs.switchOffer else { return ProviderRecovery() }
        let (store, agentID) = (actions.host.store, actions.agentID)
        return ProviderRecovery(
            checkAgain: {
                do { try await store.checkProviders(); return nil } catch { return ErrorMessage.text(for: error) }
            },
            openSettings: { [app, openSettings, hostRef = actions.host.ref, provider = inputs.provider] in
                app.openAgentsSettings(host: hostRef, provider: provider, open: openSettings)
            },
            offer: offer,
            onSwitch: { target in
                do { try await store.setAgentProvider(agentID, to: target); return nil } catch {
                    return ErrorMessage.text(for: error)
                }
            }
        )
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
