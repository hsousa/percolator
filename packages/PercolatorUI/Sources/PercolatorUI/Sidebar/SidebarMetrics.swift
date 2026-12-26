import SwiftUI

/// The sidebar's sizes (#894 full tree). A project header is tile + name (`nameInset`); its sessions hang off a trunk from
/// the tile's centre, each glyph `sessionGlyphIndent` right of the tile's leading edge, its title one `nameGap` after
/// the glyph: the glyph → title gap is the tile → name gap.
public enum SidebarMetrics {
    /// The project tile, 26pt.
    public static let tile: CGFloat = 26
    public static let tileCornerRadius: CGFloat = 7
    /// The macOS body font's size: what the Mac tile's symbol draws at (`SidebarGeometry.mac`).
    static let tileSymbolSize: CGFloat = 13
    /// The hairline around a project image.
    public static let tileHairline: CGFloat = 1
    public static let headerHorizontalPadding: CGFloat = Spacing.s
    /// A session row's trailing padding: small, so a title gets the room (the header keeps `headerHorizontalPadding`).
    public static let sessionTrailingPadding: CGFloat = Spacing.xxs
    /// Tile → name and glyph → title.
    public static let nameGap: CGFloat = 10
    /// A group member's header leading padding: none, as a top-level project's (a member is told apart by the group's
    /// header above it, not by an indent).
    public static let memberProjectLeading: CGFloat = 0
    /// A top-level (ungrouped) project header's leading padding (#304): its tile's left edge lines up with a group
    /// header's label, drawn at the group row's leading edge (#589; VM screenshot on macOS 27, `SidebarGroupsUITests`).
    public static let topLevelProjectLeading: CGFloat = 0
    /// A session glyph's leading edge, from its project tile's leading edge.
    public static let sessionGlyphIndent: CGFloat = 25
    /// Where a session row's text starts: the glyph's square (`sessionGlyphIndent`) and the gap before the title.
    public static let sessionTextInset: CGFloat = sessionTextInset(projectLeading: headerHorizontalPadding)

    /// Where a project header's name starts under `projectLeading` padding.
    public static func nameInset(projectLeading: CGFloat) -> CGFloat { projectLeading + tile + nameGap }
    /// Where a session row's text starts under a project header with `projectLeading` padding.
    public static func sessionTextInset(projectLeading: CGFloat) -> CGFloat {
        projectLeading + sessionGlyphIndent + glyph + nameGap
    }
    /// The x a session row's state glyph is centred on, from the row's text inset (`sessionTextInset(projectLeading:)`).
    public static func gutterCentre(textInset: CGFloat) -> CGFloat { textInset - nameGap - glyph / 2 }
    /// The tree trunk's x: the middle of the project tile.
    public static func trunkX(projectLeading: CGFloat) -> CGFloat { projectLeading + tile / 2 }
    /// A child row steps in under its parent by this much (#704, ADR 0012: one level only).
    public static let childIndent: CGFloat = 22
    /// Where a child row's text starts under a project header with `projectLeading` padding.
    public static func childTextInset(projectLeading: CGFloat) -> CGFloat { sessionTextInset(projectLeading: projectLeading) + childIndent }
    /// The x the children's trunk runs at: the middle of the parent's state glyph.
    public static func childTrunkX(projectLeading: CGFloat) -> CGFloat {
        gutterCentre(textInset: sessionTextInset(projectLeading: projectLeading))
    }
    /// Where a child's elbow stops: `treeElbowGap` short of the child's glyph.
    public static func childElbowEnd(projectLeading: CGFloat) -> CGFloat {
        gutterCentre(textInset: childTextInset(projectLeading: projectLeading)) - glyph / 2 - treeElbowGap
    }
    /// The tree lines' stroke and the radius of the last elbow's corner.
    public static let treeLineWidth: CGFloat = 1
    public static let treeElbowRadius: CGFloat = 5
    public static let treeLineOpacity: Double = 0.35
    /// The elbow stops this short of the glyph.
    public static let treeElbowGap: CGFloat = 3
    /// A session row: the title line's height, the padding above and below it (the row is `sessionRowHeight` at least,
    /// the sidebar's own row floor), so the elbow's y is the same in every row: `sessionElbowY`.
    public static let sessionLineHeight: CGFloat = 20
    public static let sessionRowVerticalPadding: CGFloat = 6
    public static var sessionRowHeight: CGFloat { sessionLineHeight + 2 * sessionRowVerticalPadding }
    public static var sessionElbowY: CGFloat { sessionRowVerticalPadding + sessionLineHeight / 2 }
    /// A project header's padding above and below its tile, inside the row (the trunk stub fills the bottom one).
    public static let headerVerticalPadding: CGFloat = Spacing.s
    /// The state glyph's square; the unread dot inside it.
    public static let glyph: CGFloat = 14
    /// The circle behind a row's control under the pointer, a tab's close button's size. Wider than its slot (`glyph`): it
    /// moves nothing.
    static let hoverCircle: CGFloat = 18
    public static let spinnerLineWidth: CGFloat = 2
    /// Gap between a row's title line and its subtitle.
    public static let lineSpacing: CGFloat = 2
    /// Below this row width the approval buttons go under the tool name instead of beside it.
    public static let approvalWrapWidth: CGFloat = 220
    /// The selected row's fill (`SidebarSelectionBackground`): corner radius and side inset, as the native highlight.
    public static let selectionCornerRadius: CGFloat = 10
    public static let selectionInset: CGFloat = 8
    /// Accent wash behind the selected row (active window) and the grey wash of an inactive window.
    public static let selectionFillOpacity: Double = 0.16
    public static let inactiveSelectionOpacity: Double = 0.2
}

/// The parts of a sidebar row whose frames the layout tests read (anchors only: nothing is measured at run time).
enum SidebarLayoutPart: Hashable, Sendable {
    case title, tile, glyph, approvalTool, approvalButtons, collapse, childrenToggle, parentMarker
}

struct SidebarLayoutAnchors: PreferenceKey {
    static let defaultValue: [SidebarLayoutPart: Anchor<CGRect>] = [:]
    static func reduce(value: inout [SidebarLayoutPart: Anchor<CGRect>], nextValue: () -> [SidebarLayoutPart: Anchor<CGRect>]) {
        value.merge(nextValue()) { $1 }
    }
}

extension View {
    func sidebarAnchor(_ part: SidebarLayoutPart) -> some View {
        // Merges, so a part inside another part keeps its own anchor.
        transformAnchorPreference(key: SidebarLayoutAnchors.self, value: .bounds) { $0[part] = $1 }
    }
}
