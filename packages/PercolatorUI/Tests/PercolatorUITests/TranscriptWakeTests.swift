import AppKit
import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// The window shown again after the display slept or the screen locked (#888): every visible row draws again without
/// a transcript update: drawn cells (and what they hold) redraw, and a placeholder whose layout landed meanwhile without
/// its landing showing is replaced by its drawn cell at the layout's height.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1))) struct TranscriptWakeTests {
    typealias Probe = TranscriptRenderTests.Probe
    typealias Rows = TranscriptDrawnRowsTests

    /// Every view in every shown row view, the row views included.
    static func shownViews(_ probe: Probe) -> [NSView] {
        guard let table = probe.table else { return [] }
        var views: [NSView] = []
        func collect(_ view: NSView) {
            views.append(view)
            view.subviews.forEach(collect)
        }
        table.enumerateAvailableRowViews { rowView, _ in collect(rowView) }
        return views
    }

    static func placeholders(_ probe: Probe) -> Int {
        guard let table = probe.table else { return 0 }
        var count = 0
        table.enumerateAvailableRowViews { rowView, _ in
            if rowView.view(atColumn: 0) is TranscriptPlaceholderCell { count += 1 }
        }
        return count
    }

    @Test func cellsRedrawWhenTheWindowIsShownAgain() async throws {
        let stores = TranscriptLayoutStores()
        let store = stores.store(for: Rows.agent)
        let probe = await Probe(Rows.model(Rows.proseRows(30), stores: stores))
        await Rows.settleLaidOut(probe, store)
        let coordinator = try Rows.coordinator(probe)
        try #require(!Rows.drawnCells(probe).isEmpty)
        coordinator.windowVisibilityChanged(false)
        probe.window.displayIfNeeded()
        try #require(Self.shownViews(probe).allSatisfy { !$0.needsDisplay }, "displayed")
        coordinator.windowVisibilityChanged(true)
        // In view: the view needs display; prefetched outside it (`needsDisplay` is clipped to the visible rect): its layer.
        let stale = Self.shownViews(probe).filter { !$0.needsDisplay && $0.layer?.needsDisplay() != true }
        #expect(stale.isEmpty, "every shown row redraws: \(stale)")
        let outside = Self.shownViews(probe).filter { $0.visibleRect.isEmpty && $0.layer != nil && !$0.isHidden }
        #expect(outside.allSatisfy { $0.layer?.needsDisplay() == true }, "prefetched rows too: \(outside)")
        #expect(coordinator.counters.wakes == 1)
        #expect(coordinator.counters.wakeStalePlaceholders == 0)
    }

    @Test func aPlaceholderWhoseLandingNeverShowedIsReplacedOnWake() async throws {
        let stores = TranscriptLayoutStores()
        let store = stores.store(for: Rows.agent)
        store.holdsBuilds = true
        let rows = Rows.proseRows(30)
        let probe = await Probe(Rows.model(rows, stores: stores))
        let coordinator = try Rows.coordinator(probe)
        try #require(Self.placeholders(probe) > 0)
        // The landings arrive but their pass never runs (what a lost landing leaves): the store has every layout, the
        // table still shows placeholders at the placeholder height.
        coordinator.layouts.landingPassScheduled = true
        store.holdsBuilds = false
        await probe.settle { store.isIdle }
        coordinator.layouts.pendingLandings.removeAll()
        coordinator.layouts.landingPassScheduled = false
        try #require(Self.placeholders(probe) > 0, "the lost landings left placeholders")
        coordinator.windowVisibilityChanged(false)
        coordinator.windowVisibilityChanged(true)
        #expect(coordinator.counters.wakeStalePlaceholders > 0)
        await probe.settle()
        #expect(Self.placeholders(probe) == 0)
        let shown = Rows.drawnCells(probe)
        #expect(!shown.isEmpty)
        try Rows.expectHeightsAreLayouts(probe, rows.filter { shown[$0.id] != nil }, store: store)
    }

    @Test func onlyAShowAfterAHideRedraws() async throws {
        let stores = TranscriptLayoutStores()
        let store = stores.store(for: Rows.agent)
        let probe = await Probe(Rows.model(Rows.proseRows(10), stores: stores))
        await Rows.settleLaidOut(probe, store)
        let coordinator = try Rows.coordinator(probe)
        coordinator.windowVisibilityChanged(false)
        coordinator.windowVisibilityChanged(true)
        coordinator.windowVisibilityChanged(true)
        #expect(coordinator.counters.wakes == 1, "still visible: nothing to redraw")
        coordinator.windowVisibilityChanged(false)
        coordinator.windowVisibilityChanged(false)
        #expect(coordinator.counters.wakes == 1, "hidden: nothing draws")
    }

    @Test func theTableFollowsItsOwnWindowsOcclusion() async throws {
        let stores = TranscriptLayoutStores()
        let store = stores.store(for: Rows.agent)
        let probe = await Probe(Rows.model(Rows.proseRows(10), stores: stores))
        await Rows.settleLaidOut(probe, store)
        let coordinator = try Rows.coordinator(probe)
        var visible = false
        coordinator.isWindowVisible = { _ in visible }
        let center = NotificationCenter.default
        center.post(name: NSWindow.didChangeOcclusionStateNotification, object: probe.window)
        visible = true
        center.post(name: NSWindow.didChangeOcclusionStateNotification, object: probe.window)
        #expect(coordinator.counters.wakes == 1)
        // Another window's occlusion is not the table's.
        let other = TestWindow(width: 200, height: 200)
        visible = false
        center.post(name: NSWindow.didChangeOcclusionStateNotification, object: other)
        visible = true
        center.post(name: NSWindow.didChangeOcclusionStateNotification, object: other)
        #expect(coordinator.counters.wakes == 1)
        // Dismantled: nothing observed.
        coordinator.dismantle()
        visible = false
        center.post(name: NSWindow.didChangeOcclusionStateNotification, object: probe.window)
        visible = true
        center.post(name: NSWindow.didChangeOcclusionStateNotification, object: probe.window)
        #expect(coordinator.counters.wakes == 1)
    }

    @Test func aTableMovedToAnotherWindowFollowsThatOne() async throws {
        let stores = TranscriptLayoutStores()
        let store = stores.store(for: Rows.agent)
        let probe = await Probe(Rows.model(Rows.proseRows(10), stores: stores))
        await Rows.settleLaidOut(probe, store)
        let coordinator = try Rows.coordinator(probe)
        var visible = false
        coordinator.isWindowVisible = { _ in visible }
        let other = TestWindow(width: 764, height: 502)
        other.contentView = probe.host
        let center = NotificationCenter.default
        visible = true
        center.post(name: NSWindow.didChangeOcclusionStateNotification, object: probe.window)
        #expect(coordinator.counters.wakes == 0, "left that window")
        visible = false
        center.post(name: NSWindow.didChangeOcclusionStateNotification, object: other)
        visible = true
        center.post(name: NSWindow.didChangeOcclusionStateNotification, object: other)
        #expect(coordinator.counters.wakes == 1)
    }
}
