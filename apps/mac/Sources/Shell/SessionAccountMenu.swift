import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// The "Account" submenu of a session's context menu in the sidebar. On a session whose agent has a conversation,
/// choosing another account asks first (`SceneModel.confirmingAccountSwitch`): the switch ends the conversation, which
/// can't continue on another account.
struct SessionAccountMenu: View {
    let session: Session
    let scene: SceneModel
    let host: HostScope

    var body: some View {
        let store = host.store
        Menu("Account") {
            Picker("Account", selection: selection) {
                // The session's provider's accounts only: the daemon refuses another provider's.
                let accounts = ProviderAccounts.accounts(for: ProviderAccounts.provider(of: session), in: store.accounts)
                ForEach(AccountPickerModel.entries(accounts: accounts, selection: session.accountID)) { entry in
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
        let sessionID = session.id
        return Binding(
            get: { AccountPickerModel.tag(for: session.accountID) },
            set: { [scene] id in Self.setAccount(id, for: sessionID, store: store, scene: scene) }
        )
    }

    /// Whether pinning `session` to `target` (nil = System) must ask first: its agent has a conversation and the target
    /// is another account than its pin (System's ids and no pin are the same choice).
    static func needsConfirmation(session: Session, target: AccountID?) -> Bool {
        AccountDisplay.isLocked(session) && AccountPickerModel.tag(for: target) != AccountPickerModel.tag(for: session.accountID)
    }

    /// Pins the session to `id` (nil = System), the sidebar menu's and the limit banner's Switch account. Judged on the
    /// session as the store has it now (the caller's copy may be stale): its own account sends nothing, a started session
    /// asks first, anything else is sent at once; a refusal shows in the window's alert.
    static func setAccount(_ id: AccountID?, for sessionID: SessionID, store: DaemonStore, scene: SceneModel) {
        let session = store.session(sessionID)
        if let session, AccountPickerModel.tag(for: id) == AccountPickerModel.tag(for: session.accountID) { return }
        if let session, needsConfirmation(session: session, target: id) {
            let name = AccountDisplay.label(for: AccountPickerModel.tag(for: id), in: store.accounts)
            scene.confirmingAccountSwitch = SceneModel.AccountSwitch(sessionID: sessionID, accountID: id, accountName: name)
            return
        }
        send(id, for: sessionID, restart: false, store: store, scene: scene)
    }

    /// The confirmed switch: the daemon clears every started agent's conversation and re-pins. A refusal (the agent is
    /// working, in a terminal, the session busy) shows in the window's alert.
    static func confirmSwitch(_ pending: SceneModel.AccountSwitch, store: DaemonStore, scene: SceneModel) {
        send(pending.accountID, for: pending.sessionID, restart: true, store: store, scene: scene)
    }

    private static func send(_ id: AccountID?, for sessionID: SessionID, restart: Bool, store: DaemonStore, scene: SceneModel) {
        Task {
            do { try await store.setSessionAccount(sessionID, accountID: id, restart: restart) } catch {
                scene.errorMessage = ErrorMessage.text(for: error)
            }
        }
    }
}
