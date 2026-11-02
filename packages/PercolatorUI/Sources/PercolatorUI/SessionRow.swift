import PercolatorClient
import SwiftUI

/// A session row of the menu bar popover: workspace-kind icon, name, running tasks and status badge. (The Mac sidebar
/// uses `SidebarSessionRowView`.)
public struct SessionRow: View {
    private let name: String
    private let kind: SidebarModel.Kind
    private let badge: SidebarModel.Badge
    private let runningTasks: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(name: String, kind: SidebarModel.Kind, badge: SidebarModel.Badge, runningTasks: Int = 0) {
        self.runningTasks = runningTasks
        self.name = name
        self.kind = kind
        self.badge = badge
    }

    public var body: some View {
        HStack(spacing: Spacing.m) {
            Image(systemName: kind == .root ? "house" : "arrow.triangle.branch")
                .foregroundStyle(.secondary)
                .frame(width: 16)
            Text(name)
                .lineLimit(1)
                .contentTransition(.opacity)
                .animation(Motion.toggle(reduceMotion: reduceMotion), value: name)
            Spacer(minLength: Spacing.s)
            SessionStatusAccessories(badge: badge, runningTasks: runningTasks)
        }
        .accessibilityElement(children: .combine)
    }
}

/// A session's running-tasks capsule and status badge, of a menu bar popover row.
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
