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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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
        account: AccountBadge? = nil, runningTasks: Int = 0
    ) {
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
                        : Text("Claude account: \(account.label)", bundle: #bundle)
                )
            }
            SessionStatusAccessories(badge: badge, runningTasks: runningTasks)
        }
        .accessibilityElement(children: .combine)
    }
}

/// A session's running-tasks capsule and status badge, shared by its sidebar row and a project header that is its home.
public struct SessionStatusAccessories: View {
    private let badge: SidebarModel.Badge
    private let runningTasks: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(badge: SidebarModel.Badge, runningTasks: Int) {
        self.badge = badge
        self.runningTasks = runningTasks
    }

    public var body: some View {
        HStack(spacing: Spacing.m) {
            if let tasks = RunningTasksPresentation(count: runningTasks) {
                RunningTasksCapsule(presentation: tasks)
                    .transition(.opacity.combined(with: .scale))
            }
            if let presentation = StatusPresentation(badge) {
                StatusBadge(presentation)
            }
        }
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: runningTasks)
    }
}
