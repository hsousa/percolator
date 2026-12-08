import Foundation
import PercolatorClient
import PercolatorProtocol

/// What the palette knows about the window session's agent (#1318): the composer toolbar's input and the usage popover's
/// context commands, so a row is offered exactly where those offer the same thing.
public struct PaletteAgent: Sendable {
    let status: StatusBarModel.Input
    let context: ContextMenuModel
    let listsCommands: Bool

    init(
        status: StatusBarModel.Input, providerListsCommands: Bool, known: [String], disabled: ComposerDisabledReason?,
        isTurnActive: Bool
    ) {
        self.status = status
        listsCommands = providerListsCommands
        // Both apps run `agent.clear`.
        context = ContextMenuModel.make(
            header: "", providerListsCommands: providerListsCommands, known: known, canClear: true, disabled: disabled,
            isTurnActive: isTurnActive)
    }

    /// `agentID` of `session` as `store` has it; nil while the host isn't connected or the agent is gone.
    /// `liveCommands`: the commands the agent's own conversation reported (a warm `AgentSession`'s), else none.
    @MainActor public init?(agentID: AgentID, session: Session, store: DaemonStore, liveCommands: [String]) {
        guard case .connected = store.connection else { return nil }
        let activity = AgentActivity(agent: agentID, in: session)
        let inputs = AgentSurfaceInputs(
            agentID: agentID, activity: activity, session: session, store: store, wantsFocus: false, hasSurfaceFocus: false,
            startError: nil)
        guard let status = inputs.statusBar else { return nil }
        let listsCommands = inputs.providerInfo.slashCommands
        self.init(
            status: status, providerListsCommands: listsCommands,
            known: SlashCommandSource.known(
                live: ComposerState.liveCommands(liveCommands, providerSlashCommands: listsCommands),
                project: inputs.projectCommands, host: inputs.hostCommands),
            disabled: AgentSurfaceRules.composerDisabled(block: inputs.providerBlock), isTurnActive: activity.isTurnActive)
    }
}

/// What a palette row asks of the window session's agent.
public enum PaletteAgentCommand: Equatable, Sendable {
    /// A model, effort or permission mode pick: only the field picked, merged into the agent's settings as they are
    /// when it runs (another device may have changed the others while the palette was open).
    case pick(HostSettingKey.AgentDefaultField, String)
    case compact
    case clear
}

extension AgentSurfaceState {
    /// Runs a palette row's command for `agent`; a refusal or lost link shows in the surface's toast (it waits there
    /// while the agent's tab isn't shown).
    @discardableResult
    public func run(_ command: PaletteAgentCommand, agent: AgentID, store: DaemonStore) -> Task<Void, Never> {
        let toast = toast
        return Task {
            await toast.run {
                switch command {
                case let .pick(field, value):
                    guard let current = store.sessions.lazy.flatMap(\.agents).first(where: { $0.id == agent }) else { return }
                    var settings = current.settings ?? AgentSettings()
                    settings[field] = value
                    try await store.setAgentSettings(agent, settings)
                case .compact: try await store.promptAgent(agent, text: ContextMenuModel.compactPrompt)
                case .clear: try await store.clearAgent(agent)
                }
            }
        }
    }
}
