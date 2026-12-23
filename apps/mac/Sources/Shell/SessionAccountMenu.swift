import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// The "Account" submenu of a session's context menu in the sidebar, for its only agent. Once it has a conversation,
/// choosing another account asks first (`SceneModel.confirmingAccountSwitch`): the switch ends the conversation, which
/// can't continue on another account.
struct SessionAccountMenu: View {
    let sessionID: SessionID
    let agent: Agent
    let scene: SceneModel
    let host: HostScope

    var body: some View {
        let store = host.store
        Menu("Account") {
            Picker("Account", selection: selection) {
                // The agent's provider's accounts only: the daemon refuses another provider's.
                let accounts = ProviderAccounts.accounts(for: agent.resolvedProvider, in: store.accounts)
                ForEach(AccountPickerModel.entries(accounts: accounts, selection: agent.accountID)) { entry in
                    AccountPickerEntryRow(entry: entry).tag(entry.accountID)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        }
        .accessibilityIdentifier("session-account-menu")
    }

    private var selection: Binding<AccountID?> {
        let store = host.store
        let (agentID, sessionID) = (agent.id, sessionID)
        return Binding(
            get: { AccountPickerModel.tag(for: agent.accountID) },
            set: { [scene] id in Self.setAccount(id, for: agentID, in: sessionID, store: store, scene: scene) }
        )
    }

    /// Whether pinning `agent` to `target` (nil = System) must ask first: it has a conversation and the target
    /// is another account than its pin (System's ids and no pin are the same choice).
    static func needsConfirmation(agent: Agent, target: AccountID?) -> Bool {
        AccountDisplay.isLocked(agent) && AccountPickerModel.tag(for: target) != AccountPickerModel.tag(for: agent.accountID)
    }

    /// Pins the agent to `id` (nil = System), the sidebar menu's and the limit banner's Switch account. Judged on the
    /// agent as the store has it now (the caller's copy may be stale): its own account sends nothing, a started one asks first, anything else is sent at once; a refusal shows in the window's alert.
    static func setAccount(_ id: AccountID?, for agentID: AgentID, in sessionID: SessionID, store: DaemonStore, scene: SceneModel) {
        let agent = store.session(sessionID)?.agents.first { $0.id == agentID }
        if let agent, AccountPickerModel.tag(for: id) == AccountPickerModel.tag(for: agent.accountID) { return }
        if let agent, needsConfirmation(agent: agent, target: id) {
            let name = AccountDisplay.label(for: AccountPickerModel.tag(for: id), in: store.accounts)
            scene.confirmingAccountSwitch = SceneModel.AccountSwitch(sessionID: sessionID, agentID: agentID, accountID: id, accountName: name)
            return
        }
        send(id, for: agentID, in: sessionID, restart: false, store: store, scene: scene)
    }

    /// The confirmed switch: the daemon clears the agent's conversation and re-pins it. A refusal (the agent is
    /// working, in a terminal, the session busy) shows in the window's alert.
    static func confirmSwitch(_ pending: SceneModel.AccountSwitch, store: DaemonStore, scene: SceneModel) {
        send(pending.accountID, for: pending.agentID, in: pending.sessionID, restart: true, store: store, scene: scene)
    }

    private static func send(
        _ id: AccountID?, for agentID: AgentID, in sessionID: SessionID, restart: Bool, store: DaemonStore, scene: SceneModel
    ) {
        Task {
            do { try await store.setAgentAccount(agentID, in: sessionID, accountID: id, restart: restart) } catch {
                scene.errorMessage = ErrorMessage.text(for: error)
            }
        }
    }
}
