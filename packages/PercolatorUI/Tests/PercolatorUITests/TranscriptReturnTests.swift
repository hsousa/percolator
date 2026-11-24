import AppKit
import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// An agent's reply that finished while the agent wasn't shown (#944): on its return every row sits at its layout's
/// height, each shown cell draws the layout its row is sized for, and the pinned view shows the end of the last row.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1))) struct TranscriptReturnTests {
    typealias Opened = TranscriptRetargetTests.Opened
    typealias Rows = TranscriptDrawnRowsTests
    typealias Probe = TranscriptRenderTests.Probe

    static let replyID = "reply"

    /// The reply as it streamed: a line and the start of a list.
    static let streamed = "You're right, and I had that wrong.\n\n- It adds optional `model` and `effort` arguments."

    /// The finished reply: many more lines than it streamed.
    static var finished: String {
        streamed + (1 ... 6).map { "\n- Point \($0): " + TranscriptRenderTests.paragraph($0) }.joined()
            + "\n\nThe child will report back when it is done; " + TranscriptRenderTests.paragraph(9)
    }

    static func rowsA(reply text: String, streaming: Bool) -> [TranscriptRow] {
        Rows.proseRows(12) + [.text(id: replyID, text: text, isStreaming: streaming)]
    }

    /// Every shown drawn cell draws a layout at its row's height, and its row is sized to its row's current layout.
    static func expectCellsFitTheirRows(_ probe: Probe, _ rows: [TranscriptRow], store: TranscriptLayoutStore,
                                        sourceLocation: SourceLocation = #_sourceLocation) throws {
        let coordinator = try Rows.coordinator(probe)
        let table = try #require(probe.table)
        var mismatches: [String] = []
        table.enumerateAvailableRowViews { rowView, row in
            guard let cell = rowView.view(atColumn: 0) as? TranscriptDrawnCell, let layout = cell.rowLayout else { return }
            let drawn = layout.height(coordinator.expansion(of: layout))
            let rowHeight = Double(table.rect(ofRow: row).height)
            if abs(drawn - rowHeight) >= 0.5 { mismatches.append("\(layout.id): draws \(drawn) in a row of \(rowHeight)") }
            if abs(rowView.frame.minY - table.rect(ofRow: row).minY) >= 0.5 || abs(Double(rowView.frame.height) - rowHeight) >= 0.5 {
                mismatches.append("\(layout.id): row view at \(rowView.frame) for \(table.rect(ofRow: row))")
            }
            if abs(cell.frame.height - rowView.bounds.height) >= 0.5 { mismatches.append("\(layout.id): cell \(cell.frame) in \(rowView.bounds)") }
        }
        #expect(mismatches.isEmpty, "\(mismatches)", sourceLocation: sourceLocation)
        // The table's own check agrees, and found nothing on the way here.
        #expect(coordinator.geometryMismatches().isEmpty, "\(coordinator.geometryMismatches())", sourceLocation: sourceLocation)
        #expect(coordinator.counters.geometryMismatches == 0,
                "\(coordinator.geometryCheck.logged) after \(coordinator.geometryCheck.trail)", sourceLocation: sourceLocation)
        try Rows.expectHeightsAreLayouts(probe, rows, store: store, sourceLocation: sourceLocation)
    }

    /// The transcript drew; pinned, the reply's end is in view at the bottom; else (text motion, #856) the view holds at
    /// the tall reply's first line.
    static func expectEndShown(_ probe: Probe, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        await probe.settle()
        let ink = probe.ink()
        #expect(ink > 1000, "the transcript drew \(ink) sampled pixels: blank", sourceLocation: sourceLocation)
        let coordinator = try Rows.coordinator(probe)
        let table = try #require(probe.table)
        let reply = table.rect(ofRow: try #require(coordinator.tableRow(forID: replyID)))
        let visible = table.visibleRect
        if coordinator.scroller.pin.isPinned {
            #expect(reply.maxY <= visible.maxY + 0.5 && visible.maxY >= table.bounds.maxY - TranscriptPin.tolerance,
                    "the reply ends at \(reply.maxY), the view at \(visible.maxY) of \(table.bounds.maxY)", sourceLocation: sourceLocation)
        } else {
            #expect(probe.model.textMotion && visible.minY <= reply.minY && reply.minY - visible.minY < 50,
                    "unpinned at \(visible.minY), the reply at \(reply.minY)", sourceLocation: sourceLocation)
        }
    }

    @Test(arguments: [false, true]) func aReplyThatFinishedWhileAwayShowsAtItsFinishedHeight(motion: Bool) async throws {
        let streaming = Self.rowsA(reply: Self.streamed, streaming: true)
        let opened = try await Opened(streaming)
        opened.probe.model.textMotion = motion
        let rowsB = TranscriptRetargetTests.rowsB(0 ..< 20)
        await opened.warmB(rowsB)
        opened.retarget(to: rowsB)
        await opened.settle()

        let done = Self.rowsA(reply: Self.finished, streaming: false)
        opened.back(to: done)
        await Rows.settleLaidOut(opened.probe, opened.storeA)

        try Self.expectCellsFitTheirRows(opened.probe, done, store: opened.storeA)
        try await Self.expectEndShown(opened.probe)
    }

    @Test(arguments: [false, true]) func aReplyLaidOutWhileAwayShowsAtItsFinishedHeight(motion: Bool) async throws {
        let streaming = Self.rowsA(reply: Self.streamed, streaming: true)
        let opened = try await Opened(streaming)
        opened.probe.model.textMotion = motion
        let rowsB = TranscriptRetargetTests.rowsB(0 ..< 20)
        await opened.warmB(rowsB)
        opened.retarget(to: rowsB)
        await opened.settle()

        // Another window on the agent laid the finished reply out meanwhile.
        let done = Self.rowsA(reply: Self.finished, streaming: false)
        opened.storeA.request(done, in: opened.coordinator.layoutContext) { _ in }
        _ = await waitUntil { opened.storeA.isIdle }
        opened.back(to: done)
        await Rows.settleLaidOut(opened.probe, opened.storeA)

        try Self.expectCellsFitTheirRows(opened.probe, done, store: opened.storeA)
        try await Self.expectEndShown(opened.probe)
    }

    @Test(arguments: [false, true]) func aReplyLandingAfterTheSwitchBackShowsAtItsFinishedHeight(motion: Bool) async throws {
        let streaming = Self.rowsA(reply: Self.streamed, streaming: true)
        let opened = try await Opened(streaming)
        opened.probe.model.textMotion = motion
        let rowsB = TranscriptRetargetTests.rowsB(0 ..< 20)
        await opened.warmB(rowsB)
        opened.retarget(to: rowsB)
        await opened.settle()

        let done = Self.rowsA(reply: Self.finished, streaming: false)
        opened.storeA.holdsBuilds = true
        opened.back(to: done)
        await opened.probe.settle()
        opened.storeA.holdsBuilds = false
        await Rows.settleLaidOut(opened.probe, opened.storeA)

        try Self.expectCellsFitTheirRows(opened.probe, done, store: opened.storeA)
        try await Self.expectEndShown(opened.probe)
    }

    @Test(arguments: [false, true]) func aReplyFinishingAsACatchUpShowsAtItsFinishedHeight(motion: Bool) async throws {
        let streaming = Self.rowsA(reply: Self.streamed, streaming: true)
        let opened = try await Opened(streaming)
        opened.probe.model.textMotion = motion
        let rowsB = TranscriptRetargetTests.rowsB(0 ..< 20)
        await opened.warmB(rowsB)
        opened.retarget(to: rowsB)
        await opened.settle()

        // Shown again first with what it held, then its catch-up publishes the finished reply.
        opened.back(to: streaming)
        await opened.probe.settle()
        let done = Self.rowsA(reply: Self.finished, streaming: false)
        opened.probe.model.catchesUp = true
        opened.probe.model.replace(done, hasMore: false)
        await Rows.settleLaidOut(opened.probe, opened.storeA)
        opened.probe.model.catchesUp = false
        await Rows.settleLaidOut(opened.probe, opened.storeA)

        try Self.expectCellsFitTheirRows(opened.probe, done, store: opened.storeA)
        try await Self.expectEndShown(opened.probe)
    }

    @Test(arguments: [false, true]) func aReplyThatFinishedWhileAwayAtAnotherWidthShowsAtItsFinishedHeight(motion: Bool) async throws {
        let streaming = Self.rowsA(reply: Self.streamed, streaming: true)
        let opened = try await Opened(streaming)
        opened.probe.model.textMotion = motion
        let rowsB = TranscriptRetargetTests.rowsB(0 ..< 20)
        await opened.warmB(rowsB)
        opened.retarget(to: rowsB)
        await opened.settle()
        // The other session's layout gives the transcript another column.
        opened.probe.model.width = 520
        await opened.settle()

        let done = Self.rowsA(reply: Self.finished, streaming: false)
        opened.back(to: done)
        opened.probe.model.width = 764
        await Rows.settleLaidOut(opened.probe, opened.storeA)

        try Self.expectCellsFitTheirRows(opened.probe, done, store: opened.storeA)
        try await Self.expectEndShown(opened.probe)
    }

    @Test(arguments: [false, true]) func aSwitchDuringALandingShowsTheReplyAtItsFinishedHeight(motion: Bool) async throws {
        let streaming = Self.rowsA(reply: Self.streamed, streaming: true)
        let opened = try await Opened(streaming)
        opened.probe.model.textMotion = motion
        let rowsB = TranscriptRetargetTests.rowsB(0 ..< 20)
        await opened.warmB(rowsB)
        // The reply finishes and, before its layout lands, the person switches away and straight back.
        let done = Self.rowsA(reply: Self.finished, streaming: false)
        opened.storeA.holdsBuilds = true
        opened.probe.model.replace(done, hasMore: false)
        await opened.probe.settle()
        opened.retarget(to: rowsB)
        await opened.probe.settle()
        opened.storeA.holdsBuilds = false
        await opened.settle()
        opened.back(to: done)
        await Rows.settleLaidOut(opened.probe, opened.storeA)

        try Self.expectCellsFitTheirRows(opened.probe, done, store: opened.storeA)
        try await Self.expectEndShown(opened.probe)
    }

    @Test(arguments: [false, true]) func aReplyFinishedWhileTheAgentsStoreWasDroppedShowsAtItsFinishedHeight(motion: Bool) async throws {
        let streaming = Self.rowsA(reply: Self.streamed, streaming: true)
        let opened = try await Opened(streaming)
        opened.probe.model.textMotion = motion
        let rowsB = TranscriptRetargetTests.rowsB(0 ..< 20)
        await opened.warmB(rowsB)
        opened.retarget(to: rowsB)
        await opened.settle()
        opened.stores.drop(TranscriptRetargetTests.agentA)

        let done = Self.rowsA(reply: Self.finished, streaming: false)
        opened.back(to: done)
        await Rows.settleLaidOut(opened.probe, opened.storeA)

        try Self.expectCellsFitTheirRows(opened.probe, done, store: opened.storeA)
        try await Self.expectEndShown(opened.probe)
    }

    @Test(arguments: [false, true]) func aReplyShownWhileTheWindowIsHiddenShowsAtItsFinishedHeight(motion: Bool) async throws {
        let streaming = Self.rowsA(reply: Self.streamed, streaming: true)
        let opened = try await Opened(streaming)
        opened.probe.model.textMotion = motion
        let rowsB = TranscriptRetargetTests.rowsB(0 ..< 20)
        await opened.warmB(rowsB)
        opened.retarget(to: rowsB)
        await opened.settle()

        opened.coordinator.windowVisibilityChanged(false)
        let done = Self.rowsA(reply: Self.finished, streaming: false)
        opened.back(to: done)
        await Rows.settleLaidOut(opened.probe, opened.storeA)
        opened.coordinator.windowVisibilityChanged(true)
        await opened.probe.settle()

        try Self.expectCellsFitTheirRows(opened.probe, done, store: opened.storeA)
        try await Self.expectEndShown(opened.probe)
    }

    @Test(arguments: [false, true]) func aReplyFinishingWhileTheColumnAnimatesShowsAtItsFinishedHeight(motion: Bool) async throws {
        let streaming = Self.rowsA(reply: Self.streamed, streaming: true)
        let opened = try await Opened(streaming)
        opened.probe.model.textMotion = motion
        let rowsB = TranscriptRetargetTests.rowsB(0 ..< 20)
        await opened.warmB(rowsB)
        opened.retarget(to: rowsB)
        await opened.settle()

        // Back, with a shorter viewport (another draft) while the column narrows a step per frame (a panel opening).
        let done = Self.rowsA(reply: Self.finished, streaming: false)
        opened.back(to: done)
        opened.probe.model.height = 420
        for width in stride(from: 744, through: 600, by: -24) {
            opened.probe.model.width = CGFloat(width)
            opened.probe.host.layoutSubtreeIfNeeded()
            await runMainLoop(for: 0.016)
        }
        await Rows.settleLaidOut(opened.probe, opened.storeA)

        try Self.expectCellsFitTheirRows(opened.probe, done, store: opened.storeA)
        try await Self.expectEndShown(opened.probe)
    }

    /// The surface's layout context changes back to one the store still holds (file linking off, then on again: its
    /// files come and go): those layouts show at once, never re-delivered as landings, and their rows take their heights
    /// with them (#944: a file image's row, a slot linked and alt text not, drew one height in a row of the other).
    @Test func aContextShownBeforeShowsItsRowsAtTheirHeights() async throws {
        let rows = Rows.proseRows(12) + [TranscriptDrawnProseTests.imageReply(Self.replyID)]
        let files = TranscriptDrawnProseTests.files { _ in Data() }
        let opened = try await Opened(rows)
        let probe = opened.probe
        let unlinked = try #require(opened.storeA.layout(for: rows[12], in: opened.coordinator.layoutContext)).height
        probe.model.files = files
        await Rows.settleLaidOut(probe, opened.storeA)
        let linked = try #require(opened.storeA.layout(for: rows[12], in: opened.coordinator.layoutContext)).height
        #expect(abs(linked - unlinked) > 20, "the image's slot changes the row's height: \(linked) vs \(unlinked)")

        probe.model.files = nil
        await Rows.settleLaidOut(probe, opened.storeA)
        try Self.expectCellsFitTheirRows(probe, rows, store: opened.storeA)

        probe.model.files = files
        await Rows.settleLaidOut(probe, opened.storeA)
        try Self.expectCellsFitTheirRows(probe, rows, store: opened.storeA)
    }

    // MARK: The geometry check (#944)

    /// A shown row view away from its row's rect is found, counted and logged once, however often the table checks.
    @Test func aRowViewAwayFromItsRectIsFoundOnce() async throws {
        let rows = Self.rowsA(reply: Self.finished, streaming: false)
        let opened = try await Opened(rows)
        let table = try #require(opened.probe.table)
        let row = try #require(opened.coordinator.tableRow(forID: Self.replyID))
        let rowView = try #require(table.rowView(atRow: row, makeIfNecessary: false))
        rowView.frame.origin.y += 40

        opened.coordinator.checkGeometry("test", frames: true)
        opened.coordinator.checkGeometry("test", frames: true)

        #expect(opened.coordinator.geometryMismatches().contains { $0.hasPrefix("\(Self.replyID) row view:") })
        #expect(opened.coordinator.counters.geometryMismatches == 1)
    }

    /// A cell drawing another row's layout, of another height, is found.
    @Test func aCellDrawingAnotherHeightIsFound() async throws {
        let rows = Self.rowsA(reply: Self.finished, streaming: false)
        let opened = try await Opened(rows)
        let table = try #require(opened.probe.table)
        let row = try #require(opened.coordinator.tableRow(forID: Self.replyID))
        let cell = try #require(table.view(atColumn: 0, row: row, makeIfNecessary: false) as? TranscriptDrawnCell)
        let other = try #require(opened.storeA.layout(for: rows[0], in: opened.coordinator.layoutContext))
        cell.show(other)

        let found = opened.coordinator.geometryMismatches()

        #expect(found.contains("\(Self.replyID) other row: draws \(rows[0].id)"))
        #expect(found.contains { $0.hasPrefix("\(Self.replyID) height:") })
    }

    /// A cell off its row view's bounds, and a cell holding no layout, are found.
    @Test func aCellOffItsRowViewOrUndrawnIsFound() async throws {
        let rows = Self.rowsA(reply: Self.finished, streaming: false)
        let opened = try await Opened(rows)
        let table = try #require(opened.probe.table)
        let replyRow = try #require(opened.coordinator.tableRow(forID: Self.replyID))
        let reply = try #require(table.view(atColumn: 0, row: replyRow, makeIfNecessary: false) as? TranscriptDrawnCell)
        reply.frame.origin.y += 30
        reply.forgetRow()

        let found = opened.coordinator.geometryMismatches()

        #expect(found.contains { $0.hasPrefix("\(Self.replyID) cell:") })
        #expect(found.contains("\(Self.replyID) undrawn: no layout"))
    }
}
