import AppKit
import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// Row views follow their rows' rects through changes of the table's rows and column (#991): every shown row view sits
/// at its row's rect and, pinned, the last row is in view.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1))) struct TranscriptRoundTripGeometryTests {
    typealias Opened = TranscriptRetargetTests.Opened
    typealias Rows = TranscriptDrawnRowsTests
    typealias Probe = TranscriptRenderTests.Probe

    static let wide: CGFloat = 1468
    static let narrow: CGFloat = 733

    static func check(_ probe: Probe, _ step: String, pinned: Bool = true, sourceLocation: SourceLocation = #_sourceLocation) throws {
        let coordinator = try Rows.coordinator(probe)
        let table = try #require(probe.table)
        probe.window.displayIfNeeded()
        let found = coordinator.geometryMismatches()
        #expect(found.isEmpty, "\(step): \(found.prefix(4)) after \(coordinator.geometryCheck.trail)", sourceLocation: sourceLocation)
        #expect(coordinator.counters.geometryMismatches == 0,
                "\(step): \(Array(coordinator.geometryCheck.logged.prefix(4))); state \(coordinator.geometryCheck.lastState ?? "none")",
                sourceLocation: sourceLocation)
        #expect(!pinned || table.visibleRect.maxY >= table.rect(ofRow: table.numberOfRows - 1).maxY - TranscriptPin.tolerance,
                "\(step): the view ends at \(table.visibleRect.maxY) of \(table.bounds.maxY)", sourceLocation: sourceLocation)
        let bottom = table.rowView(atRow: table.numberOfRows - 1, makeIfNecessary: false)
        #expect(bottom?.subviews.contains { $0 is TranscriptDrawnCell } != true, "\(step): a cell left on the bottom spacer",
                sourceLocation: sourceLocation)
    }

    /// Two agents of different widths and row counts in one table, switched back and forth, the width following the
    /// switch (the session's layout) with landings pending every other round. `delay`: run-loop time before and after it.
    @Test(arguments: [false, true], [0.0, 0.03]) func switchingBetweenWidthsKeepsRowViewsOnTheirRows(
        motion: Bool, delay: Double
    ) async throws {
        let rowsA = TranscriptRenderTests.appShapedRows(from: 100)
        let rowsB = TranscriptRetargetTests.rowsB(0 ..< 53)
        let opened = try await Opened(rowsA)
        let probe = opened.probe
        probe.model.textMotion = motion
        probe.model.width = Self.narrow
        await Rows.settleLaidOut(probe, opened.storeA)
        opened.retarget(to: rowsB)
        probe.model.width = Self.wide
        await opened.settle()
        try Self.check(probe, "first B")

        for round in 0 ..< 2 {
            let holds = round.isMultiple(of: 2)
            opened.storeA.holdsBuilds = holds
            opened.back(to: rowsA)
            if delay > 0 { await runMainLoop(for: delay) }
            probe.model.width = Self.narrow
            probe.host.layoutSubtreeIfNeeded()
            await runMainLoop(for: delay)
            opened.storeA.holdsBuilds = false
            await Rows.settleLaidOut(probe, opened.storeA)
            try Self.check(probe, "A \(round)")

            opened.storeB.holdsBuilds = holds
            opened.retarget(to: rowsB)
            if delay > 0 { await runMainLoop(for: delay) }
            probe.model.width = Self.wide
            probe.host.layoutSubtreeIfNeeded()
            await runMainLoop(for: delay)
            opened.storeB.holdsBuilds = false
            await opened.settle()
            try Self.check(probe, "B \(round)")
        }
    }

    enum Change: CaseIterable { case prepend, prune, insertNearEnd }

    /// Rows coming or going around the ones shown (older history, a prune, a row before the last), then another column.
    @Test(arguments: Change.allCases) func rowsChangingAroundTheShownOnesKeepRowViewsOnTheirRows(change: Change) async throws {
        let all = TranscriptRenderTests.appShapedRows(from: 100)
        var near = all
        near.insert(contentsOf: TranscriptRetargetTests.rowsB(0 ..< 3), at: all.count - 2)
        let (before, after) = switch change {
        case .prepend: (Array(all.dropFirst(20)), all)
        case .prune: (all, Array(all.dropFirst(20)))
        case .insertNearEnd: (all, near)
        }
        let opened = try await Opened(before)
        let probe = opened.probe
        probe.model.width = Self.wide
        await Rows.settleLaidOut(probe, opened.storeA)

        probe.model.replace(after, hasMore: false)
        await Rows.settleLaidOut(probe, opened.storeA)
        try Self.check(probe, "changed")
        for width in [Self.narrow, Self.wide, Self.narrow] {
            probe.model.width = width
            await Rows.settleLaidOut(probe, opened.storeA)
            try Self.check(probe, "width \(width)")
        }
    }

    /// The row at the top of the view replaced, with more rows coming in its place.
    @Test func theTopShownRowReplacedKeepsRowViewsOnTheirRows() async throws {
        let all = TranscriptRenderTests.appShapedRows(from: 100)
        let opened = try await Opened(all)
        let probe = opened.probe
        probe.model.width = Self.wide
        await Rows.settleLaidOut(probe, opened.storeA)
        let table = try #require(probe.table)
        let shown = table.rows(in: table.visibleRect)
        let index = max(shown.location, 1) - 1
        var rows = all
        rows.replaceSubrange(index ... index, with: TranscriptRetargetTests.rowsB(0 ..< 3))

        probe.model.replace(rows, hasMore: false)
        await Rows.settleLaidOut(probe, opened.storeA)
        try Self.check(probe, "replaced")
        probe.model.width = Self.narrow
        await Rows.settleLaidOut(probe, opened.storeA)
        try Self.check(probe, "narrow")
    }

    /// The table settles an animated height change's rows at its end, by index: rows coming above meanwhile reload.
    @Test func rowsPrependedDuringAHeightAnimationReload() async throws {
        let thought = TranscriptRetargetTests.thought("A long thought to expand.")
        let older = TranscriptDrawnRowsTests.proseRows(20)
        let newer = TranscriptDrawnRowsTests.proseRows(10, from: 20) + [thought]
        let opened = try await Opened(newer)
        let (probe, coordinator) = (opened.probe, opened.coordinator)
        let animations = coordinator.counters.heightAnimations
        coordinator.rowState.toggle("t", default: false)
        try #require(await waitUntil { coordinator.counters.heightAnimations > animations })
        let reloads = coordinator.counters.fullReloads

        probe.model.replace(older + newer, hasMore: false)
        await Rows.settleLaidOut(probe, opened.storeA)
        #expect(coordinator.counters.fullReloads == reloads + 1)
        await runMainLoop(for: coordinator.counters.lastHeightAnimationDuration + 0.1)
        await Rows.settleLaidOut(probe, opened.storeA)
        try Self.check(probe, "prepended", pinned: false)
        try Rows.expectHeightsAreLayouts(probe, older + newer, store: opened.storeA)
    }
}
