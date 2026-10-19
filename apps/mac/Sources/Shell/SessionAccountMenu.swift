import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// The "Account" submenu of a session's context menu in the sidebar. Fixed once Claude has a conversation (switching
/// would lose the transcript).
struct SessionAccountMenu: View {
    @Environment(AppModel.self) private var app
    let session: Session
    let scene: SceneModel

    var body: some View {
        let store = app.store
        // Choices stay visible but greyed: the account is fixed once the session has started.
        let isLocked = AccountDisplay.isLocked(session)
        Menu("Account") {
            Picker("Account", selection: selection) {
                ForEach(AccountPickerModel.entries(accounts: store.accounts, selection: session.accountID)) { entry in
                    let title = entry.subtitle.map { "\(entry.title) (\($0))" } ?? entry.title
                    if entry.isUnavailable || entry.needsReauth {
                        Label(title, systemImage: "exclamationmark.triangle.fill").tag(entry.accountID)
                    } else {
                        Text(verbatim: title).tag(entry.accountID)
                    }
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
            .disabled(isLocked)
        }
        .accessibilityIdentifier("session-account-menu")
    }

    private var selection: Binding<AccountID?> {
        let store = app.store
        let sessionID = session.id
        return Binding(
            get: { AccountPickerModel.tag(for: session.accountID) },
            set: { id in
                Task {
                    do { try await store.setSessionAccount(sessionID, accountID: id) } catch {
                        scene.errorMessage = UserMessage.text(for: error)
                    }
                }
            }
        )
    }
}
