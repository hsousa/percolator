import SwiftUI

/// The sidebar's sizes. The project header and the session rows use the same constants, so a session's title starts
/// exactly where its project's name does (`sessionTextInset`): the hierarchy reads from the tile and the indent alone.
public enum SidebarMetrics {
    /// The project tile, in both header modes, so the project name never moves when the header changes mode.
    public static let tile: CGFloat = 30
    public static let tileCornerRadius: CGFloat = 8
    /// The hairline around a project image.
    public static let tileHairline: CGFloat = 1
    public static let headerHorizontalPadding: CGFloat = Spacing.s
    /// A group member's header leading padding (#304): the tile sits inset from the group header's folder glyph.
    public static let memberProjectLeading: CGFloat = headerHorizontalPadding
    /// A top-level (ungrouped) project header's leading padding (#304): its tile's left edge lines up with a group
    /// header's folder glyph, drawn at the group row's leading edge (#589; VM screenshot on macOS 27, `SidebarGroupsUITests`).
    public static let topLevelProjectLeading: CGFloat = 0
    /// Where a session row's text starts: the header's padding, its tile and the gap before the project name.
    public static let sessionTextInset: CGFloat = sessionTextInset(projectLeading: headerHorizontalPadding)

    /// Where a session row's text starts under a project header with `projectLeading` padding: in line with its name.
    public static func sessionTextInset(projectLeading: CGFloat) -> CGFloat { projectLeading + tile + Spacing.m }
    /// The x a session row's state glyph is centred on (#589): the middle of the gutter under its project's tile, from the
    /// row's text inset (`sessionTextInset(projectLeading:)`).
    public static func gutterCentre(textInset: CGFloat) -> CGFloat { textInset - Spacing.m - tile / 2 }
    /// The state glyph's square; the unread dot inside it.
    public static let glyph: CGFloat = 14
    public static let unreadDot: CGFloat = 9
    public static let spinnerLineWidth: CGFloat = 2
    /// Gap between a row's title line and its subtitle.
    public static let lineSpacing: CGFloat = 2
    /// Below this row width the approval buttons go under the tool name instead of beside it.
    public static let approvalWrapWidth: CGFloat = 220
    /// The selected row's fill (`SidebarSelectionBackground`): corner radius and side inset, as the native highlight.
    public static let selectionCornerRadius: CGFloat = 10
    public static let selectionInset: CGFloat = 8
    /// Accent wash behind the selected row (active window), the ring on an attention row, and the grey wash of an
    /// inactive window.
    public static let selectionFillOpacity: Double = 0.16
    public static let selectionRingOpacity: Double = 0.45
    public static let selectionRing: CGFloat = 1
    public static let inactiveSelectionOpacity: Double = 0.2
}

/// The parts of a sidebar row whose frames the layout tests read (anchors only: nothing is measured at run time).
enum SidebarLayoutPart: Hashable, Sendable {
    case title, subtitle, tile, glyph, slot, tasks, workspace, approvalTool, approvalButtons
}

struct SidebarLayoutAnchors: PreferenceKey {
    static let defaultValue: [SidebarLayoutPart: Anchor<CGRect>] = [:]
    static func reduce(value: inout [SidebarLayoutPart: Anchor<CGRect>], nextValue: () -> [SidebarLayoutPart: Anchor<CGRect>]) {
        value.merge(nextValue()) { $1 }
    }
}

extension View {
    func sidebarAnchor(_ part: SidebarLayoutPart) -> some View {
        // Merges, so a part inside another part (the workspace icon in the subtitle) keeps its own anchor.
        transformAnchorPreference(key: SidebarLayoutAnchors.self, value: .bounds) { $0[part] = $1 }
    }
}
