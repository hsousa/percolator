import CoreGraphics
import Observation
import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// Makes a collapsed region's toolbar toggle a tab drop target (#265): hovering it targets `.toggle(region)` (it sits
/// outside the workspace's coordinates, so it reports itself), a drop moves the tabs there. Off while the region shows.
struct ToggleDropTarget: ViewModifier {
    let region: LayoutRegion
    let isEnabled: Bool
    let drop: (_ items: [TabDragPayload], _ region: LayoutRegion) -> Void
    let scene: SceneModel

    func body(content: Content) -> some View {
        content
            // The ring is its own leaf (it reads the drag), so pointer updates never re-run this body.
            .overlay { ToggleDropRing(scene: scene, region: region) }
            .dropDestination(for: TabDragPayload.self, isEnabled: isEnabled) { items, _ in drop(items, region) }
            .onDropSessionUpdated { session in
                guard isEnabled else { return }
                switch session.phase {
                case .entering, .active: scene.hoverTabDrag(.toggle(region))
                case .exiting: if scene.tabDrag?.target == .toggle(region) { scene.hoverTabDrag(nil) }
                default: break
                }
            }
    }
}

/// Live frames of one workspace's regions in its coordinate space (`space`, the region row), kept by
/// `SessionWorkspaceView` as they change, for the tab drag's hit test and overlay (#265). Not read by any `body`
/// except `TabDropOverlay`'s and `PaletteLandingOverlay`'s, so a resize re-renders nothing else.
@MainActor @Observable
final class TabDropFrames {
    /// The workspace's coordinate space: every frame, drop location and `TabDragState.pointer` is in it.
    nonisolated static let space = "workspace-row"
    /// Tab bar height (`TabBar`).
    nonisolated static let stripHeight: CGFloat = 32

    /// The whole workspace (main column + side region).
    var row: CGRect = .zero
    /// The main column (main region + bottom region).
    var column: CGRect = .zero
    /// The bottom region's last frame; used only while the layout shows it.
    var bottom: CGRect = .zero
    /// The side region's last frame; used only while the layout shows it.
    var side: CGRect = .zero
    /// Each shown tab bar's tab frames, for the slot of a release redirected to another region's tab bar (#265). Read only
    /// in drop callbacks, so not observed.
    @ObservationIgnored var tabBars: [LayoutRegion: TabBarFrames] = [:]

    func geometry(for layout: SessionLayout) -> TabDropGeometry {
        Self.geometry(row: row, column: column, bottom: bottom, side: side, layout: layout)
    }

    /// Each shown region's card (#1502): `geometry` with main's gutter above the bottom region left out.
    func cards(for layout: SessionLayout) -> [LayoutRegion: CGRect] {
        let geometry = geometry(for: layout)
        var cards = [LayoutRegion.main: geometry.main]
        if geometry.bottom != nil { cards[.main]?.size.height = max(0, geometry.main.height - RegionCard.gutter) }
        cards[.bottom] = geometry.bottom
        cards[.side] = geometry.side
        return cards
    }

    /// The bottom region's height in a column of `total` points (`SessionWorkspaceView` sizes it with this too).
    static func panelHeight(fraction: Double, total: CGFloat) -> CGFloat { max(80, total * fraction) }

    /// The hit-test geometry: hidden regions use their would-be rects (bottom across the column at its fraction, side at
    /// the trailing edge at its `SideRegionWidth`). Toolbar toggles are not in this space: they report themselves
    /// (`SceneModel.hoverTabDrag`), so the geometry has none.
    static func geometry(row: CGRect, column: CGRect, bottom: CGRect, side: CGRect, layout: SessionLayout) -> TabDropGeometry {
        let shownBottom = layout.bottomCollapsed ? nil : bottom
        let shownSide = layout.sideCollapsed ? nil : side
        var main = column
        if let shownBottom { main.size.height = max(0, shownBottom.minY - column.minY) }
        let bottomHeight = panelHeight(fraction: layout.bottomFraction, total: column.height)
        let resultBottom = shownBottom
            ?? CGRect(x: column.minX, y: column.maxY - bottomHeight, width: column.width, height: bottomHeight)
        let sideWidth = SideRegionWidth.width(fraction: layout.sideFraction, total: row.width)
        let resultSide = shownSide ?? CGRect(x: row.maxX - sideWidth, y: row.minY, width: sideWidth, height: row.height)
        return TabDropGeometry(
            main: main, bottom: shownBottom, side: shownSide, resultBottom: resultBottom, resultSide: resultSide,
            stripHeight: stripHeight, bottomToggle: nil, sideToggle: nil, container: row
        )
    }
}

extension TabDropFrames {
    /// Whether a drop session exiting at `point` (workspace coordinates) left the workspace (up into the toolbar, out of
    /// the window) rather than onto another destination inside it, which reports the pointer next.
    nonisolated static func leavesWorkspace(at point: CGPoint, row: CGRect) -> Bool {
        !row.insetBy(dx: 1, dy: 1).contains(point)
    }
}

/// The drop handlers' glue (#265): every handler routes through `TabDropRouting.moves` with the window's latch.
@MainActor
enum TabDrop {
    /// Routes a drop of `items` on `target` in `session` and sends its moves; ends the window's drag.
    static func drop(
        _ items: [TabDragID], on target: TabDropTarget, before: TabDragID?, session: Session, scene: SceneModel,
        actions: WorkspaceActions
    ) {
        defer { scene.endTabDrag() }
        let moves = TabDropRouting.moves(
            items, on: target, before: before, session: session.id, layout: session.effectiveLayout,
            claim: scene.claimTabDrop
        )
        guard !moves.isEmpty else { return }
        Task { await actions.perform(moves, in: session) }
    }
}
