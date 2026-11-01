import PercolatorClient
import PercolatorProtocol
import SwiftUI

public enum AccountRowAction: Hashable, Sendable { case rename, relogin, refresh, remove }

public struct AccountRowModel: Sendable {
    public var account: Account?
    /// The System row's account (the person's own login) when `account` is nil: its sign-in state shows beside where it lives.
    public var system: Account?
    /// Where the System row's provider keeps its own login (`ProviderDisplay.home`).
    public var defaultHome: String
    public init(account: Account?, system: Account? = nil, defaultHome: String = "~/.claude") {
        self.account = account
        self.system = system
        self.defaultHome = defaultHome
    }

    /// The System row (nil account) offers nothing: the daemon has no entry to rename, refresh or remove.
    /// The login action appears while the account has never signed in (no email) or its login needs renewing.
    public var actions: [AccountRowAction] {
        guard let account else { return [] }
        return needsLogin(account) ? [.rename, .relogin, .refresh, .remove] : [.rename, .refresh, .remove]
    }

    /// The login action's title: "Re-login" once a login needs renewing, else "Sign In".
    public var reloginTitle: String {
        account?.needsReauth == true
            ? String(localized: "Re-login", bundle: #bundle) : String(localized: "Sign In", bundle: #bundle)
    }

    /// The caption under the label: "Uses ~/.claude" plus the sign-in state for System ("Signed in as x", "Signed out"),
    /// else whichever of email, organisation and subscription are known, joined with " · " (nil when none is).
    var detail: String? {
        guard let account else {
            let home = String(localized: "Uses \(defaultHome)", bundle: #bundle)
            if system?.needsReauth == true { return home + " · " + String(localized: "Signed out", bundle: #bundle) }
            if let email = system?.email { return home + " · " + String(localized: "Signed in as \(email)", bundle: #bundle) }
            return home
        }
        let parts = [account.email, account.orgName, account.subscriptionType].compactMap { $0 }.filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func needsLogin(_ account: Account) -> Bool { account.needsReauth || account.email == nil }
}

/// A row in the Accounts list. Any counter shown here must use `.monospacedDigit()` (none today). `account == nil` is the read-only Default row. The caller sets the accessibility id.
public struct AccountRow: View {
    private let model: AccountRowModel
    private let onRename: () -> Void
    private let onRelogin: () -> Void
    private let onRefresh: () -> Void
    private let onRemove: () -> Void

    public init(
        account: Account?, system: Account? = nil, defaultHome: String = "~/.claude", onRename: @escaping () -> Void, onRelogin: @escaping () -> Void,
        onRefresh: @escaping () -> Void, onRemove: @escaping () -> Void
    ) {
        self.model = AccountRowModel(account: account, system: system, defaultHome: defaultHome)
        self.onRename = onRename
        self.onRelogin = onRelogin
        self.onRefresh = onRefresh
        self.onRemove = onRemove
    }

    public var body: some View {
        HStack(spacing: Spacing.m) {
            VStack(alignment: .leading, spacing: Spacing.xs) {
                Text(verbatim: model.account?.label ?? AccountDisplay.systemLabel)
                if let detail = model.detail {
                    Text(verbatim: detail).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: Spacing.s)
            if model.account?.needsReauth == true {
                Label {
                    Text("Needs sign-in", bundle: #bundle)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                }
                .font(.caption)
                .foregroundStyle(.statusWaiting)
            }
            ForEach(model.actions, id: \.self) { action in
                Button(action: handler(action)) { actionLabel(action) }
            }
        }
        .accessibilityElement(children: .contain)
    }

    private func handler(_ action: AccountRowAction) -> () -> Void {
        switch action {
        case .rename: onRename
        case .relogin: onRelogin
        case .refresh: onRefresh
        case .remove: onRemove
        }
    }

    private func actionLabel(_ action: AccountRowAction) -> Text {
        switch action {
        case .rename: Text("Rename", bundle: #bundle)
        case .relogin: Text(verbatim: model.reloginTitle)
        case .refresh: Text("Refresh", bundle: #bundle)
        case .remove: Text("Remove", bundle: #bundle)
        }
    }
}
