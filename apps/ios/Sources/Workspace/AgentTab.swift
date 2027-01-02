import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// The agent tab (#982): leases the agent's shared `AgentSession` from the host's registry while in a window
/// (`WindowAttachment`, #1194) and shows the shared agent surface over it. One tab for every agent its column shows
/// (ADR 0016, #796): the lease is retargeted in the body pass that first shows another agent, its per-agent view state is
/// the scene's (`state`), and the transcript retargets on the agent's layout source. File links and pictures (#479) open preview tabs and the viewer
/// (`TranscriptFilesHolder`); link previews and account switching are left out until their iOS twins land; the composer
/// field is the UITextView twin (#1075), its draft the shell's (`ComposerDrafts`).
struct AgentTab: View {
    let agentID: AgentID
    let session: Session
    let scope: HostScope
    let hostName: String
    /// This tab answers the keyboard (`WorkspacePresentation.holdsSurfaceFocus`).
    let hasSurfaceFocus: Bool
    let drafts: ComposerDrafts
    /// The UI-test seam for the composer's Files (`LaunchOptions.attachFile`).
    let testAttachFile: URL?
    @Binding var scene: ClientSceneState
    /// The agent's view state, owned by the scene (`SceneViewMemory.surfaces`).
    let state: AgentSurfaceState
    /// Opens the agent's Tasks tab, a task selected when given (#926): the composer's tasks chip, the transcript's task
    /// links. The surface gates it by the provider (`TasksGating`).
    let openTasks: (String?) -> Void
    /// Opens a file's preview tab (#479): the transcript's file links and the viewer's Open in Tab.
    let openPreview: @MainActor (String) -> Void

    /// Unobserved: retargeting from the body invalidates nothing.
    @State private var lease = RetargetingLease<AgentID, AgentSession>()
    /// Unobserved: one `TranscriptFiles` per session shown.
    @State private var transcriptFiles = TranscriptFilesHolder()
    /// A refused model fix, per agent (this view is kept across agents, #796): the alert shows only over its own agent.
    @State private var fixErrors: [AgentID: String] = [:]
    /// Refused settings picks, per agent (this view is kept across agents): shown by the surface, once its settings sheet
    /// is closed (#1077).
    @State private var pickErrors: [AgentID: String] = [:]
    @Environment(\.openURL) private var openURL
    @Environment(\.forkFromHere) private var forkFromHere
    @Environment(\.mergeQueueScene) private var mergeQueueScene

