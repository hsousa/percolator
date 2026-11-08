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

    static func stripFrames() -> TabStripFrames {
        let frames = TabStripFrames()
        frames.bar = CGRect(x: 700, y: 0, width: 300, height: 32)
        frames.set(CGRect(x: 712, y: 4, width: 60, height: 24), for: .files)
        frames.set(CGRect(x: 776, y: 4, width: 60, height: 24), for: .terminal(TerminalID(host: HostID(rawValue: "h"), local: "t")))
        return frames
    }

    /// B1 (#265): the insertion line and a release redirected to the strip use one slot rule over its live tab frames.
    @Test func theInsertionLineMarksTheSlotARedirectedReleaseUses() throws {
        let frames = Self.stripFrames()
        let surfaces = Array(frames.tabs.keys).sorted { (frames.tabs[$0]?.minX ?? 0) < (frames.tabs[$1]?.minX ?? 0) }
        for x: CGFloat in [705, 741, 742, 790, 900] {
            let drag = TabDragState(surface: .diff, sourceRegion: .main, target: .strip(.side), pointer: CGPoint(x: x, y: 16))
            let line = try #require(frames.lineSlot(for: drag, region: .side, surfaces: surfaces, pinned: nil))
            let release = frames.insertionSlot(pointerX: x, surfaces: surfaces, source: .diff, pinned: nil)
            #expect(line == release)
            let tabs = surfaces.compactMap { surface in frames.tabs[surface].map { (surface, $0) } }
            #expect(release == TabDropPresentation.insertionSlot(
                pointerX: x, tabs: tabs, source: .diff, pinned: nil, gap: Spacing.xs, emptyX: 700 + Spacing.m))
        }
        #expect(frames.insertionSlot(pointerX: 742, surfaces: surfaces, source: .diff, pinned: nil).before == surfaces[1])
    }

    /// B1: on the drag's own strip SwiftUI's reorder gap is the cue, so no line; nor without a strip target or pointer.
    @Test func noInsertionLineOnTheSourceStripOrOffTheStrip() {
        let frames = Self.stripFrames()
        let surfaces = Array(frames.tabs.keys)
        let own = TabDragState(surface: .files, sourceRegion: .side, target: .strip(.side), pointer: CGPoint(x: 720, y: 16))
        #expect(frames.lineSlot(for: own, region: .side, surfaces: surfaces, pinned: nil) == nil)
        let body = TabDragState(surface: .diff, sourceRegion: .main, target: .body(.side), pointer: CGPoint(x: 720, y: 100))
        #expect(frames.lineSlot(for: body, region: .side, surfaces: surfaces, pinned: nil) == nil)
        let noPointer = TabDragState(surface: .diff, sourceRegion: .main, target: .strip(.side))
        #expect(frames.lineSlot(for: noPointer, region: .side, surfaces: surfaces, pinned: nil) == nil)
        #expect(frames.lineSlot(for: nil, region: .side, surfaces: surfaces, pinned: nil) == nil)
    }

    @Test func stripFramesKeepOnlyTheStripsCurrentTabs() {
        let frames = Self.stripFrames()
        frames.keep([.files])
        #expect(Array(frames.tabs.keys) == [.files])
        frames.keep([])
        #expect(frames.tabs.isEmpty)
    }

    @Test func onlyTheHomesMainStripPinsHome() {
        #expect(TabStripFrames.pinned(isHome: true, region: .main, surfaces: [.home, .diff]) == .home)
        #expect(TabStripFrames.pinned(isHome: false, region: .main, surfaces: [.home, .diff]) == nil)
        #expect(TabStripFrames.pinned(isHome: true, region: .side, surfaces: [.home]) == nil)
        #expect(TabStripFrames.pinned(isHome: true, region: .main, surfaces: [.diff, .home]) == nil)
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
