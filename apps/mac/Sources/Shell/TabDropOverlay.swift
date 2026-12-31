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

/// The one look of a region about to take a tab: its card's shape at `rect` filled and edged in the accent colour.
struct RegionTint: ViewModifier {
    enum Strength {
        /// The person is choosing the place: a tab drag, or ⇥ in Open….
        case strong
        /// Only says where Open… would put the tab.
        case subtle

        var fill: Double { self == .strong ? 0.25 : 0.07 }
        var edge: Double { self == .strong ? 1 : 0.45 }
        var line: CGFloat { self == .strong ? 2 : 1 }
    }

    let rect: CGRect
    let strength: Strength

    func body(content: Content) -> some View {
        let shape = RegionCard.shape
        content
            .frame(width: max(0, rect.width), height: max(0, rect.height))
            .background(Color.accentColor.opacity(strength.fill), in: shape)
            // Inside the shape: a concentric one has no `strokeBorder`, so twice the line, its outer half clipped off.
            .overlay { shape.stroke(Color.accentColor.opacity(strength.edge), lineWidth: strength.line * 2).clipShape(shape) }
            .offset(x: rect.minX, y: rect.minY)
    }
}

/// Where the tab chosen in this window's Open… palette lands: that region's card tinted behind the palette, or a collapsed
/// region's would-be rect. Subtle until ⇥ changes the place, then a tab drag's tint, without its pill (the palette's chip
/// names the place, and the panel would cover it). Reads the frames only while it shows (#1676).
struct PaletteLandingOverlay: View {
    let scene: SceneModel
    let sessionID: SessionID
    let frames: TabDropFrames
    let layout: SessionLayout
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown: Mark?

    struct Mark: Equatable {
        let region: LayoutRegion
        let rect: CGRect
        let isPicked: Bool
    }

    /// Nil without an Open… palette over this session (the window can show another one meanwhile).
    static func mark(palette: PaletteModel?, sessionID: SessionID, frames: TabDropFrames, layout: SessionLayout) -> Mark? {
        guard let palette, palette.context.session == sessionID, let landing = palette.landing else { return nil }
        let geometry = frames.geometry(for: layout)
        guard let tint = TabDropTintLayer.card(TabDropPresentation.tint(for: .body(landing.region), in: geometry), in: geometry) else { return nil }
        return Mark(region: landing.region, rect: tint.rect, isPicked: landing.isPicked)
    }

    var body: some View {
        let mark = Self.mark(palette: scene.palette, sessionID: sessionID, frames: frames, layout: layout)
        ZStack(alignment: .topLeading) {
            if let shown {
                Color.clear
                    .modifier(RegionTint(rect: shown.rect, strength: shown.isPicked ? .strong : .subtle))
                    .accessibilityElement()
                    .accessibilityLabel(shown.isPicked ? "Opens here" : "Would open here")
                    .accessibilityIdentifier("palette-landing-\(shown.region.rawValue)")
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .allowsHitTesting(false)
        .onChange(of: mark, initial: true) { _, new in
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
        Text(tint.label)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.vertical, 5)
            .padding(.horizontal, 12)
            .background(Color.accentColor, in: .capsule)
            .modifier(RegionTint(rect: tint.rect, strength: .strong))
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
