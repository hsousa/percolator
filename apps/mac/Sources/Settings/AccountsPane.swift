import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// Settings > Accounts: the read-only System account (the person's own login, `~/.claude`) and the accounts the daemon keeps, each with its
/// own login. The list changes only through the daemon's `accounts` event.
struct AccountsPane: View {
    /// A removal the daemon refused because sessions still pin the account, with its message
    /// ("2 sessions use this account").
    private struct PinnedRemoval {
        let account: Account
        let message: String
    }

    let host: HostScope
    @Environment(\.hostPaneReadOnly) private var readOnly
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var loginSheet: AccountLoginSheet.Start?
    @State private var renaming: Account?
    @State private var renameText = ""
    @State private var removing: Account?
    @State private var pinnedRemoval: PinnedRemoval?
    @State private var errorMessage: String?

    private var groups: [AccountsGrouping.Group] {
        AccountsGrouping.groups(accounts: host.store.accounts, providers: host.store.providers)
    }

    var body: some View {
        let grouped = groups.count >= 2
        return VStack(alignment: .leading, spacing: 0) {
            Form {
                if grouped {
                    ForEach(groups) { group in providerSection(group) }
                        .transition(.opacity)
                } else {
                    singleList
                        .transition(.opacity)
                }
            }
            .formStyle(.grouped)
            .animation(Motion.toggle(reduceMotion: reduceMotion), value: grouped)
            .disabled(!AccountsPaneModel.canEdit(readOnly: readOnly))
            HStack {
                Button("Add Account…") { loginSheet = .add }
                    .accessibilityIdentifier("add-account-button")
                    .disabled(!AccountsPaneModel.canEdit(readOnly: readOnly))
                Spacer()
            }
            .padding([.horizontal, .bottom], Spacing.l)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("accounts-pane")
        // The System accounts' sign-in state is read at startup; reread it when the pane opens, so a `claude auth login`
        // made outside Percolator shows.
        .task(id: host.ref) {
            for system in groups.compactMap(\.system) { _ = try? await host.store.refreshAccount(system.id) }
        }
        .sheet(item: $loginSheet) { start in
            AccountLoginSheet(host: host, start: start)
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
            Text(AccountsPaneModel.removeMessage(label: account.label, scope: host))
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

    /// Today's layout: one default picker and one list, for a host with one provider.
    @ViewBuilder private var singleList: some View {
        let provider = AccountsGrouping.soleProvider(groups: groups)
        Section {
            defaultAccountPicker(provider: provider)
        } header: {
            Text("Default for New Sessions")
        } footer: {
            Text("Projects can choose their own default from their sidebar menu.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        Section {
            AccountRow(
                account: nil, system: groups.first?.system, defaultHome: AccountsGrouping.defaultHome(for: provider),
                onRename: {}, onRelogin: { signInSystem(groups.first?.system) }, onRefresh: {}, onRemove: {})
                .accessibilityIdentifier("account-row-default")
            ForEach(host.store.accounts.filter { !Account.isSystem($0.id) }) { account in accountRow(account) }
        } footer: {
            Text("Each account keeps its own \(ProviderDisplay.name(for: host.store.providerInfo(for: provider))) login. Sessions pin an account when they're created.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    /// One provider's section: its default for new sessions, its System row and its accounts.
    private func providerSection(_ group: AccountsGrouping.Group) -> some View {
        let id = group.provider.id
        return Section {
            Picker("Default for New Sessions", selection: Binding<AccountID?>(
                get: { AccountsGrouping.defaultSelection(provider: id, defaultAccountIDs: host.store.defaultAccountIDs, accounts: group.accounts) },
                set: { setDefault($0, provider: id) }
            )) {
                ForEach(AccountPickerModel.entries(accounts: group.accounts)) { entry in
                    AccountPickerEntryRow(entry: entry, showsSubtitle: false).tag(entry.accountID)
                }
            }
            .accessibilityIdentifier("accounts-default-picker-\(id.rawValue)")
            AccountRow(
                account: nil, system: group.system, defaultHome: AccountsGrouping.defaultHome(for: id),
                onRename: {}, onRelogin: { signInSystem(group.system) }, onRefresh: {}, onRemove: {})
                .accessibilityIdentifier("account-row-default-\(id.rawValue)")
            ForEach(group.accounts) { account in accountRow(account) }
        } header: {
            ProviderLabel(name: ProviderDisplay.name(for: group.provider), icon: ProviderIcon.icon(for: group.provider))
        } footer: {
            Text("Each account keeps its own \(ProviderDisplay.name(for: group.provider)) login. Sessions pin an account when they're created.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    /// System signs in to its own Percolator-owned home (ADR 0054) through the same sheet as any account.
    private func signInSystem(_ system: Account?) {
        guard let system else { return }
        loginSheet = .relogin(system.id)
    }

    private func accountRow(_ account: Account) -> some View {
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

    /// The host-wide default of the list's provider (nil is System): what new sessions start on in a project without its
    /// own default. The selection follows the daemon's `accounts.default` event, not the answer.
    private func defaultAccountPicker(provider: ProviderID) -> some View {
        let current = AccountsGrouping.singleListDefault(provider: provider, defaultAccountIDs: host.store.defaultAccountIDs)
        let selection = Binding<AccountID?>(
            get: { current },
            set: { id in setDefault(id, provider: AccountsGrouping.defaultProviderToSend(provider)) }
        )
        return Picker("Account", selection: selection) {
            // A default whose account is gone still has a tag (an "Unavailable account" entry) until another is picked.
            ForEach(AccountPickerModel.entries(accounts: host.store.accounts, selection: current)) { entry in
                AccountPickerEntryRow(entry: entry, showsSubtitle: false).tag(entry.accountID)
            }
        }
        .accessibilityIdentifier("accounts-default-picker")
    }

    private func setDefault(_ id: AccountID?, provider: ProviderID? = nil) {
        Task {
            do { try await host.store.setDefaultAccount(id, provider: provider) } catch {
                errorMessage = ErrorMessage.text(for: error)
            }
        }
    }

    private func rename(_ id: AccountID, to label: String) {
        // A confirmation answered after the host went read-only (reconnecting) is dropped.
        guard AccountsPaneModel.canEdit(readOnly: readOnly) else { return }
        Task {
            do { try await host.store.renameAccount(id, label: label) } catch {
                errorMessage = ErrorMessage.text(for: error)
            }
        }
    }

    private func refresh(_ id: AccountID) {
        Task {
            do { try await host.store.refreshAccount(id) } catch {
                errorMessage = ErrorMessage.text(for: error)
            }
        }
    }

    private func remove(_ account: Account, force: Bool) {
        // A confirmation answered after the host went read-only (reconnecting) is dropped.
        guard AccountsPaneModel.canEdit(readOnly: readOnly) else { return }
        Task {
            do {
                try await host.store.removeAccount(account.id, force: force)
            } catch {
                if !force, let message = ErrorMessage.pinnedAccountRefusal(error) {
                    pinnedRemoval = PinnedRemoval(account: account, message: message)
                } else {
                    errorMessage = ErrorMessage.text(for: error)
                }
            }
        }
    }
}
