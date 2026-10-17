import PercolatorClient
import SwiftUI

/// A sidebar session row: workspace-kind icon, name, shared-workspace marker and status badge.
public struct SessionRow: View {
    private let name: String
    private let kind: SidebarModel.Kind
    private let badge: SidebarModel.Badge
    private let sharedWorkspace: Bool
    private let isArchived: Bool

    public init(
        name: String, kind: SidebarModel.Kind, badge: SidebarModel.Badge, sharedWorkspace: Bool, isArchived: Bool
    ) {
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
            if let presentation = StatusPresentation(badge) {
                StatusBadge(presentation)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
