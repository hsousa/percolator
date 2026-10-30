import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// Settings > Accounts: the read-only Default account (`~/.claude`) and the accounts the daemon keeps, each with its
/// own login. The list changes only through the daemon's `accounts` event.
struct AccountsPane: View {
    /// A removal the daemon refused because sessions still pin the account, with its message
    /// ("2 sessions use this account").
    private struct PinnedRemoval {
        let account: Account
        let message: String
    }

    @Environment(AppModel.self) private var app
    @State private var loginSheet: AccountLoginSheet.Start?
    @State private var renaming: Account?
    @State private var renameText = ""
    @State private var removing: Account?
    @State private var pinnedRemoval: PinnedRemoval?
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Form {
                Section {
                    defaultAccountPicker
                } header: {
                    Text("Default for New Sessions")
                } footer: {
                    Text("Projects can choose their own default from their sidebar menu.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Section {
                    AccountRow(account: nil, onRename: {}, onRelogin: {}, onRefresh: {}, onRemove: {})
                        .accessibilityIdentifier("account-row-default")
                    ForEach(app.store.accounts) { account in
                        AccountRow(
                            account: account,
                            onRename: {
                                renameText = account.label
                                renaming = account
                            },
                            onRelogin: { loginSheet = .relogin(account.id) },
                            onRefresh: { refresh(account.id) },
                            onRemove: { removing = account }
                        )
                        .accessibilityIdentifier("account-row-\(account.id)")
                    }
                } footer: {
                    Text("Each account keeps its own Claude login. Sessions pin an account when they're created.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            HStack {
                Button("Add Account…") { loginSheet = .add }
                    .accessibilityIdentifier("add-account-button")
                Spacer()
            }
            .padding([.horizontal, .bottom], Spacing.l)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("accounts-pane")
        .sheet(item: $loginSheet) { start in
            AccountLoginSheet(start: start)
        }
        .alert("Rename Account", item: $renaming) { account in
            TextField("Name", text: $renameText)
            Button("Rename") { rename(account.id, to: renameText) }
                .disabled(renameText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Remove this account?", item: $removing) { account in
            Button("Remove \(account.label)", role: .destructive) { remove(account, force: false) }
        } message: { account in
            Text("\(account.label)'s account folder is deleted from this Mac.")
        }
        .alert("The account is in use", item: $pinnedRemoval) { pending in
            Button("Remove Anyway", role: .destructive) { remove(pending.account, force: true) }
            Button("Cancel", role: .cancel) {}
        } message: { pending in
            Text("\(pending.message). Their prompts fail until you pick another account for them.")
        }
        .alert("Something went wrong", item: $errorMessage) { _ in
            Button("OK") {}
        } message: { message in
            Text(message)
        }
    }

    /// The host-wide default (nil is Default): what new sessions start on in a project without its own default. The
    /// selection follows the daemon's `accounts.default` event, not the answer.
    private var defaultAccountPicker: some View {
        let selection = Binding<AccountID?>(
            get: { AccountPickerModel.tag(for: app.store.defaultAccountID) },
            set: { id in setDefault(id) }
        )
        return Picker("Account", selection: selection) {
            // A default whose account is gone still has a tag (an "Unavailable account" entry) until another is picked.
            ForEach(AccountPickerModel.entries(accounts: app.store.accounts, selection: app.store.defaultAccountID)) { entry in
                AccountPickerEntryRow(entry: entry, showsSubtitle: false).tag(entry.accountID)
            }
        }
        .accessibilityIdentifier("accounts-default-picker")
    }

    private func setDefault(_ id: AccountID?) {
        Task {
            do { try await app.store.setDefaultAccount(id) } catch {
                errorMessage = UserMessage.text(for: error)
            }
        }
    }

    private func rename(_ id: AccountID, to label: String) {
        Task {
            do { try await app.store.renameAccount(id, label: label) } catch {
                errorMessage = UserMessage.text(for: error)
            }
        }
    }

    private func refresh(_ id: AccountID) {
        Task {
            do { try await app.store.refreshAccount(id) } catch {
                errorMessage = UserMessage.text(for: error)
            }
        }
    }

    private func remove(_ account: Account, force: Bool) {
        Task {
            do {
                try await app.store.removeAccount(account.id, force: force)
            } catch {
                if !force, let message = UserMessage.pinnedAccountRefusal(error) {
                    pinnedRemoval = PinnedRemoval(account: account, message: message)
                } else {
                    errorMessage = UserMessage.text(for: error)
                }
            }
        }
    }
}
