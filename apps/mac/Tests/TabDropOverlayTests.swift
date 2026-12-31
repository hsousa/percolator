import CoreGraphics
import Foundation
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI
import Testing
@testable import Percolator_Dev

@MainActor @Suite(.timeLimit(.minutes(1))) struct TabDropOverlayTests {
    @Test func firstShowFadesInMovesSlideAndHideFadesOut() {
        #expect(TabDropMotion.change(from: Int?.none, to: 1) == .appear)
        #expect(TabDropMotion.change(from: 1, to: 2) == .slide)
        #expect(TabDropMotion.change(from: 2, to: Int?.none) == .disappear)
        #expect(TabDropMotion.change(from: 2, to: 2) == .none)
        #expect(TabDropMotion.change(from: Int?.none, to: Int?.none) == .none)
    }

    @Test func animationsUseTheDropCurves() {
        #expect(TabDropMotion.animation(for: .appear, reduceMotion: false) == .easeInOut(duration: 0.18))
        #expect(TabDropMotion.animation(for: .slide, reduceMotion: false) == .timingCurve(0.16, 1, 0.3, 1, duration: 0.16))
        #expect(TabDropMotion.animation(for: .disappear, reduceMotion: false) == .easeOut(duration: 0.14))
        #expect(TabDropMotion.animation(for: .none, reduceMotion: false) == nil)
    }

    @Test func reduceMotionSnaps() {
        for change in [TabDropMotion.Change.appear, .slide, .disappear, .none] {
            #expect(TabDropMotion.animation(for: change, reduceMotion: true) == nil)
        }
    }

    static func barFrames() -> TabBarFrames {
        let frames = TabBarFrames()
        frames.bar = CGRect(x: 700, y: 0, width: 300, height: 32)
        frames.set(CGRect(x: 712, y: 4, width: 60, height: 24), for: .files)
        frames.set(CGRect(x: 776, y: 4, width: 60, height: 24), for: .terminal(TerminalID(host: HostID(rawValue: "h"), local: "t")))
        return frames
    }

    /// B1 (#265): the insertion line and a release redirected to the tab bar use one slot rule over its live tab frames.
    @Test func theInsertionLineMarksTheSlotARedirectedReleaseUses() throws {
        let frames = Self.barFrames()
        let surfaces = Array(frames.tabs.keys).sorted { (frames.tabs[$0]?.minX ?? 0) < (frames.tabs[$1]?.minX ?? 0) }
        for x: CGFloat in [705, 741, 742, 790, 900] {
            let drag = TabDragState(surface: .diff, sourceRegion: .main, target: .tabBar(.side), pointer: CGPoint(x: x, y: 16))
            let line = try #require(frames.lineSlot(for: drag, region: .side, surfaces: surfaces))
            let release = frames.insertionSlot(pointerX: x, surfaces: surfaces, source: .diff)
            #expect(line == release)
            let tabs = surfaces.compactMap { surface in frames.tabs[surface].map { (surface, $0) } }
            #expect(release == TabDropPresentation.insertionSlot(
                pointerX: x, tabs: tabs, source: .diff, gap: Spacing.xs, emptyX: 700 + Spacing.m))
        }
        #expect(frames.insertionSlot(pointerX: 742, surfaces: surfaces, source: .diff).before == surfaces[1])
    }

    /// #1635: nothing lands before a workspace's Overview; alone, the slot is right after it.
    @Test func noSlotIsBeforeOverview() {
        let frames = Self.barFrames()
        frames.set(CGRect(x: 702, y: 4, width: 60, height: 24), for: .overview)
        frames.set(CGRect(x: 764, y: 4, width: 60, height: 24), for: .files)
        #expect(frames.insertionSlot(pointerX: 701, surfaces: [.overview, .files], source: .diff).before == .files)
        let alone = frames.insertionSlot(pointerX: 701, surfaces: [.overview], source: .diff)
        #expect(alone.before == nil && alone.x == 762 + Spacing.xs / 2)
    }

    /// B1: on the drag's own tab bar SwiftUI's reorder gap is the cue, so no line; nor without a tab bar target or pointer.
    @Test func noInsertionLineOnTheSourceStripOrOffTheStrip() {
        let frames = Self.barFrames()
        let surfaces = Array(frames.tabs.keys)
        let own = TabDragState(surface: .files, sourceRegion: .side, target: .tabBar(.side), pointer: CGPoint(x: 720, y: 16))
        #expect(frames.lineSlot(for: own, region: .side, surfaces: surfaces) == nil)
        let body = TabDragState(surface: .diff, sourceRegion: .main, target: .body(.side), pointer: CGPoint(x: 720, y: 100))
        #expect(frames.lineSlot(for: body, region: .side, surfaces: surfaces) == nil)
        let noPointer = TabDragState(surface: .diff, sourceRegion: .main, target: .tabBar(.side))
        #expect(frames.lineSlot(for: noPointer, region: .side, surfaces: surfaces) == nil)
        #expect(frames.lineSlot(for: nil, region: .side, surfaces: surfaces) == nil)
    }

    @Test func stripFramesKeepOnlyTheTabBarsCurrentTabs() {
        let frames = Self.barFrames()
        frames.keep([.files])
        #expect(Array(frames.tabs.keys) == [.files])
        frames.keep([])
        #expect(frames.tabs.isEmpty)
    }

    /// Open…'s preview: over the landing region's card, only for the session the palette was opened on.
    @Test func thePaletteLandingMarksTheRegionsCard() throws {
        let session = SessionID(host: HostID(rawValue: "h"), local: "s")
        let frames = TabDropFrames()
        frames.row = CGRect(x: 0, y: 0, width: 1000, height: 800)
        frames.column = frames.row
        frames.bottom = CGRect(x: 0, y: 600, width: 1000, height: 200)
        let palette = PaletteModel(
            plugins: [LandingPlugin()], context: PaletteContext(windowHost: .local, hosts: [], session: session), scope: "open")
        let open = SessionLayout(bottomCollapsed: false)
        let main = try #require(PaletteLandingOverlay.mark(palette: palette, sessionID: session, frames: frames, layout: open))
        #expect(main.region == .main && !main.isPicked)
        #expect(main.rect == CGRect(x: 0, y: 0, width: 1000, height: 600 - RegionCard.gutter))
        palette.handle(.tab)
        palette.handle(.tab)
        let side = try #require(PaletteLandingOverlay.mark(palette: palette, sessionID: session, frames: frames, layout: open))
        #expect(side.region == .side && side.isPicked)
        #expect(side.rect == frames.geometry(for: open).resultSide, "collapsed: where it would open")
        let other = SessionID(host: HostID(rawValue: "h"), local: "other")
        #expect(PaletteLandingOverlay.mark(palette: palette, sessionID: other, frames: frames, layout: open) == nil)
        #expect(PaletteLandingOverlay.mark(palette: nil, sessionID: session, frames: frames, layout: open) == nil)
    }

    @Test func draggedTabChangesOnlyAtBeginAndEnd() {
        let scene = SceneModel()
        scene.mouseIsDown = { true }
        #expect(scene.draggedTab == nil)
        scene.beginTabDrag(.diff, from: .main)
        #expect(scene.draggedTab == .diff)
        scene.hoverTabDrag(.toggle(.side))
        #expect(scene.draggedTab == .diff)
        scene.beginTabDrag(.files, from: .side)
        #expect(scene.draggedTab == .files)
        scene.endTabDrag()
        #expect(scene.draggedTab == nil)
    }
}

/// One Open… row landing where the chip says (Auto: main).
@MainActor private final class LandingPlugin: PalettePlugin {
    let id = "landing"
    let sections = [PaletteSection(id: "open", title: "Open", order: 0)]
    let scopes = [PaletteScope(id: "open", title: "Open", sections: ["open"], cyclesDestination: true)]

    func items(in context: PaletteContext) -> [PaletteItem] {
        let region = context.destination.region ?? .main
        return [PaletteItem(id: "row", title: "Row", section: "open", actions: [
            PaletteAction(id: "open", title: "Open", effect: .run {}, landing: { region }),
        ])]
    }
}
