import PercolatorClient
import SwiftUI

/// A sidebar session row: workspace-kind icon, name, shared-workspace marker and status badge.
public struct SessionRow: View {
    private let name: String
    private let kind: SidebarModel.Kind
    private let badge: SidebarModel.Badge
    private let sharedWorkspace: Bool
    private let isArchived: Bool
    private let account: AccountBadge?

    /// The account badge: its label, and whether the pin needs attention (signed out or the account is gone).
    public struct AccountBadge: Equatable, Sendable {
        public var label: String
        public var needsAttention: Bool
        public init(label: String, needsAttention: Bool) {
            self.label = label
            self.needsAttention = needsAttention
        }
    }

    public init(
        name: String, kind: SidebarModel.Kind, badge: SidebarModel.Badge, sharedWorkspace: Bool, isArchived: Bool,
        account: AccountBadge? = nil
    ) {
        self.account = account
        self.name = name
        self.kind = kind
        self.badge = badge
        self.sharedWorkspace = sharedWorkspace
        self.isArchived = isArchived
    }

    public var body: some View {
        HStack(spacing: Spacing.m) {
            Image(systemName: kind == .root ? "house" : "arrow.triangle.branch")
                .foregroundStyle(.secondary)
                .frame(width: 16)
            Text(name)
                .lineLimit(1)
                .foregroundStyle(isArchived ? .secondary : .primary)
            Spacer(minLength: Spacing.s)
            if sharedWorkspace {
                Image(systemName: "square.on.square")
                    .foregroundStyle(.secondary)
                    .help("Another session uses this folder")
            }
            if let account {
                HStack(spacing: Spacing.xs) {
                    if account.needsAttention {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.statusWaiting)
                    }
                    Text(verbatim: account.label).lineLimit(1)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .help(
                    account.needsAttention
                        ? Text("This account needs attention: sign in again or pick another", bundle: #bundle)
                        : Text("Claude account: \(account.label)", bundle: #bundle)
                )
            }
            if let presentation = StatusPresentation(badge) {
                StatusBadge(presentation)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
