import AppKit
import Foundation
import PercolatorClient
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

/// Following, Jump to latest, Load earlier and context changes in the macOS transcript table, on screen (the
/// `TranscriptRenderTests` harness).
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1))) struct TranscriptTableBehaviourTests {
    typealias Probe = TranscriptRenderTests.Probe
    typealias Model = TranscriptRenderTests.Model

    static func rows() -> [TranscriptRow] { TranscriptRenderTests.appShapedRows() }

    /// Reading back: scrolled to the middle, so not pinned.
    static func unpinnedProbe(_ rows: [TranscriptRow] = rows()) async throws -> Probe {
        let probe = await Probe(Model(rows, hasMore: false))
        let table = try #require(probe.table)
        await probe.scroll(to: table.bounds.height / 2)
        try #require(probe.coordinator?.scroller.pin.isPinned == false)
        return probe
    }

    static func isAtBottom(_ probe: Probe) -> Bool {
        guard let table = probe.table else { return false }
        return table.visibleRect.maxY >= table.bounds.maxY - TranscriptPin.tolerance
    }

    static func expectFollowing(_ probe: Probe, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(isAtBottom(probe), "not at the bottom", sourceLocation: sourceLocation)
        #expect(probe.coordinator?.scroller.pin.isPinned == true, "not pinned", sourceLocation: sourceLocation)
    }

    // MARK: Message actions

    @Test func removingTheSpeakingRowStopsReading() async throws {
        let reader = MessageReader(synthesizer: SilentSpeechSynthesizer())
        let rows = Self.rows()
        let model = Model(rows, hasMore: false)
        model.reader = reader
        let probe = await Probe(model)
        reader.read(rowID: rows[0].id, markdown: "Hello there.")
        await probe.settle()
        model.replace(Array(rows.dropFirst()), hasMore: false)
        await probe.settle()
        #expect(reader.speakingRowID == nil)
    }

    @Test func hidingTheTranscriptThatHoldsTheSpeakingRowStopsReading() async throws {
        let reader = MessageReader(synthesizer: SilentSpeechSynthesizer())
        let rows = Self.rows()
        let model = Model(rows, hasMore: false)
        model.reader = reader
        let probe = await Probe(model)
        reader.read(rowID: rows[0].id, markdown: "Hello there.")
        model.showsTranscript = false
        await probe.settle()
        #expect(reader.speakingRowID == nil)
    }

    @Test func hidingATranscriptWithoutTheSpeakingRowLeavesItSpeaking() async throws {
        let reader = MessageReader(synthesizer: SilentSpeechSynthesizer())
        let model = Model(Self.rows(), hasMore: false)
        model.reader = reader
        let probe = await Probe(model)
        reader.read(rowID: "elsewhere", markdown: "Hello there.")
        model.showsTranscript = false
        await probe.settle()
        #expect(reader.speakingRowID == "elsewhere")
    }

    // MARK: Following

    @Test func aFollowRequestWhileReadingBackGoesToTheBottom() async throws {
        let probe = try await Self.unpinnedProbe()
        probe.model.surface.follow()
        await probe.settle()
        Self.expectFollowing(probe)
    }

    @Test func aNewPromptWhileReadingBackGoesToTheBottom() async throws {
        let probe = try await Self.unpinnedProbe()
        probe.model.replace(Self.rows() + [.prompt(UserMessage(id: "new-prompt", text: "And now?", parentToolUseID: nil))], hasMore: false)
        await probe.settle()
        Self.expectFollowing(probe)
    }

    @Test func aTurnStartingWhileReadingBackGoesToTheBottom() async throws {
        let probe = try await Self.unpinnedProbe()
        probe.model.isTurnActive = true
        await probe.settle()
        Self.expectFollowing(probe)
    }

    /// A queued prompt is not a sent prompt: queueing one while reading back doesn't jump to the bottom.
    @Test func aQueuedPromptWhileReadingBackKeepsTheReadingPosition() async throws {
        let probe = try await Self.unpinnedProbe()
        let queued = QueuedPrompt(id: "q1", text: "And then?", queuedAt: .now)
        probe.model.replace(Self.rows() + [.queued(queued, paused: false)], hasMore: false)
        await probe.settle()
        #expect(!Self.isAtBottom(probe))
        #expect(probe.coordinator?.scroller.pin.isPinned == false)
    }

    @Test func newOutputWhileReadingBackKeepsTheReadingPosition() async throws {
        let probe = try await Self.unpinnedProbe()
        let table = try #require(probe.table)
        let row = table.row(at: NSPoint(x: 0, y: table.visibleRect.minY + 1))
        let before = table.rect(ofRow: row).minY - table.visibleRect.minY
        probe.model.replace(Self.rows() + [.text(id: "new-answer", text: TranscriptRenderTests.paragraph(999), isStreaming: false)], hasMore: false)
        await probe.settle()
        let after = table.rect(ofRow: row).minY - table.visibleRect.minY
        #expect(abs(after - before) < 1, "the first visible row moved from \(before) to \(after)")
        #expect(!Self.isAtBottom(probe))
        #expect(probe.coordinator?.scroller.pin.isPinned == false)
    }

    // MARK: Viewport height

    /// The newest row's bottom is inside the viewport.
    static func newestRowIsInView(_ probe: Probe) -> Bool {
        guard let table = probe.table else { return false }
        let newest = table.rect(ofRow: table.numberOfRows - 2)
        return newest.maxY <= table.visibleRect.maxY + 0.5 && newest.maxY > table.visibleRect.minY
    }

    /// Something below the transcript grows (the todo strip expanding, animated) while pinned: every step of the shrink
    /// keeps the newest row in view, laid out before the run loop turns, and so does growing back.
    @Test func aShrinkingAndGrowingViewportKeepsTheBottomWhilePinned() async throws {
        let probe = await Probe(Model(Self.rows(), hasMore: false))
        Self.expectFollowing(probe)
        for height in Array(stride(from: 502.0, through: 300, by: -20)) + Array(stride(from: 300.0, through: 502, by: 20)) {
            probe.model.height = height
            probe.host.layoutSubtreeIfNeeded()
            #expect(Self.newestRowIsInView(probe), "at \(height) the newest row slid out of view")
        }
        probe.model.height = 360
        await probe.settle()
        Self.expectFollowing(probe)
        #expect(Self.newestRowIsInView(probe))
        #expect(abs((probe.scrollView?.contentView.bounds.height ?? 0) - 360) < 1)
    }

    /// Reading back, the viewport shrinking or growing keeps the first visible row where it was.
    @Test func aViewportHeightChangeWhileReadingBackKeepsTheAnchorRow() async throws {
        let probe = try await Self.unpinnedProbe()
        let table = try #require(probe.table)
        let row = table.row(at: NSPoint(x: 0, y: table.visibleRect.minY + 1))
        let before = table.rect(ofRow: row).minY - table.visibleRect.minY
        for height in [400.0, 300, 450, 502] {
            probe.model.height = height
            await probe.settle()
            let after = table.rect(ofRow: row).minY - table.visibleRect.minY
            // Within 2 points: as it resizes, the clip view moves a fractional origin onto the pixel grid by itself.
            #expect(abs(after - before) <= 2, "at \(height) the first visible row moved from \(before) to \(after)")
            #expect(probe.coordinator?.scroller.pin.isPinned == false)
        }
    }

    // MARK: Live resize

    /// Whether the step started the rows in view itself (`layOutNow`), not left them to the request queue. Not whether they
    /// were done within its budget (#1176): in a full run other suites' work holds the global queue's threads waiting for
    /// main, which the step blocks, so its builds may only start once it gave up.
    static func stepLaysOutTheRowsInView(_ coordinator: TranscriptTableCoordinator, since starts: Int) -> Bool {
        coordinator.layoutStore.nowStarts > starts
    }

    /// During a live resize a width change notes only the rows around the viewport; the resize ending notes them all,
    /// and the first visible row stays put throughout.
    @Test func aLiveResizeNotesTheWindowsRowsThenTheRest() async throws {
        let probe = try await Self.unpinnedProbe()
        let table = try #require(probe.table)
        let coordinator = try #require(probe.coordinator)
        let first = table.row(at: NSPoint(x: 0, y: table.visibleRect.minY + 1))
        let before = table.rect(ofRow: first).minY - table.visibleRect.minY
        func expectAnchored(_ label: String, sourceLocation: SourceLocation = #_sourceLocation) {
            let after = table.rect(ofRow: first).minY - table.visibleRect.minY
            #expect(abs(after - before) <= Spacing.m, "\(label): the first visible row moved from \(before) to \(after)", sourceLocation: sourceLocation)
        }
        coordinator.liveResizeOverride = true
        coordinator.counters = .init()
        let starts = coordinator.layoutStore.nowStarts
        probe.model.width = 600
        await probe.settle()
        let during = coordinator.counters.widthNotedRows
        #expect(during > 0 && during < table.numberOfRows / 2, "the resize step noted \(during) of \(table.numberOfRows) rows")
        #expect(Self.stepLaysOutTheRowsInView(coordinator, since: starts), "the step lays out the rows in view itself, not by request")
        expectAnchored("during the resize")
        coordinator.liveResizeOverride = false
        coordinator.counters = .init()
        coordinator.liveResizeEnded()
        await probe.settle()
        #expect(coordinator.counters.widthNotedRows == table.numberOfRows, "the end noted \(coordinator.counters.widthNotedRows) rows")
        expectAnchored("after the resize")
        #expect(coordinator.scroller.pin.isPinned == false)
    }

    /// A pane divider drag (`\.panesResizing`, through the environment as the workspace sets it) is a live resize: its steps note the rows around the viewport, laid out
    /// at once; the drag ending notes the rest.
    @Test func aPaneDragIsALiveResize() async throws {
        let probe = try await Self.unpinnedProbe()
        let table = try #require(probe.table)
        let coordinator = try #require(probe.coordinator)
        probe.model.panesResizing = true
        await probe.settle()
        #expect(coordinator.isInLiveResize)
        coordinator.counters = .init()
        let starts = coordinator.layoutStore.nowStarts
        probe.model.width = 600
        await probe.settle()
        let during = coordinator.counters.widthNotedRows
        #expect(during > 0 && during < table.numberOfRows / 2, "the drag step noted \(during) of \(table.numberOfRows) rows")
        #expect(Self.stepLaysOutTheRowsInView(coordinator, since: starts))
        coordinator.counters = .init()
        probe.model.panesResizing = false
        await probe.settle()
        #expect(!coordinator.isInLiveResize)
        #expect(coordinator.counters.widthNotedRows == table.numberOfRows, "the end noted \(coordinator.counters.widthNotedRows) rows")
    }

    // MARK: Jump to latest

    /// The pill's action, animated: it lands at the bottom, pinned, once the animation ends.
    @Test func jumpToLatestAnimatesToTheBottom() async throws {
        let probe = try await Self.unpinnedProbe()
        let coordinator = try #require(probe.coordinator)
        // Whatever the system's Reduce Motion says.
        coordinator.reduceMotionOverride = false
        coordinator.jumpToLatest()
        // It animates: not there yet.
        #expect(!Self.isAtBottom(probe))
        await probe.settle()
        Self.expectFollowing(probe)
    }

    @Test func jumpToLatestWithReduceMotionGoesStraightToTheBottom() async throws {
        let probe = try await Self.unpinnedProbe()
        let coordinator = try #require(probe.coordinator)
        coordinator.reduceMotionOverride = true
        coordinator.jumpToLatest()
        Self.expectFollowing(probe)
        await probe.settle()
        Self.expectFollowing(probe)
    }

    /// A row that changes height while Jump to latest animates gets that height once the animation ends (its report
    /// arrives mid-animation, when height passes wait).
    @Test func aHeightChangeDuringJumpToLatestIsApplied() async throws {
        let probe = await Probe(Model(Self.rows(), hasMore: false))
        await probe.scrollToTop()
        let coordinator = try #require(probe.coordinator)
        let table = try #require(probe.table)
        let row = try #require(coordinator.tableRow(forID: "row-1"))
        let collapsed = table.rect(ofRow: row).height
        coordinator.jumpToLatest()
        coordinator.rowState.toggle("row-1", default: false)
        await probe.settle()
        Self.expectFollowing(probe)
        await probe.scrollToTop()
        let expanded = table.rect(ofRow: row).height
        #expect(expanded > collapsed + 100, "the row is \(expanded) high after expanding (collapsed \(collapsed))")
    }

    /// A plain scroll to the bottom (a follow request) cutting Jump to latest short still applies the height changes
    /// that waited for the jump.
    @Test func aJumpCutShortStillAppliesWaitingHeights() async throws {
        let probe = await Probe(Model(Self.rows(), hasMore: false))
        await probe.scrollToTop()
        let coordinator = try #require(probe.coordinator)
        let table = try #require(probe.table)
        let row = try #require(coordinator.tableRow(forID: "row-1"))
        let collapsed = table.rect(ofRow: row).height
        coordinator.jumpToLatest()
        coordinator.rowState.toggle("row-1", default: false)
        try await Task.sleep(for: .milliseconds(60))
        probe.model.surface.follow()
        await probe.settle()
        Self.expectFollowing(probe)
        await probe.scrollToTop()
        #expect(table.rect(ofRow: row).height > collapsed + 100, "the expansion's height was dropped")
    }

    /// New output during Jump to latest doesn't snap to the bottom and back: the scroll only moves down.
    @Test func newOutputDuringJumpToLatestDoesNotJitter() async throws {
        let probe = await Probe(Model(Self.rows(), hasMore: false))
        await probe.scrollToTop()
        let coordinator = try #require(probe.coordinator)
        let table = try #require(probe.table)
        let clip = try #require(probe.scrollView?.contentView)
        // Every scroll position the clip view takes, as it takes it.
        let offsets = Offsets()
        let observer = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: clip, queue: nil) { _ in
            MainActor.assumeIsolated { offsets.values.append(table.visibleRect.minY) }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        coordinator.jumpToLatest()
        try await Task.sleep(for: .milliseconds(40))
        probe.model.replace(Self.rows() + [.text(id: "mid-jump", text: TranscriptRenderTests.paragraph(7), isStreaming: false)], hasMore: false)
        await probe.settle()
        Self.expectFollowing(probe)
        #expect(offsets.values.count > 2)
        // Rounding noise (a hair under the previous value) is not going back up.
        let wentBackUp = zip(offsets.values, offsets.values.dropFirst()).contains { $1 < $0 - 0.5 }
        #expect(!wentBackUp, "the jump went back up: \(offsets.values)")
    }

    @MainActor final class Offsets {
        var values: [CGFloat] = []
    }

    // MARK: Expansion

    /// Reading back among the short rows (the middle of the content is inside the tall `/context` answers).
    static func probeAmongToolRows() async throws -> Probe {
        let probe = await Probe(Model(rows(), hasMore: false))
        let coordinator = try #require(probe.coordinator)
        let table = try #require(probe.table)
        let row = try #require(coordinator.tableRow(forID: "row-40"))
        await probe.scroll(to: table.rect(ofRow: row).minY + 10)
        try #require(coordinator.scroller.pin.isPinned == false)
        return probe
    }

    /// A collapsed tool row (every fourth row of the app-shaped fixture) in view below the first visible row.
    static func visibleToolRow(_ probe: Probe) -> (id: String, row: Int)? {
        guard let table = probe.table, let coordinator = probe.coordinator else { return nil }
        let first = table.row(at: NSPoint(x: 0, y: table.visibleRect.minY + 1))
        let visible = table.rows(in: table.visibleRect)
        for row in max(first + 1, visible.lowerBound) ..< visible.upperBound where row > 0 && row <= coordinator.items.count {
            if case .row(.tool(let tool)) = coordinator.items[row - 1], table.rect(ofRow: row).maxY < table.visibleRect.maxY {
                return (tool.id, row)
            }
        }
        return nil
    }

    /// Expanding and collapsing a row animates its height (Motion's duration) while the first visible row stays put.
    @Test func anExpansionAnimatesTheRowHeightAndKeepsTheAnchorRow() async throws {
        let probe = try await Self.probeAmongToolRows()
        let table = try #require(probe.table)
        let coordinator = try #require(probe.coordinator)
        coordinator.reduceMotionOverride = false
        let tool = try #require(Self.visibleToolRow(probe), "no tool row in view")
        let first = table.row(at: NSPoint(x: 0, y: table.visibleRect.minY + 1))
        let before = table.rect(ofRow: first).minY - table.visibleRect.minY
        let collapsed = table.rect(ofRow: tool.row).height
        for expand in [true, false] {
            coordinator.counters = .init()
            coordinator.rowState.toggle(tool.id, default: false)
            // Mid-animation the row below is on its way: its row view is not yet where the table's geometry says, or its
            // layer is animating there. Sampled while spinning: a suspension can outlast the animation on a loaded run.
            let sliding = sampleWhileSpinning(window: 0.3) {
                guard coordinator.counters.heightAnimations > 0, let below = table.rowView(atRow: tool.row + 1, makeIfNecessary: false) else {
                    return false
                }
                return abs(below.frame.minY - table.rect(ofRow: tool.row + 1).minY) >= 1 || !(below.layer?.animationKeys() ?? []).isEmpty
            }
            #expect(sliding, "expand \(expand): the row below jumped to its place")
            await probe.settle()
            #expect(coordinator.counters.heightAnimations >= 1, "expand \(expand): not animated \(coordinator.counters)")
            #expect(coordinator.counters.lastHeightAnimationDuration == Motion.toggleDuration)
            let after = table.rect(ofRow: first).minY - table.visibleRect.minY
            #expect(abs(after - before) < 1, "expand \(expand): the first visible row moved from \(before) to \(after)")
            #expect(coordinator.scroller.pin.isPinned == false)
            let height = table.rect(ofRow: tool.row).height
            if expand {
                #expect(height > collapsed + 100, "expanded to \(height) from \(collapsed)")
            } else {
                #expect(abs(height - collapsed) < 1, "collapsed to \(height), not \(collapsed)")
            }
        }
    }

    /// #186: a queued prompt leaving fades out as a picture over where it was, gone once faded; under Reduce Motion it
    /// goes at once with no picture.
    @Test func aQueuedRowLeavingFadesOut() async throws {
        let queued = TranscriptRow.queued(QueuedPrompt(id: "q", text: "then this", queuedAt: .now), paused: false)
        let rows: [TranscriptRow] = [.text(id: "a", text: "First reply.", isStreaming: false), queued]
        for reduceMotion in [false, true] {
            let probe = await Probe(Model(rows, hasMore: false))
            let table = try #require(probe.table)
            let coordinator = try #require(probe.coordinator)
            coordinator.reduceMotionOverride = reduceMotion
            func ghosts() -> Int { table.subviews.count { $0 is TranscriptFadeGhost } }
            probe.model.rows = [rows[0]]
            probe.host.layoutSubtreeIfNeeded()
            await runMainLoop(for: 0.01)
            if reduceMotion {
                #expect(ghosts() == 0, "Reduce Motion: no fade")
            } else {
                #expect(ghosts() == 1, "the queued row fades out")
                let ghost = table.subviews.first { $0 is TranscriptFadeGhost }
                #expect(ghost?.hitTest(NSPoint(x: 5, y: 5)) == nil, "clicks go through the picture")
                // A retarget mid-fade: the picture belongs to the rows before.
                coordinator.apply(TranscriptItemDiff(isFullReplace: true), mode: .reload, fading: IndexSet())
                #expect(ghosts() == 0, "a full replace takes the fading picture away")
            }
            await probe.settle { ghosts() == 0 }
            #expect(ghosts() == 0, "the picture is gone once faded")
        }
    }

    /// Under Reduce Motion the height changes at once.
    @Test func anExpansionWithReduceMotionDoesNotAnimate() async throws {
        let probe = try await Self.probeAmongToolRows()
        let table = try #require(probe.table)
        let coordinator = try #require(probe.coordinator)
        coordinator.reduceMotionOverride = true
        let tool = try #require(Self.visibleToolRow(probe), "no tool row in view")
        let collapsed = table.rect(ofRow: tool.row).height
        coordinator.counters = .init()
        coordinator.rowState.toggle(tool.id, default: false)
        await probe.settle()
        #expect(coordinator.counters.heightAnimations == 0)
        #expect(table.rect(ofRow: tool.row).height > collapsed + 100)
    }

    /// Pinned, an expansion near the bottom animates and grows downward (#913): it unpins, the toggled row stays where it
    /// is at every step; opening, measuring and new output never animate a height.
    @Test func anExpansionWhilePinnedGrowsDownward() async throws {
        var rows = Self.rows()
        rows.append(.tool(ToolRow(
            id: "last-tool", name: "Bash", input: .object(["command": .string("ls")]),
            result: ToolResult(toolUseID: "last-tool", content: String(repeating: "line\n", count: 40), isError: false, truncated: false),
            children: []
        )))
        let probe = await Probe(Model(rows, hasMore: false))
        let coordinator = try #require(probe.coordinator)
        let table = try #require(probe.table)
        probe.model.replace(rows + [.text(id: "after", text: "Done.", isStreaming: false)], hasMore: false)
        await probe.settle()
        #expect(coordinator.counters.heightAnimations == 0, "new output animated: \(coordinator.counters)")
        Self.expectFollowing(probe)
        coordinator.reduceMotionOverride = false
        let row = try #require(coordinator.tableRow(forID: "last-tool"))
        let collapsed = table.rect(ofRow: row).height
        let offset = table.rect(ofRow: row).minY - table.visibleRect.minY
        coordinator.rowState.toggle("last-tool", default: false)
        for _ in 0 ..< 20 {
            await runMainLoop(for: 0.02)
            #expect(abs(table.rect(ofRow: row).minY - table.visibleRect.minY - offset) < 0.5, "the toggled row moved mid-animation")
            #expect(!coordinator.scroller.pin.isPinned, "still pinned")
        }
        await probe.settle()
        #expect(coordinator.counters.heightAnimations >= 1)
        #expect(table.rect(ofRow: row).height > collapsed + 100)
        #expect(abs(table.rect(ofRow: row).minY - table.visibleRect.minY - offset) < 0.5)
    }

    // MARK: Load earlier

    /// New output landing while the older page loads doesn't use up Load earlier's anchor: once the page lands, the row
    /// that was first is on top.
    @Test func anAppendWhileLoadingEarlierKeepsTheLoadAnchor() async throws {
        let appended = TranscriptRow.text(id: "appended", text: "Arrived while loading.", isStreaming: false)
        let model = Model(TranscriptRenderTests.appShapedRows(from: 60), hasMore: true)
        let watch = Watch()
        let loadOlder: @MainActor @Sendable () async -> Bool = { [model, watch] in
            model.replace(TranscriptRenderTests.appShapedRows(from: 60) + [appended], hasMore: true)
            try? await Task.sleep(for: .milliseconds(300))
            watch.afterAppend = watch.firstRowTop()
            model.replace(TranscriptRenderTests.appShapedRows() + [appended], hasMore: false)
            return true
        }
        let probe = await Probe(model)
        let table = try #require(probe.table)
        watch.table = table
        watch.coordinator = probe.coordinator
        // Scrolled a little past the top, so the append (which must keep the reading position) and the page landing
        // (which puts row-60 on top) leave row-60 in different places.
        await probe.scroll(to: 150)
        let before = watch.firstRowTop()
        // Only now: the scroll above, this near the top, loads by itself (#1531). That load was the model's default, which
        // fails and so pauses loading by scrolling; with this one, it could end between `before` and the press (#1543).
        let coordinator = try #require(probe.coordinator)
        try #require(coordinator.core.autoLoadPaused)
        model.loadOlder = loadOlder
        await probe.settle()
        await coordinator.loadEarlier()?.value
        await probe.settle()
        let afterAppend = try #require(watch.afterAppend)
        #expect(abs(afterAppend - (before ?? 0)) < 1, "the append moved row-60 from \(String(describing: before)) to \(afterAppend)")
        let top = try #require(watch.firstRowTop())
        #expect(abs(top) <= Spacing.m, "the row that was first is \(top) points from the top")
    }

    /// A load that prepends nothing (it returned false) leaves the scroll position alone and drops its anchor: a later
    /// prepend that has nothing to do with it keeps the reading position instead of putting row-60 on top.
    @Test func aFailedLoadEarlierKeepsThePositionAndForgetsItsAnchor() async throws {
        let model = Model(TranscriptRenderTests.appShapedRows(from: 60), hasMore: true)
        model.loadOlder = { false }
        let probe = await Probe(model)
        let table = try #require(probe.table)
        let coordinator = try #require(probe.coordinator)
        await probe.scroll(to: 150)
        let first = table.row(at: NSPoint(x: 0, y: table.visibleRect.minY + 1))
        let id = coordinator.items[first - 1].id
        let before = table.rect(ofRow: first).minY - table.visibleRect.minY
        let rowSixty = try #require(coordinator.tableRow(forID: "row-60"))
        try #require(abs(table.rect(ofRow: rowSixty).minY - table.visibleRect.minY) > 2, "row-60 is on top already")
        let offset = table.visibleRect.minY
        await coordinator.loadEarlier()?.value
        await probe.settle()
        #expect(abs(table.visibleRect.minY - offset) < 1, "the failed load moved the scroll from \(offset) to \(table.visibleRect.minY)")
        model.replace(TranscriptRenderTests.appShapedRows(from: 50), hasMore: true)
        await probe.settle()
        let row = try #require(coordinator.tableRow(forID: id))
        let after = table.rect(ofRow: row).minY - table.visibleRect.minY
        #expect(abs(after - before) <= 2, "the first visible row moved from \(before) to \(after)")
    }

    /// Reads row-60's place from inside the load.
    @MainActor final class Watch {
        weak var table: NSTableView?
        weak var coordinator: TranscriptTableCoordinator?
        var afterAppend: CGFloat?

        func firstRowTop() -> CGFloat? {
            guard let table, let row = coordinator?.tableRow(forID: "row-60") else { return nil }
            return table.rect(ofRow: row).minY - table.visibleRect.minY
        }
    }

    // MARK: Context

    /// A context change (here: Retry offered or not) reaches every drawn cell that exists, and cells made later.
    @Test func aContextChangeReachesEveryCell() async throws {
        let probe = try await Self.unpinnedProbe()
        let table = try #require(probe.table)
        func cells() -> [TranscriptDrawnCell] {
            var cells: [TranscriptDrawnCell] = []
            table.enumerateAvailableRowViews { rowView, _ in cells += rowView.subviews.compactMap { $0 as? TranscriptDrawnCell } }
            return cells
        }
        try #require(cells().contains { $0.retry != nil })
        probe.model.offersRetry = false
        await probe.settle()
        #expect(cells().allSatisfy { $0.retry == nil }, "a cell kept the old context")
        await probe.scrollToTop()
        #expect(cells().allSatisfy { $0.retry == nil }, "a cell made after the change has the old context")
    }

    /// Load earlier's cell follows a page loading: disabled while it loads.
    @Test func loadEarlierFollowsTheLoad() async throws {
        let model = Model(Self.rows(), hasMore: true)
        let probe = await Probe(model)
        await probe.scrollToTop()
        let table = try #require(probe.table)
        let cell = try #require(table.view(atColumn: 0, row: 1, makeIfNecessary: false) as? TranscriptLoadEarlierCell)
        #expect(cell.button.isEnabled)
        model.isLoadingOlder = true
        await probe.settle()
        #expect(!cell.button.isEnabled)
        model.isLoadingOlder = false
        await probe.settle()
        #expect(cell.button.isEnabled)
    }

    // MARK: Accessibility

    /// Asks the table for every row's view, as an accessibility client walking the table does.
    static func realizeEveryRow(_ table: NSTableView) {
        for row in 0 ..< table.numberOfRows { _ = table.view(atColumn: 0, row: row, makeIfNecessary: true) }
    }

    /// An accessibility walk (every row's view asked for) makes no hosting root and schedules no height pass: every
    /// row is a drawn cell (or Load earlier), cheap at any distance (ADR 0014).
    @Test func anAccessibilityWalkMakesNoHostingRoot() async throws {
        let probe = await Probe(Model(TranscriptLargeConversation.rows(), hasMore: true))
        let table = try #require(probe.table)
        let coordinator = try #require(probe.coordinator)
        await probe.settle { coordinator.layoutStore.isIdle && !coordinator.hasPendingLandings }
        coordinator.counters = .init()
        Self.realizeEveryRow(table)
        #expect(coordinator.showsNoHostingRoot)
        #expect(coordinator.counters.placeholders == 0, "every row laid out: \(coordinator.counters)")
        await runMainLoop(for: 0.3)
        #expect(coordinator.counters.heightPasses == 0, "the walk changed heights: \(coordinator.counters)")
    }

    /// The app's large conversation goes idle once it has settled, at the bottom and after a 4000-point scroll up (one
    /// scroll-wheel step of the UI test): no height pass, scroll or run-loop block keeps the main thread busy, and the
    /// scroll makes a bounded number of cells.
    @Test func theLargeConversationGoesIdleAfterSettlingAndScrolling() async throws {
        let probe = await Probe(Model(TranscriptLargeConversation.rows(), hasMore: true))
        let coordinator = try #require(probe.coordinator)
        let clip = try #require(probe.scrollView?.contentView)
        func expectIdle(_ label: String) async {
            coordinator.counters = .init()
            await runMainLoop(for: 1)
            let work = coordinator.counters
            #expect(work.heightPasses == 0 && work.heightChanges == 0 && work.scrolls == 0
                && work.nextTurnBlocks == 0 && work.animationSteps == 0, "\(label): still working \(work)")
        }
        await expectIdle("at the bottom")
        coordinator.counters = .init()
        clip.scroll(to: NSPoint(x: 0, y: max(0, clip.bounds.minY - 4000)))
        probe.scrollView?.reflectScrolledClipView(clip)
        await probe.settle()
        #expect(coordinator.counters.drawnCellsMade <= 20, "the scroll made \(coordinator.counters.drawnCellsMade) cells")
        await expectIdle("after scrolling")
        var rowViews = 0
        probe.table?.enumerateAvailableRowViews { _, _ in rowViews += 1 }
        #expect(rowViews <= 40, "\(rowViews) row views")
    }

    // MARK: Travelling with the wheel

    /// One scroll-wheel gesture of `delta` points (positive toward the top), as the scroll view handles a trackpad's:
    /// a live scroll (its start and end notifications, a `didLiveScroll` per step) moving the clip view in `steps` steps,
    /// each followed by a short run of the run loop. (Synthesized phased wheel events can't be used here: the scroll view
    /// then tracks the gesture by pulling events through the window server, which blocks a test process.)
    static func wheel(_ scrollView: NSScrollView, by delta: Double, steps: Int = 16) async {
        let center = NotificationCenter.default
        let clip = scrollView.contentView
        center.post(name: NSScrollView.willStartLiveScrollNotification, object: scrollView)
        for _ in 0 ..< steps {
            let bottom = max(0, (scrollView.documentView?.frame.height ?? 0) - clip.bounds.height)
            let target = min(bottom, max(0, clip.bounds.minY - delta / Double(steps)))
            clip.scroll(to: NSPoint(x: clip.bounds.minX, y: target))
            scrollView.reflectScrolledClipView(clip)
            center.post(name: NSScrollView.didLiveScrollNotification, object: scrollView)
            await runMainLoop(for: 0.004)
        }
        center.post(name: NSScrollView.didEndLiveScrollNotification, object: scrollView)
    }

    /// The trip `TranscriptScrollPerfUITests` makes, with legacy scrollers as in the VM lane: the large conversation,
    /// walked like an accessibility client after every wheel gesture, scrolled to the top, one earlier page loaded there
    /// (the last one, as `AgentSession` gives it), on to the top again, then back down. Each gesture must move its full
    /// distance (nothing restores an older position) until the bottom, where the last row is in view and drawn.
    @Test func theLargeConversationTravelsToTheTopAndBackWithTheWheel() async throws {
        let model = Model(TranscriptLargeConversation.rows(), hasMore: true)
        model.loadOlder = { [model] in
            model.replace(TranscriptLargeConversation.rows(newest: 241), hasMore: false)
            return true
        }
        let probe = await Probe(model)
        let table = try #require(probe.table)
        let coordinator = try #require(probe.coordinator)
        let scrollView = try #require(probe.scrollView)
        scrollView.scrollerStyle = .legacy
        await probe.settle()
        func walk() async {
            Self.realizeEveryRow(table)
            await probe.settle()
        }
        func travel(up: Bool, label: String, fullSteps: Bool) async {
            let step = 8000.0
            var steps = 0
            func arrived() -> Bool { up ? table.visibleRect.minY <= 0.5 : Self.isAtBottom(probe) }
            while !arrived(), steps < 40, !Task.isCancelled {
                let before = table.visibleRect.minY
                let bottom = table.bounds.height - table.visibleRect.height
                await Self.wheel(scrollView, by: up ? step : -step)
                await walk()
                steps += 1
                let moved = table.visibleRect.minY - before
                let expected = up ? -min(step, before) : min(step, bottom - before)
                if fullSteps ? abs(moved - expected) > 1 : abs(moved) < 1 {
                    Issue.record("\(label): gesture \(steps) moved \(moved) of \(expected) from \(before); \(coordinator.counters)")
                    return
                }
            }
            #expect(arrived(), "\(label): not there after \(steps) gestures: \(table.visibleRect) of \(table.bounds)")
        }
        await walk()
        await travel(up: true, label: "up", fullSteps: false)
        await coordinator.loadEarlier()?.value
        await probe.settle()
        await walk()
        try #require(coordinator.items.count == 242, "\(coordinator.items.count) items after Load earlier")
        await travel(up: true, label: "up again", fullSteps: false)
        await travel(up: false, label: "down", fullSteps: true)
        let last = try #require(coordinator.tableRow(forID: "last"))
        #expect(table.rect(ofRow: last).intersects(table.visibleRect), "the last row is not in view: \(table.rect(ofRow: last)) vs \(table.visibleRect)")
        let view = table.view(atColumn: 0, row: last, makeIfNecessary: false)
        #expect(view is TranscriptDrawnCell, "the last row is \(String(describing: view))")
        #expect(probe.ink() > 1000, "the bottom drew nothing")
    }

    // MARK: Focus

    /// Clicking blank transcript space must not take focus from the Composer: the table never becomes first responder
    /// and only what lives inside a row may: a drawn cell, Load earlier's button.
    @Test func theTableNeverTakesFocusItself() async throws {
        let probe = await Probe(Model(Self.rows(), hasMore: true))
        let table = try #require(probe.table)
        #expect(!table.acceptsFirstResponder)
        #expect(!table.validateProposedFirstResponder(table, for: nil))
        var cell: TranscriptDrawnCell?
        table.enumerateAvailableRowViews { rowView, _ in cell = cell ?? rowView.subviews.compactMap { $0 as? TranscriptDrawnCell }.first }
        let drawn = try #require(cell)
        #expect(table.validateProposedFirstResponder(drawn, for: nil))
        let rowView = try #require(drawn.superview)
        #expect(!table.validateProposedFirstResponder(rowView, for: nil))
        let loadEarlier = try #require(table.view(atColumn: 0, row: 1, makeIfNecessary: true) as? TranscriptLoadEarlierCell)
        #expect(table.validateProposedFirstResponder(loadEarlier.button, for: nil))
    }
}
