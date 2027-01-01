import CoreGraphics

/// Where a drawn Mac session row's parts sit (#1715), in the row's own top-left coordinates: the same places
/// `SidebarSessionRowView` gives them (`SidebarMetrics`). Pure, so the row's geometry is tested without a view.
struct SidebarSessionRowLayout: Equatable, Sendable {
    /// The state glyph's square, at the tree's elbow.
    let glyph: CGRect
    /// The title as drawn: its natural width, cut to the room left of the trailing items.
    let title: CGRect
    /// The ↗ to a parent in another project.
    let parentMarker: CGRect?
    /// A collapsed parent's count and dot.
    let rollup: CGRect?
    /// The children's disclosure chevron.
    let childrenToggle: CGRect?
    /// The pending approval's tool and buttons, under the title line.
    let approval: CGRect?
    let height: CGFloat

    /// `titleWidth`, `rollupWidth`: their natural widths. `approvalHeight`: nil without a pending approval.
    init(
        width: CGFloat, leadingInset: CGFloat, titleWidth: CGFloat, trailing: [SidebarRowStyle.TrailingItem],
        rollupWidth: CGFloat = 0, approvalHeight: CGFloat? = nil
    ) {
        let lineY = SidebarMetrics.sessionRowVerticalPadding
        let lineHeight = SidebarMetrics.sessionLineHeight
        let centre = SidebarMetrics.gutterCentre(textInset: leadingInset)
        glyph = CGRect(
            x: centre - SidebarMetrics.glyph / 2, y: SidebarMetrics.sessionElbowY - SidebarMetrics.glyph / 2,
            width: SidebarMetrics.glyph, height: SidebarMetrics.glyph)

        // From the trailing edge inwards: the chevron, the count, the ↗, each with its leading gap.
        var right = width - SidebarMetrics.sessionTrailingPadding
        func slot(_ slotWidth: CGFloat, gap: CGFloat) -> CGRect {
            let rect = CGRect(x: right - slotWidth, y: lineY, width: slotWidth, height: lineHeight)
            right = rect.minX - gap
            return rect
        }
        childrenToggle = trailing.contains(.childrenToggle) ? slot(SidebarMetrics.glyph, gap: Spacing.xs) : nil
        rollup = trailing.contains(.childrenRollup) && rollupWidth > 0 ? slot(rollupWidth, gap: Spacing.s) : nil
        parentMarker = trailing.contains(.parentMarker) ? slot(SidebarMetrics.glyph, gap: Spacing.xs) : nil
        title = CGRect(x: leadingInset, y: lineY, width: max(0, min(titleWidth, right - leadingInset)), height: lineHeight)

        let contentBottom: CGFloat
        if let approvalHeight {
            let rect = CGRect(
                x: leadingInset, y: lineY + lineHeight + SidebarMetrics.lineSpacing,
                width: max(0, width - leadingInset - SidebarMetrics.sessionTrailingPadding), height: approvalHeight)
            approval = rect
            contentBottom = rect.maxY
        } else {
            approval = nil
            contentBottom = lineY + lineHeight
        }
        height = max(SidebarMetrics.sessionRowHeight, contentBottom + SidebarMetrics.sessionRowVerticalPadding)
    }

    /// The tree's lines behind the row, as `SidebarTreeElbow` draws them: each a run of points, the last elbow rounded.
    enum TreeSegment: Equatable, Sendable {
        case line(from: CGPoint, to: CGPoint)
        /// A quarter turn from the trunk into the elbow: `from` on the trunk, `to` on the elbow's line.
        case corner(from: CGPoint, to: CGPoint, control: CGPoint)
    }

    static func tree(_ tree: SidebarTreePosition, height: CGFloat) -> [TreeSegment] {
        let elbowY = SidebarMetrics.sessionElbowY
        let radius = SidebarMetrics.treeElbowRadius
        /// A trunk at `x` with its ├ or └ to `end`.
        func elbow(x: CGFloat, end: CGFloat) -> [TreeSegment] {
            if tree.isLast {
                return [
                    .line(from: CGPoint(x: x, y: 0), to: CGPoint(x: x, y: elbowY - radius)),
                    .corner(from: CGPoint(x: x, y: elbowY - radius), to: CGPoint(x: x + radius, y: elbowY), control: CGPoint(x: x, y: elbowY)),
                    .line(from: CGPoint(x: x + radius, y: elbowY), to: CGPoint(x: end, y: elbowY)),
                ]
            }
            return [
                .line(from: CGPoint(x: x, y: 0), to: CGPoint(x: x, y: height)),
                .line(from: CGPoint(x: x, y: elbowY), to: CGPoint(x: end, y: elbowY)),
            ]
        }
        let leading = tree.projectLeading
        let trunk = SidebarMetrics.trunkX(projectLeading: leading)
        let childTrunk = SidebarMetrics.childTrunkX(projectLeading: leading)
        switch tree.nesting {
        case .child(let trunkContinues):
            let outer: [TreeSegment] = trunkContinues ? [.line(from: CGPoint(x: trunk, y: 0), to: CGPoint(x: trunk, y: height))] : []
            return outer + elbow(x: childTrunk, end: SidebarMetrics.childElbowEnd(projectLeading: leading))
        case .top, .parent:
            var segments = elbow(x: trunk, end: leading + SidebarMetrics.sessionGlyphIndent - SidebarMetrics.treeElbowGap)
            if tree.nesting == .parent {
                // The children's trunk leaves the parent's glyph `treeElbowGap` below it.
                segments.append(.line(
                    from: CGPoint(x: childTrunk, y: elbowY + SidebarMetrics.glyph / 2 + SidebarMetrics.treeElbowGap),
                    to: CGPoint(x: childTrunk, y: height)))
            }
            return segments
        }
    }
}