    var body: some View {
        let agentSession = lease.session(for: agentID, from: scope.agentSessions)
        // No `.id`: kept across agents (ADR 0016); a replaced store is a new scope, which `SessionWorkspace` keys.
        surface(agentSession)
            .safeAreaInset(edge: .top, spacing: 0) { AgentTabNotices(session: session, scope: scope) }
            // Held while in a window, never by `onAppear`/`onDisappear` (#1194: a destination pushed as the popped one
            // goes gets a disappear and no appear after, and its hidden session stopped publishing its requests). Back in
            // one without a body pass: the lease released on leaving is taken again.
            .whileInWindow { [lease, drafts, registry = scope.agentSessions] attached in
                if attached {
                    lease.reacquire(from: registry)
                } else {
                    lease.release()
                    drafts.flush()
                }
            }
            .alert("Couldn’t update the agent", isPresented: Binding(
                get: { fixErrors[agentID] != nil }, set: { if !$0 { fixErrors[agentID] = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(fixErrors[agentID] ?? "")
            }
    }

    private func surface(_ agentSession: AgentSession) -> some View {
        let store = scope.store
        let (sessionID, agentID) = (session.id, agentID)
        transcriptFiles.open = openPreview
        let inputs = AgentSurfaceInputs(
            agentID: agentID, activity: AgentActivity(agent: agentID, in: session), session: session, store: store,
            wantsFocus: false, hasSurfaceFocus: hasSurfaceFocus, startError: nil
        )
        return AgentSurfaceView(
            session: agentSession, activity: inputs.activity, hasSurfaceFocus: hasSurfaceFocus,
            onFocusGained: {
                guard let current = store.session(sessionID) else { return }
                scene.setFocus(.agent(agentID), in: current)
            },
            limitAccountName: inputs.limitAccountName,
            limitAutoResumes: inputs.limitAutoResumes,
            // The usage page, in the browser; never from a UI test.
            onOpenURL: { [openURL, isUITesting = scope.isUITesting] url in
                guard url.scheme == "https", !isUITesting else { return }
                openURL(url)
            },
            onOpenTasks: openTasks,
            statusBar: inputs.statusBar,
            slot: { [slots = scope.slots] in slots.agentStatuses(for: sessionID) },
            context: { [weak store] in store?.context(ofAgent: agentID) },
            onPick: { settings in
                do { try await store.setAgentSettings(agentID, settings) } catch { pickErrors[agentID] = ErrorMessage.text(for: error) }
            },
            pickRefusal: pickErrors[agentID].map { message in PickRefusal(message: message) { pickErrors[agentID] = nil } },
            // A refusal throws into the composer, which shows it inline.
            onClear: { try await store.clearAgent(agentID) },
            projectCommands: inputs.projectCommands,
            hostCommands: inputs.hostCommands,
            providerID: inputs.provider.rawValue,
            commandDetails: inputs.commandDetails,
            commandUsage: inputs.commandUsage,
            onSlashCommandUsed: { [provider = inputs.provider] name in
                Task { try? await store.recordSlashCommandUse(name, provider: provider) }
            },
            provider: inputs.providerInfo,
            files: transcriptFiles.files(for: sessionID, scope: scope),
            // Fork from Here (#1084): the palette's Fork page at the reply; the surface offers it only for a provider that
            // can fork, and a project's workspace never does.
            onFork: inputs.isProjectWorkspace ? nil : forkFromHere.map { fork in
                { @MainActor @Sendable [weak store] (target: MessageTarget) in
                    // The session as it is when picked (its current name pre-fills the page).
                    guard let current = store?.session(sessionID),
                          let request = ForkRequest(session: current, agentID: agentID, target: target) else { return }
                    fork.open(request)
                }
            },
            attachments: .hosted(
                draft: drafts.draft(for: agentID, scope: scope, scene: $scene), agent: agentID, host: scope,
                testAttachFile: testAttachFile),
            providerBlock: inputs.providerBlock,
            providerRecovery: providerRecovery(inputs), state: state,
            spawnApprovals: store.pendingSpawnPlans.filter { $0.sessionID == sessionID },
            onAnswerSpawn: { [weak store] pending, answer in try await store?.answerSpawnPlan(pending, answer) },
            // The session's work in the merge queue (#1593): its line, and the first approval as a card.
            mergeQueue: mergeQueueScene.map {
                MergeQueueSceneActions(store: store, scene: $0)
                    .surface(of: sessionID, offersArchive: !inputs.isArchived && !inputs.isProjectWorkspace)
            } ?? AgentMergeQueue(),
            projectRequests: AgentProjectRequests(store: store, sessionID: sessionID, hostName: hostName, isLocal: false),
            hostName: hostName,
            onFixModel: { action in
                guard let current = store.session(sessionID), let agent = current.agents.first(where: { $0.id == agentID }),
                      let problem = agent.modelProblem,
                      let fixes = ModelProblemFix.write(
                          action, for: problem, agent: agent, project: current.projectID,
                          projectProvider: store.project(current.projectID)?.defaultProvider) else { return }
                Task {
                    do { try await store.apply(fixes) } catch { fixErrors[agentID] = ErrorMessage.text(for: error) }
                }
            }
        )
        // The agent's transcript layouts (ADR 0014), kept with its warm session.
        .environment(\.transcriptLayouts, TranscriptLayoutSource(scope: scope, agent: agentID))
        .environment(\.usageRefresh, UsageRefreshAction { [weak store] key in Task { try? await store?.refreshUsage(key) } })
    }

    /// The provider banner's Check Again and Switch (#457); no Open Settings until iOS has settings for agents.
    private func providerRecovery(_ inputs: AgentSurfaceInputs) -> ProviderRecovery {
        guard let offer = inputs.switchOffer else { return ProviderRecovery() }
        let (store, agentID) = (scope.store, agentID)
        return ProviderRecovery(
            checkAgain: {
                do { try await store.checkProviders(); return nil } catch { return ErrorMessage.text(for: error) }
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

/// The host's and the session's notices above the agent (#1541), both read-only: the host holds new prompts until it
/// restarts (#1248), and the checkout's unapproved commands or Claude files and what that costs (#1271). A leaf, so a
/// drain update re-runs only it.
private struct AgentTabNotices: View {
    let session: Session
    let scope: HostScope

    private var trustScope: TrustScope { TrustScope(projectID: session.projectID, sessionID: session.id) }

    var body: some View {
        let host = scope.connection.ref
        let trust = scope.trust.needsReview(trustScope) ? scope.trust.status(for: trustScope) : nil
        let notices = [
            DaemonRestartPresentation.holdingNotice(scope.store.drain, hostName: scope.connection.name, host: host),
            trust.map { TrustReviewText.readOnlyNotice($0, host: host) },
        ]
        NoticeStack(notices.compactMap { $0.map { NoticeItem($0) } }, scope: session.id)
            .noticeSpace()
            .task(id: TrustRefreshKey(trustScope, in: scope.store)) { await scope.trust.refresh(trustScope) }
    }
}

/// What Fork from Here does in this scene (#1084): the shell opens the palette's Fork page at the reply.
struct ForkFromHere: Sendable {
    let open: @MainActor @Sendable (ForkRequest) -> Void

    init(_ open: @escaping @MainActor @Sendable (ForkRequest) -> Void) {
        self.open = open
    }
}

extension EnvironmentValues {
    @Entry var forkFromHere: ForkFromHere?
}
