import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// The session's Claude account in the header: a picker until the first prompt, then read-only with a lock. A pin that
/// needs signing in again, or whose account is gone, shows a warning.
struct SessionAccountPin: View {
    @Environment(AppModel.self) private var app
    let session: Session
    let scene: SceneModel

    var body: some View {
        let accounts = app.store.accounts
        let status = AccountDisplay.status(for: session.accountID, in: accounts)
        let label = AccountDisplay.label(for: session.accountID, in: accounts)
        HStack(spacing: Spacing.s) {
            if status != .ok {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.statusWaiting)
                    .help(warning(status, label: label))
                    .accessibilityLabel(warning(status, label: label))
            }
            AccountPicker(accounts: accounts, selection: selection, isLocked: AccountDisplay.isLocked(session))
                .fixedSize()
                .accessibilityIdentifier("session-account-pin")
        }
    }

    private var selection: Binding<AccountID?> {
        let store = app.store
        let sessionID = session.id
        return Binding(
            get: { session.accountID == Account.defaultID ? nil : session.accountID },
            set: { id in
                Task {
                    do { try await store.setSessionAccount(sessionID, accountID: id) } catch {
                        scene.errorMessage = UserMessage.text(for: error)
                    }
                }
            }
        )
    }

    private func warning(_ status: AccountDisplay.Status, label: String) -> Text {
        switch status {
        case .needsReauth: Text("\(label) needs to sign in again: use Re-login in Settings > Accounts.")
        case .unavailable: Text("This session's account was removed; pick another before the first prompt.")
        case .ok: Text(verbatim: "")
        }
    }
}
