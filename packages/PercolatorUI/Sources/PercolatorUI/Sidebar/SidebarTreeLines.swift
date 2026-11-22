import PercolatorClient
import SwiftUI

/// A session row's piece of the tree (#894): the trunk through the row (to the elbow only on the last row) and the elbow
/// to the glyph, ├ (a sibling follows) or └ (rounded). Geometry from `SidebarMetrics`; drawn per row, never as one
/// overlay, so List reuse can't break it. `elbowY` is the title line's middle in the row.
struct SidebarTreeElbow: Shape {
    let projectLeading: CGFloat
    let isLast: Bool
    let elbowY: CGFloat

    func path(in rect: CGRect) -> Path {
        let x = SidebarMetrics.trunkX(projectLeading: projectLeading)
        let end = projectLeading + SidebarMetrics.sessionGlyphIndent - SidebarMetrics.treeElbowGap
        let radius = SidebarMetrics.treeElbowRadius
        var path = Path()
        if isLast {
            path.move(to: CGPoint(x: x, y: rect.minY))
            path.addLine(to: CGPoint(x: x, y: elbowY - radius))
            path.addQuadCurve(to: CGPoint(x: x + radius, y: elbowY), control: CGPoint(x: x, y: elbowY))
        } else {
            path.move(to: CGPoint(x: x, y: rect.minY))
            path.addLine(to: CGPoint(x: x, y: rect.maxY))
            path.move(to: CGPoint(x: x, y: elbowY))
        }
        path.addLine(to: CGPoint(x: end, y: elbowY))
        return path
    }
}

/// The tree line drawn behind a session row.
struct SidebarTreeLine: View {
    let projectLeading: CGFloat
    let isLast: Bool

    var body: some View {
        SidebarTreeElbow(projectLeading: projectLeading, isLast: isLast, elbowY: SidebarMetrics.sessionElbowY)
            .stroke(Color.secondary.opacity(SidebarMetrics.treeLineOpacity), style: StrokeStyle(lineWidth: SidebarMetrics.treeLineWidth, lineCap: .round))
            .accessibilityHidden(true)
    }
}

/// The trunk's first piece, under a project header's tile: flush from the tile's bottom to the header's bottom edge.
struct SidebarTrunkStub: View {
    let projectLeading: CGFloat

    var body: some View {
        Rectangle()
            .fill(Color.secondary.opacity(SidebarMetrics.treeLineOpacity))
            .frame(width: SidebarMetrics.treeLineWidth, height: SidebarMetrics.headerVerticalPadding)
            .offset(x: SidebarMetrics.trunkX(projectLeading: projectLeading) - SidebarMetrics.treeLineWidth / 2)
            .accessibilityHidden(true)
    }
}

/// How a collapsed project's rollup shows (#894): the count and a dot for the worst state, colour AND the wording in the
/// tooltip and label (never colour alone). Pure, so it is tested without drawing.
struct SidebarRollupStyle: Equatable {
    enum Tone: Equatable { case orange, red, purple }

    let count: String
    let dot: Tone?
    let wording: String?

    init?(_ rollup: SidebarModel.Rollup) {
        guard rollup.count > 0 else { return nil }
        count = "\(rollup.count)"
        wording = rollup.label
        dot = switch rollup.worst {
        case .needsApproval?, .question?: .orange
        case .failed?: .red
        case .blocked?: .purple
        case nil: nil
        }
    }

    var color: Color? {
        switch dot {
        case .orange?: .statusWaiting
        case .red?: .statusError
        case .purple?: .purple
        case nil: nil
        }
    }
}

/// The count and worst-state dot at a collapsed header's trailing edge.
struct SidebarRollupBadge: View {
    let style: SidebarRollupStyle

    var body: some View {
        HStack(spacing: Spacing.xs) {
            Text(verbatim: style.count)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            if let color = style.color {
                Circle().fill(color).frame(width: 7, height: 7)
            }
        }
        .fixedSize()
        .accessibilityHidden(true)
    }
}
