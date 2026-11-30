import PercolatorClient
import SwiftUI

/// A session row's piece of the tree (#894): the trunk through the row (to the elbow only on the last row) and the elbow
/// to the glyph, ├ (a sibling follows) or └ (rounded). Sizes from `geometry`; drawn per row, never as one
/// overlay, so List reuse can't break it. `elbowY` is the title line's middle in the row.
struct SidebarTreeElbow: Shape {
    let projectLeading: CGFloat
    let isLast: Bool
    let elbowY: CGFloat
    var nesting: SidebarTreeNesting = .top
    var geometry: SidebarGeometry = .mac

    func path(in rect: CGRect) -> Path {
        if case .child(let trunkContinues) = nesting { return childPath(in: rect, trunkContinues: trunkContinues) }
        var path = topPath(in: rect)
        if nesting == .parent {
            // The children's trunk leaves the parent's glyph `treeElbowGap` below it, as an elbow stops short of one.
            let x = geometry.childTrunkX(projectLeading: projectLeading)
            path.move(to: CGPoint(x: x, y: elbowY + geometry.glyph / 2 + geometry.elbowGap))
            path.addLine(to: CGPoint(x: x, y: rect.maxY))
        }
        return path
    }

    /// A child's lines (#704): the project trunk on past the run while another top-level row follows, then the children's
    /// trunk with its ├ (another child follows) or rounded └ elbow to the child's glyph.
    private func childPath(in rect: CGRect, trunkContinues: Bool) -> Path {
        var path = Path()
        if trunkContinues {
            let outer = geometry.trunkX(projectLeading: projectLeading)
            path.move(to: CGPoint(x: outer, y: rect.minY))
            path.addLine(to: CGPoint(x: outer, y: rect.maxY))
        }
        let x = geometry.childTrunkX(projectLeading: projectLeading)
        let end = geometry.childElbowEnd(projectLeading: projectLeading)
        let radius = geometry.elbowRadius
        path.move(to: CGPoint(x: x, y: rect.minY))
        if isLast {
            path.addLine(to: CGPoint(x: x, y: elbowY - radius))
            path.addQuadCurve(to: CGPoint(x: x + radius, y: elbowY), control: CGPoint(x: x, y: elbowY))
        } else {
            path.addLine(to: CGPoint(x: x, y: rect.maxY))
            path.move(to: CGPoint(x: x, y: elbowY))
        }
        path.addLine(to: CGPoint(x: end, y: elbowY))
        return path
    }

    private func topPath(in rect: CGRect) -> Path {
        let x = geometry.trunkX(projectLeading: projectLeading)
        let end = geometry.elbowEnd(projectLeading: projectLeading)
        let radius = geometry.elbowRadius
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
    let nesting: SidebarTreeNesting
    /// The title line's middle; nil = the Mac's fixed `SidebarMetrics.sessionElbowY`.
    var elbowY: CGFloat?
    @Environment(\.sidebarGeometry) private var geometry

    var body: some View {
        SidebarTreeElbow(
            projectLeading: projectLeading, isLast: isLast, elbowY: elbowY ?? SidebarMetrics.sessionElbowY, nesting: nesting,
            geometry: geometry
        )
            // Butt caps: a round one reaches into the next row, a darker dot where the translucent strokes overlap.
            .stroke(Color.secondary.opacity(SidebarMetrics.treeLineOpacity), style: StrokeStyle(lineWidth: SidebarMetrics.treeLineWidth, lineCap: .butt))
            .accessibilityHidden(true)
    }
}

/// The trunk's first piece, under a project header's tile: flush from the tile's bottom to the header's bottom edge.
struct SidebarTrunkStub: View {
    let projectLeading: CGFloat
    let height: CGFloat
    @Environment(\.sidebarGeometry) private var geometry

    var body: some View {
        // Stroked as the rows' trunk is: a filled rectangle snaps to other pixels at 3x, a visible step under the tile.
        VerticalLine(x: geometry.trunkX(projectLeading: projectLeading))
            .stroke(Color.secondary.opacity(SidebarMetrics.treeLineOpacity), lineWidth: SidebarMetrics.treeLineWidth)
            .frame(height: max(0, height))
            .accessibilityHidden(true)
    }
}

private struct VerticalLine: Shape {
    let x: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX + x, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.minX + x, y: rect.maxY))
        return path
    }
}

/// How a collapsed project's rollup shows (#894): the count and a dot for the worst state, colour AND the wording in the
/// tooltip and label (never colour alone). Pure, so it is tested without drawing.
struct SidebarRollupStyle: Equatable {
    enum Tone: Equatable { case orange, red, purple, teal }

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
        case .handoff?: .teal
        case nil: nil
        }
    }

    var color: Color? {
        switch dot {
        case .orange?: .statusWaiting
        case .red?: .statusError
        case .purple?: .purple
        case .teal?: .teal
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
