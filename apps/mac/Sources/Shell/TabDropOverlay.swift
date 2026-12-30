import Observation
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// How a drop overlay piece changes: the first show fades in, a move to another zone slides, a hide fades out (#265).
enum TabDropMotion {
    enum Change: Equatable { case appear, slide, disappear, none }

    static func change<Value: Equatable>(from old: Value?, to new: Value?) -> Change {
        switch (old, new) {
        case (nil, nil): .none
        case (nil, _): .appear
        case (_, nil): .disappear
        case let (old?, new?): old == new ? .none : .slide
        }
    }

    /// The animation for `change`; Reduce Motion snaps (nil).
    static func animation(for change: Change, reduceMotion: Bool) -> Animation? {
        switch change {
        case .appear: Motion.dropAppear(reduceMotion: reduceMotion)
        case .slide: Motion.dropSlide(reduceMotion: reduceMotion)
        case .disappear: Motion.dropDisappear(reduceMotion: reduceMotion)
        case .none: nil
        }
    }
}

/// The tab drag overlay over a workspace's regions (#265): one tinted rect (with its pill label) over the region the tab
/// would land in; over a collapsed region's drop area that is the rect it opens at, labelled "(opens)". Never takes a
/// click or a drop (the drop destinations below it decide). Laid out in `TabDropFrames.space` (the region row it
/// overlays). Reads only the frames; the per-pointer `scene.tabDrag` is read by the tint leaf.
struct TabDropOverlay: View {
    let scene: SceneModel
    let frames: TabDropFrames
    let layout: SessionLayout
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TabDropTintLayer(scene: scene, frames: frames, layout: layout, reduceMotion: reduceMotion)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .allowsHitTesting(false)
    }
}

/// The tint leaf: the only overlay view reading `scene.tabDrag`, so a pointer update re-renders just this. Its shown
/// tint changes through `TabDropMotion` (fade in, slide between zones, fade out).
private struct TabDropTintLayer: View {
    let scene: SceneModel
    let frames: TabDropFrames
    let layout: SessionLayout
    let reduceMotion: Bool
    @State private var shown: TabDropTint?

    var body: some View {
        let tint = tint
        ZStack(alignment: .topLeading) {
            if let shown {
                TabDropTintRect(tint: shown)
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onChange(of: tint, initial: true) { _, new in
            let change = TabDropMotion.change(from: shown, to: new)
            guard change != .none else { return }
            withAnimation(TabDropMotion.animation(for: change, reduceMotion: reduceMotion)) { shown = new }
        }
    }
}

extension TabDropTintLayer {
    /// The frames are read during a tab drag only (#1676): they change with every step of a region's resize.
    private var tint: TabDropTint? {
        guard let target = scene.tabDrag?.target else { return nil }
        let geometry = frames.geometry(for: layout)
        return Self.card(TabDropPresentation.tint(for: target, in: geometry), in: geometry)
    }

    /// The tint over exactly the region's card (#1501): main's hit rect also holds the gutter above a shown bottom
    /// region (its resize handle), which the card leaves out.
    static func card(_ tint: TabDropTint?, in geometry: TabDropGeometry) -> TabDropTint? {
        guard let tint, tint.region == .main, let bottom = geometry.bottom else { return tint }
        var rect = tint.rect
        rect.size.height = max(0, bottom.minY - RegionCard.gutter - rect.minY)
        return TabDropTint(region: tint.region, rect: rect, label: tint.label)
    }
}

/// The resulting region's card: accent 25% fill, 2pt accent border, the card's corners, a centred pill naming the move.
private struct TabDropTintRect: View {
    let tint: TabDropTint

    var body: some View {
        let shape = RegionCard.shape
        Text(tint.label)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.vertical, 5)
            .padding(.horizontal, 12)
            .background(Color.accentColor, in: .capsule)
            .frame(width: max(0, tint.rect.width), height: max(0, tint.rect.height))
            .background(Color.accentColor.opacity(0.25), in: shape)
            // 2 pt inside: a concentric shape has no `strokeBorder`, so twice the line, its outer half clipped off.
            .overlay { shape.stroke(Color.accentColor, lineWidth: 4).clipShape(shape) }
            .offset(x: tint.rect.minX, y: tint.rect.minY)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("tab-drop-tint")
    }
}

// MARK: Tab bar and toggle feedback

/// A tab bar's live frames in workspace coordinates (#265), for its insertion line and for the slot of a release
/// redirected to it. Both go through `insertionSlot`, so the line always marks where the drop lands.
@MainActor @Observable
final class TabBarFrames {
    /// The tab bar's row (its scroll view).
    var bar: CGRect = .zero
    /// Each tab's frame (scrolled position included), only for the tab bar's current tabs (`keep`).
    var tabs: [Surface: CGRect] = [:]

