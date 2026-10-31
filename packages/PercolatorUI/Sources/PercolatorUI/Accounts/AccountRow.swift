import PercolatorProtocol
import SwiftUI

public enum AccountRowAction: Hashable, Sendable { case rename, relogin, refresh, remove }

public struct AccountRowModel: Sendable {
    public var account: Account?
    /// Where the Default row's provider keeps its own login (`ProviderDisplay.home`).
    public var defaultHome: String
    public init(account: Account?, defaultHome: String = "~/.claude") {
        self.account = account
        self.defaultHome = defaultHome
    }

    /// The Default row (nil account) offers nothing: the daemon has no entry to rename, refresh or remove.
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

    /// The caption under the label: "Uses ~/.claude" for Default, else whichever of email, organisation and subscription
    /// are known, joined with " · " (nil when none is).
    var detail: String? {
        guard let account else { return String(localized: "Uses \(defaultHome)", bundle: #bundle) }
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
        account: Account?, defaultHome: String = "~/.claude", onRename: @escaping () -> Void, onRelogin: @escaping () -> Void,
        onRefresh: @escaping () -> Void, onRemove: @escaping () -> Void
    ) {
        self.model = AccountRowModel(account: account, defaultHome: defaultHome)
        self.onRename = onRename
        self.onRelogin = onRelogin
        self.onRefresh = onRefresh
        self.onRemove = onRemove
    }

    public var body: some View {
        HStack(spacing: Spacing.m) {
            VStack(alignment: .leading, spacing: Spacing.xs) {
                Text(verbatim: model.account?.label ?? String(localized: "Default", bundle: #bundle))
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
