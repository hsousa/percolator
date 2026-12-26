import SwiftUI

/// The sidebar rows' sizes for one kind of host: `mac` (the default, `SidebarMetrics`, compact and fixed) or `touch`
/// (iOS, #976: taller rows, bigger tile and glyph, following Dynamic Type). A host sets it with
/// `.environment(\.sidebarGeometry, …)` and computes its rows' insets from the same value.
public struct SidebarGeometry: Equatable, Sendable {
    public var tile: CGFloat
    public var tileCornerRadius: CGFloat
    /// The tile's symbol; nil = the body font (the Mac's).
    public var tileSymbolSize: CGFloat?
    public var glyph: CGFloat
    /// The project tile's distance from the row's leading edge.
    public var projectLeading: CGFloat
    public var headerTrailingPadding: CGFloat
    public var sessionTrailingPadding: CGFloat
    /// Tile → name.
    public var nameGap: CGFloat
    /// Glyph → title.
    public var titleGap: CGFloat
    /// A session glyph's leading edge, from its project tile's leading edge.
    public var sessionGlyphIndent: CGFloat
    public var childIndent: CGFloat
    public var elbowRadius: CGFloat
    public var elbowGap: CGFloat
    public var headerMinHeight: CGFloat
    public var headerVerticalPadding: CGFloat
    public var sessionMinHeight: CGFloat
    public var sessionVerticalPadding: CGFloat
    /// The title line's height; nil = the text's own, and the tree's elbow follows the title wherever it lands.
    public var sessionLineHeight: CGFloat?
    /// The children disclosure's target; nil = the glyph's width by the title line.
    public var toggleTarget: CGFloat?
    /// The idle ring in the tertiary label colour rather than as faint as the tree lines.
    public var tertiaryIdleRing: Bool
    public var selectionCornerRadius: CGFloat
    public var selectionInset: CGFloat
    /// Where a project header's collapse chevron sits.
    public var collapsePlacement: SidebarCollapsePlacement = .name
    /// A project header's `+` shows at rest, not only on hover or selection (touch has no hover, #1083).
    public var alwaysShowsNewSession = false

    public static let mac = SidebarGeometry(
        tile: SidebarMetrics.tile, tileCornerRadius: SidebarMetrics.tileCornerRadius, tileSymbolSize: nil,
        glyph: SidebarMetrics.glyph, projectLeading: SidebarMetrics.headerHorizontalPadding,
        headerTrailingPadding: SidebarMetrics.headerHorizontalPadding,
        sessionTrailingPadding: SidebarMetrics.sessionTrailingPadding, nameGap: SidebarMetrics.nameGap,
        titleGap: SidebarMetrics.nameGap, sessionGlyphIndent: SidebarMetrics.sessionGlyphIndent,
        childIndent: SidebarMetrics.childIndent, elbowRadius: SidebarMetrics.treeElbowRadius,
        elbowGap: SidebarMetrics.treeElbowGap, headerMinHeight: 0,
        headerVerticalPadding: SidebarMetrics.headerVerticalPadding, sessionMinHeight: SidebarMetrics.sessionRowHeight,
        sessionVerticalPadding: SidebarMetrics.sessionRowVerticalPadding,
        sessionLineHeight: SidebarMetrics.sessionLineHeight, toggleTarget: nil, tertiaryIdleRing: false,
        selectionCornerRadius: SidebarMetrics.selectionCornerRadius, selectionInset: SidebarMetrics.selectionInset
    )

    /// Text scales fully; the tile, glyph and tree columns follow it up to this.
    public static let touchMaxScale: CGFloat = 1.6

    /// `scale`: the body text's size over its default one. Paddings and minimum row heights stay.
    public static func touch(scale: CGFloat) -> SidebarGeometry {
        let k = min(max(scale, 1), touchMaxScale)
        var geometry = SidebarGeometry(
            tile: 28 * k, tileCornerRadius: 8 * k, tileSymbolSize: 15 * k, glyph: 16 * k, projectLeading: 16,
            headerTrailingPadding: 16, sessionTrailingPadding: 16, nameGap: 10, titleGap: 16, sessionGlyphIndent: 34 * k,
            childIndent: 28 * k, elbowRadius: 7, elbowGap: 4, headerMinHeight: 52, headerVerticalPadding: Spacing.m,
            sessionMinHeight: 44, sessionVerticalPadding: 11, sessionLineHeight: nil, toggleTarget: 44, tertiaryIdleRing: true,
            selectionCornerRadius: SidebarMetrics.selectionCornerRadius, selectionInset: SidebarMetrics.selectionInset
        )
        geometry.collapsePlacement = .trailing
        geometry.alwaysShowsNewSession = true
        return geometry
    }

    /// The Mac's tile at `side` points, corner and symbol in proportion, for a tile shown outside the sidebar. Drawn at
    /// that size: a `scaleEffect` would stretch the small tile's pixels (blurry).
    public static func macTile(side: CGFloat) -> SidebarGeometry {
        let k = side / SidebarMetrics.tile
        var geometry = mac
        geometry.tile = side
        geometry.tileCornerRadius = SidebarMetrics.tileCornerRadius * k
        geometry.tileSymbolSize = SidebarMetrics.tileSymbolSize * k
        return geometry
    }

    public func nameInset(projectLeading: CGFloat) -> CGFloat { projectLeading + tile + nameGap }
    /// Where a session row's text starts under a project header with `projectLeading` padding.
    public func sessionTextInset(projectLeading: CGFloat) -> CGFloat { projectLeading + sessionGlyphIndent + glyph + titleGap }
    public func childTextInset(projectLeading: CGFloat) -> CGFloat { sessionTextInset(projectLeading: projectLeading) + childIndent }
    /// The x a session row's state glyph is centred on.
    public func gutterCentre(textInset: CGFloat) -> CGFloat { textInset - titleGap - glyph / 2 }
    /// The tree trunk's x: the middle of the project tile.
    public func trunkX(projectLeading: CGFloat) -> CGFloat { projectLeading + tile / 2 }
    /// The x the children's trunk runs at: the middle of the parent's state glyph.
    public func childTrunkX(projectLeading: CGFloat) -> CGFloat {
        gutterCentre(textInset: sessionTextInset(projectLeading: projectLeading))
    }
    /// Where a top-level row's elbow stops: `elbowGap` short of its glyph.
    public func elbowEnd(projectLeading: CGFloat) -> CGFloat { projectLeading + sessionGlyphIndent - elbowGap }
    public func childElbowEnd(projectLeading: CGFloat) -> CGFloat {
        gutterCentre(textInset: childTextInset(projectLeading: projectLeading)) - glyph / 2 - elbowGap
    }
}

/// A project header's collapse chevron: after its name while hovered or collapsed (a pointer host), or trailing, always
/// there, with a full-size target (touch).
public enum SidebarCollapsePlacement: Equatable, Sendable {
    case name, trailing

    /// Where the chevron shows now, nil for none. `canToggle`: the header was given a toggle (iOS: only with sessions).
    public func shown(canToggle: Bool, hovering: Bool, collapsed: Bool) -> SidebarCollapsePlacement? {
        guard canToggle else { return nil }
        return self == .trailing || hovering || collapsed ? self : nil
    }
}

extension EnvironmentValues {
    @Entry public var sidebarGeometry: SidebarGeometry = .mac
}
