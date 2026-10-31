import PercolatorClient
import SwiftUI

/// A sidebar session row: workspace-kind icon, name, shared-workspace marker, account, running tasks and status badge.
public struct SessionRow: View {
    private let name: String
    private let kind: SidebarModel.Kind
    private let badge: SidebarModel.Badge
    private let sharedWorkspace: Bool
    private let isArchived: Bool
    private let account: AccountBadge?
    private let runningTasks: Int
    private let providerBadge: ProviderBadge.Label?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The account badge: its label, and whether the pin needs attention (signed out or the account is gone).
    public struct AccountBadge: Equatable, Sendable {
        public var label: String
        public var needsAttention: Bool
        /// The account's provider name (`ProviderDisplay.name`), said in the help text.
        public var providerName: String
        public init(label: String, needsAttention: Bool, providerName: String = ProviderDisplay.claudeName) {
            self.label = label
            self.providerName = providerName
            self.needsAttention = needsAttention
        }
    }

    public init(
        name: String, kind: SidebarModel.Kind, badge: SidebarModel.Badge, sharedWorkspace: Bool, isArchived: Bool,
        account: AccountBadge? = nil, runningTasks: Int = 0, providerBadge: ProviderBadge.Label? = nil
    ) {
        self.providerBadge = providerBadge
        self.account = account
        self.runningTasks = runningTasks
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
                .contentTransition(.opacity)
                .animation(Motion.toggle(reduceMotion: reduceMotion), value: name)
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
                        : Text("\(account.providerName) account: \(account.label)", bundle: #bundle)
                )
            }
            SessionStatusAccessories(badge: badge, runningTasks: runningTasks, providerBadge: providerBadge)
        }
        .accessibilityElement(children: .combine)
    }
}

/// A session's running-tasks capsule and status badge, shared by its sidebar row and a project header that is its home.
public struct SessionStatusAccessories: View {
    private let badge: SidebarModel.Badge
    private let runningTasks: Int
    private let providerBadge: ProviderBadge.Label?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(badge: SidebarModel.Badge, runningTasks: Int, providerBadge: ProviderBadge.Label? = nil) {
        self.badge = badge
        self.runningTasks = runningTasks
        self.providerBadge = providerBadge
    }

    public var body: some View {
        HStack(spacing: Spacing.m) {
            if let providerBadge {
                ProviderBadgeView(label: providerBadge)
                    .transition(.opacity.combined(with: .scale))
            }
            if let tasks = RunningTasksPresentation(count: runningTasks) {
                RunningTasksCapsule(presentation: tasks)
                    .transition(.opacity.combined(with: .scale))
            }
            if let presentation = StatusPresentation(badge) {
                StatusBadge(presentation)
            }
        }
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: runningTasks)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: providerBadge)
    }
}

/// The provider a session row names. A label, not a button. Inside a row that combines its children (`SessionRow`) its
/// "Provider: <name>" label joins the row's accessibility label and its identifier is not exposed (as with
/// `RunningTasksCapsule`); in a project header (not combined) `session-provider-<id>` is exposed itself.
struct ProviderBadgeView: View {
    let label: ProviderBadge.Label

    var body: some View {
        let text = String(localized: "Provider: \(label.name)", bundle: #bundle)
        Text(verbatim: label.name)
            .font(.caption2.weight(.medium))
            .lineLimit(1)
            .padding(.horizontal, Spacing.s)
            .padding(.vertical, 1)
            .background(.quaternary, in: .capsule)
            .foregroundStyle(.secondary)
            .help(text)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(text)
            .accessibilityIdentifier(label.accessibilityID)
    }
}
