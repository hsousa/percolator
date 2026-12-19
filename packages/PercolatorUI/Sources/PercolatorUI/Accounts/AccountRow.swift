import PercolatorClient
import PercolatorProtocol
import SwiftUI

public enum AccountRowAction: Hashable, Sendable { case rename, relogin, refresh, remove }

public struct AccountRowModel: Sendable {
    public var account: Account?
    /// The System row's account when `account` is nil: its own Percolator sign-in (ADR 0054), whose state shows beside
    /// where its settings come from.
    public var system: Account?
    /// Where the System row's provider keeps the settings System shares (`ProviderDisplay.home`).
    public var defaultHome: String
    public init(account: Account?, system: Account? = nil, defaultHome: String = "~/.claude") {
        self.account = account
        self.system = system
        self.defaultHome = defaultHome
    }

    /// The login action appears while the account has never signed in (no email) or its login needs renewing. The System
    /// row (nil account) offers only that, and only once the daemon found System signed out (`needsReauth`): a state not
    /// read yet, or a login without an email (a Codex API key), never starts a sign-in that would replace a working one.
    /// The daemon never renames or removes System; without a listed System entry, nothing.
    public var actions: [AccountRowAction] {
        guard let account else { return system?.needsReauth == true ? [.relogin] : [] }
        return needsLogin(account) ? [.rename, .relogin, .refresh, .remove] : [.rename, .refresh, .remove]
    }

    /// The login action's title: "Re-login" once a login needs renewing (System: one it had), else "Sign In".
    public var reloginTitle: String {
        let renews = account.map(\.needsReauth) ?? (system?.needsReauth == true && system?.email != nil)
        return renews ? String(localized: "Re-login", bundle: #bundle) : String(localized: "Sign In", bundle: #bundle)
    }

    /// Whether the row shows the "Needs sign-in" badge: its account's (or System's) login needs renewing.
    var showsNeedsSignIn: Bool { (account ?? system)?.needsReauth == true }

    /// The caption under the label: "Settings from ~/.claude" plus the sign-in state for System ("Signed in as x",
    /// "Signed out"), else whichever of email, organisation and subscription are known, joined with " · " (nil when none is).
    var detail: String? {
        guard let account else {
            let home = String(localized: "Settings from \(defaultHome)", bundle: #bundle)
            if system?.needsReauth == true { return home + " · " + String(localized: "Signed out", bundle: #bundle) }
            if let email = system?.email { return home + " · " + String(localized: "Signed in as \(email)", bundle: #bundle) }
            return home
        }
        let parts = [account.email, account.orgName, account.subscriptionType].compactMap { $0 }.filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func needsLogin(_ account: Account) -> Bool { account.needsReauth || account.email == nil }
}

/// A row in the Accounts list. Any counter shown here must use `.monospacedDigit()` (none today). `account == nil` is the System row (sign-in only). The caller sets the accessibility id.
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
            if model.showsNeedsSignIn {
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
