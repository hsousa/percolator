import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// The agent tab (#982): leases the agent's shared `AgentSession` from the host's registry while on screen and shows the
/// shared agent surface over it. Mac-only parts (links, files, the Tasks tab, account switching) are left out until
/// their iOS twins land; the composer field is the UITextView twin (#1075), its draft the shell's (`ComposerDrafts`).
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

    /// Unobserved: retargeting from the body invalidates nothing.
    @State private var lease = RetargetingLease<AgentID, AgentSession>()
    @State private var errorMessage: String?
    /// Refused settings picks, per agent (this view is kept across agents): shown by the surface, once its settings sheet
    /// is closed (#1077).
    @State private var pickErrors: [AgentID: String] = [:]
    @Environment(\.openURL) private var openURL

    var body: some View {
        let agentSession = lease.session(for: agentID, from: scope.agentSessions)
        surface(agentSession)
            // Rebuilt per agent (and per session object: a replaced host store): its view-owned state is that agent's
            // (ADR 0016; #796 keeps it).
            .id(ObjectIdentifier(agentSession))
            // Shown again without a body pass: the lease released on disappear is taken again.
            .onAppear { [lease, registry = scope.agentSessions] in lease.reacquire(from: registry) }
            .onDisappear { [lease, drafts] in
                lease.release()
                drafts.flush()
            }
            .alert("Couldn’t update the agent", isPresented: Binding(
                get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
    }

    private func surface(_ agentSession: AgentSession) -> some View {
        let store = scope.store
        let (sessionID, agentID) = (session.id, agentID)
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
            // The usage page, in the browser; never from a UI test.
            onOpenURL: { [openURL, isUITesting = scope.isUITesting] url in
                guard url.scheme == "https", !isUITesting else { return }
                openURL(url)
            },
            statusBar: inputs.statusBar,
            slot: { [slots = scope.slots] in slots.status(for: sessionID) },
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
            attachments: .hosted(
                draft: drafts.draft(for: agentID, scope: scope, scene: $scene), agent: agentID, host: scope,
                testAttachFile: testAttachFile),
            providerBlock: inputs.providerBlock,
            providerRecovery: providerRecovery(inputs),
            spawnApprovals: store.pendingSpawnPlans.filter { $0.sessionID == sessionID },
            onAnswerSpawn: { [weak store] pending, answer in try await store?.answerSpawnPlan(pending, answer) },
            heldMessages: store.heldMessages.filter { $0.from == sessionID },
            onAnswerHeld: { [weak store] id, release in try await store?.answerHeldMessage(id, release: release) },
            hostName: hostName,
            onFixModel: { action in
                guard let current = store.session(sessionID), let agent = current.agents.first(where: { $0.id == agentID }),
                      let problem = agent.modelProblem,
                      let fixes = ModelProblemFix.write(
                          action, for: problem, agent: agent, project: current.projectID,
                          projectProvider: store.project(current.projectID)?.defaultProvider) else { return }
                Task {
                    do { try await store.apply(fixes) } catch { errorMessage = ErrorMessage.text(for: error) }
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