    func set(_ frame: CGRect, for surface: Surface) {
        if tabs[surface] != frame { tabs[surface] = frame }
    }

    /// Drops the frames of tabs no longer in the tab bar (closed or moved away).
    func keep(_ surfaces: [Surface]) {
        guard tabs.keys.contains(where: { !surfaces.contains($0) }) else { return }
        tabs = tabs.filter { surfaces.contains($0.key) }
    }

    /// The one slot rule: where a tab dropped at `pointerX` (workspace) lands among `surfaces` (midpoints over the live
    /// tab frames, `TabDropPresentation.insertionSlot`); never before a workspace's Overview.
    func insertionSlot(pointerX: CGFloat, surfaces: [Surface], source: Surface) -> TabInsertionSlot {
        let tabs = surfaces.filter { $0 != .overview }.compactMap { surface in self.tabs[surface].map { (surface, $0) } }
        let overview = surfaces.contains(.overview) ? self.tabs[.overview] : nil
        return TabDropPresentation.insertionSlot(
            pointerX: pointerX, tabs: tabs, source: source, gap: Spacing.xs, emptyX: overview.map { $0.maxX + Spacing.xs / 2 } ?? bar.minX + Spacing.m
        )
    }

    /// The insertion line's slot: only while `drag` targets this tab bar from another region. On its own tab bar SwiftUI's
    /// reorder opens a gap at its slot, so a line there would be a second, competing cue.
    func lineSlot(for drag: TabDragState?, region: LayoutRegion, surfaces: [Surface]) -> TabInsertionSlot? {
        guard let drag, drag.target == .tabBar(region), drag.sourceRegion != region, let pointer = drag.pointer else {
            return nil
        }
        return insertionSlot(pointerX: pointer.x, surfaces: surfaces, source: drag.surface)
    }
}

/// The 2pt accent line at the slot a dragged tab from another region would land in, while the drag targets this tab bar
/// (the tint hides then). Fades in/out and slides through `TabDropMotion`. Leaf: the tab bar itself never reads the drag.
struct TabInsertionLine: View {
    let scene: SceneModel
    let region: LayoutRegion
    let surfaces: [Surface]
    let frames: TabBarFrames
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown: CGFloat?

    var body: some View {
        let x = slotX
        ZStack(alignment: .topLeading) {
            if let shown {
                RoundedRectangle(cornerRadius: 1)
                    .fill(Color.accentColor)
                    .frame(width: 2, height: max(0, frames.bar.height - 8))
                    .offset(x: shown - 1, y: 4)
                    .transition(.opacity)
                    .accessibilityElement()
                    .accessibilityLabel("Insertion point")
                    .accessibilityIdentifier("tab-drop-insertion")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .allowsHitTesting(false)
        .onChange(of: x, initial: true) { _, new in
            let change = TabDropMotion.change(from: shown, to: new)
            guard change != .none else { return }
            withAnimation(TabDropMotion.animation(for: change, reduceMotion: reduceMotion)) { shown = new }
        }
    }

    /// The line's x in the bar, nil unless a drag from another region targets this tab bar.
    private var slotX: CGFloat? {
        guard let slot = frames.lineSlot(for: scene.tabDrag, region: region, surfaces: surfaces) else {
            return nil
        }
        let bar = frames.bar
        return min(max(slot.x - bar.minX, 1), max(1, bar.width - 1))
    }
}

/// Dims the dragged tab to 35% while its drag lasts. Reads `scene.draggedTab` (begin/end only).
struct TabDragSourceDim: ViewModifier {
    let scene: SceneModel
    let surface: Surface
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let isSource = scene.draggedTab == surface
        content
            .opacity(isSource ? 0.35 : 1)
            .animation(Motion.toggle(reduceMotion: reduceMotion), value: isSource)
    }
}

/// The accent ring and soft glow on a collapsed region's toolbar toggle while a dragged tab hovers it.
struct ToggleDropRing: View {
    let scene: SceneModel
    let region: LayoutRegion
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let isTarget = scene.tabDrag?.target == .toggle(region)
        let shape = RoundedRectangle(cornerRadius: 7)
        ZStack {
            if isTarget {
                shape
                    .fill(Color.accentColor.opacity(0.12))
                    .overlay { shape.strokeBorder(Color.accentColor, lineWidth: 1.5) }
                    .shadow(color: Color.accentColor.opacity(0.45), radius: 4)
                    .padding(-3)
                    .transition(.opacity)
            }
        }
        .animation(
            TabDropMotion.animation(for: isTarget ? .appear : .disappear, reduceMotion: reduceMotion), value: isTarget
        )
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
