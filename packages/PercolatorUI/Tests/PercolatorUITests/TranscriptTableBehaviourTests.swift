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

    /// `rows()` with a row that keeps its hosting cell (unrecognized output, until #742) after every third and at the
    /// end: the cell plumbing tests need hosted cells in view whatever has been laid out (every other app-shaped row
    /// draws, ADR 0014).
    static func hostedRows() -> [TranscriptRow] {
        func hosted(_ index: Int) -> TranscriptRow { .notice(id: "hosted-\(index)", .object(["type": .string("mystery")])) }
        return rows().enumerated().flatMap { index, row in index % 3 == 2 ? [row, hosted(index)] : [row] } + [hosted(-1)]
    }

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

    private static func firstCell(_ probe: Probe) -> TranscriptCell? {
        // Pinned at the bottom, so the top rows have no cell: take one that shows.
        guard let table = probe.table else { return nil }
        let shown = table.rows(in: table.visibleRect)
        return (shown.location ..< shown.location + shown.length).lazy
            .compactMap { table.view(atColumn: 0, row: $0, makeIfNecessary: false) as? TranscriptCell }.first
    }

    @Test func cellsCarryTheEnvironmentsReader() async throws {
        let reader = MessageReader(synthesizer: SilentSpeechSynthesizer())
        let model = Model(Self.hostedRows(), hasMore: false)
        model.reader = reader
        let probe = await Probe(model)
        let cell = try #require(Self.firstCell(probe))
        #expect(cell.rootView.messageActionContext.reader === reader)
    }

    @Test func changingTheReaderRefreshesExistingCells() async throws {
        let first = MessageReader(synthesizer: SilentSpeechSynthesizer())
        let second = MessageReader(synthesizer: SilentSpeechSynthesizer())
        let model = Model(Self.hostedRows(), hasMore: false)
        model.reader = first
        let probe = await Probe(model)
        try #require(Self.firstCell(probe)?.rootView.messageActionContext.reader === first)
        model.reader = second
        await probe.settle()
        #expect(Self.firstCell(probe)?.rootView.messageActionContext.reader === second)
        model.reader = nil
        await probe.settle()
        #expect(Self.firstCell(probe)?.rootView.messageActionContext.reader == nil)
    }

    @Test func changingTheProviderInfoRefreshesExistingCells() async throws {
        let codex = ProviderInfo(id: ProviderID("codex"), displayName: "Codex", available: true, cost: false)
        let model = Model(Self.hostedRows(), hasMore: false)
        model.providerInfo = codex
        let probe = await Probe(model)
        try #require(Self.firstCell(probe)?.rootView.providerInfo == codex)
        model.providerInfo = nil
        await probe.settle()
        #expect(Self.firstCell(probe)?.rootView.providerInfo == nil)
        model.providerInfo = codex
        await probe.settle()
        #expect(Self.firstCell(probe)?.rootView.providerInfo == codex)
    }

    private static func previewer() -> LinkPreviewer {
        LinkPreviewer(hostName: nil, lookup: { _ in .unavailable }, cached: { _ in nil }, open: { _, _ in })
    }

    @Test func aNewLinkPreviewerReachesExistingCells() async throws {
        let first = Self.previewer()
        let second = Self.previewer()
        let model = Model(Self.hostedRows(), hasMore: false)
        model.linkPreviewer = first
        let probe = await Probe(model)
        try #require(Self.firstCell(probe)?.rootView.linkPreviewer === first)
        model.linkPreviewer = second
        await probe.settle()
        #expect(Self.firstCell(probe)?.rootView.linkPreviewer === second)
        model.linkPreviewer = nil
        await probe.settle()
        #expect(Self.firstCell(probe)?.rootView.linkPreviewer == nil)
    }

    /// Identity-compared: handing the table the same previewer again doesn't refresh the cells (a cell marked with
    /// another previewer keeps it).
    @Test func theSameLinkPreviewerDoesNotRefreshCells() async throws {
        let previewer = Self.previewer()
        let model = Model(Self.hostedRows(), hasMore: false)
        model.linkPreviewer = previewer
        let probe = await Probe(model)
        let cell = try #require(Self.firstCell(probe))
        let marker = Self.previewer()
        cell.rootView.linkPreviewer = marker
        model.linkPreviewer = previewer
        await probe.settle()
        #expect(cell.rootView.linkPreviewer === marker)
        model.linkPreviewer = Self.previewer()
        await probe.settle()
        #expect(cell.rootView.linkPreviewer !== marker)
    }

    private static func queueActions(canEdit: Bool, revision: Int) -> QueueActions {
        QueueActions(sendNow: { _ in }, cancel: { _ in }, edit: { _ in }, canEdit: canEdit, revision: revision)
    }

    @Test func changingTheQueueActionsRevisionRefreshesExistingCells() async throws {
        let model = Model(Self.hostedRows(), hasMore: false)
        model.queue = Self.queueActions(canEdit: true, revision: 1)
        let probe = await Probe(model)
        try #require(Self.firstCell(probe)?.rootView.messageActionContext.queue?.canEdit == true)
        model.queue = Self.queueActions(canEdit: false, revision: 2)
        await probe.settle()
        #expect(Self.firstCell(probe)?.rootView.messageActionContext.queue?.canEdit == false)
        model.queue = nil
        await probe.settle()
        #expect(Self.firstCell(probe)?.rootView.messageActionContext.queue == nil)
    }

    @Test func changingTheForkActionRevisionRefreshesExistingCells() async throws {
        let model = Model(Self.hostedRows(), hasMore: false)
        model.fork = ForkAction(perform: { _ in }, revision: 0)
        let probe = await Probe(model)
        try #require(Self.firstCell(probe)?.rootView.messageActionContext.fork?.revision == 0)
        model.fork = ForkAction(perform: { _ in }, revision: 1)
        await probe.settle()
        #expect(Self.firstCell(probe)?.rootView.messageActionContext.fork?.revision == 1)
        model.fork = nil
        await probe.settle()
        #expect(Self.firstCell(probe)?.rootView.messageActionContext.fork == nil)
    }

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
        probe.model.followRequest += 1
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
        probe.model.width = 600
        await probe.settle()
        let during = coordinator.counters.widthNotedRows
        #expect(during > 0 && during < table.numberOfRows / 2, "the resize step noted \(during) of \(table.numberOfRows) rows")
        expectAnchored("during the resize")
        coordinator.liveResizeOverride = false
        coordinator.counters = .init()
        coordinator.liveResizeEnded()
        await probe.settle()
        #expect(coordinator.counters.widthNotedRows == table.numberOfRows, "the end noted \(coordinator.counters.widthNotedRows) rows")
        expectAnchored("after the resize")
        #expect(coordinator.scroller.pin.isPinned == false)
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
        probe.model.followRequest += 1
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

    /// Pinned, an expansion near the bottom animates and the bottom stays in view at every step; opening, measuring and
    /// new output never animate a height.
    @Test func anExpansionWhilePinnedKeepsTheBottom() async throws {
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
        #expect(coordinator.counters.heightAnimations == 0, "a measurement animated: \(coordinator.counters)")
        Self.expectFollowing(probe)
        coordinator.reduceMotionOverride = false
        let row = try #require(coordinator.tableRow(forID: "last-tool"))
        let collapsed = table.rect(ofRow: row).height
        coordinator.rowState.toggle("last-tool", default: false)
        for _ in 0 ..< 20 {
            await runMainLoop(for: 0.02)
            #expect(Self.newestRowIsInView(probe), "the newest row slid out of view mid-animation")
            #expect(coordinator.scroller.pin.isPinned, "unpinned mid-animation")
        }
        await probe.settle()
        #expect(coordinator.counters.heightAnimations >= 1)
        #expect(table.rect(ofRow: row).height > collapsed + 100)
        Self.expectFollowing(probe)
    }

    // MARK: Load earlier

    /// New output landing while the older page loads doesn't use up Load earlier's anchor: once the page lands, the row
    /// that was first is on top.
    @Test func anAppendWhileLoadingEarlierKeepsTheLoadAnchor() async throws {
        let appended = TranscriptRow.text(id: "appended", text: "Arrived while loading.", isStreaming: false)
        let model = Model(TranscriptRenderTests.appShapedRows(from: 60), hasMore: true)
        let watch = Watch()
        model.loadOlder = { [model, watch] in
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
        try await #require(probe.coordinator).loadEarlier()?.value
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

    /// A context change (here: Retry offered or not) reaches every cell that exists, shown, prefetched or prepared,
    /// and cells made later.
    @Test func aContextChangeReachesEveryCell() async throws {
        let probe = try await Self.unpinnedProbe(Self.hostedRows())
        let table = try #require(probe.table)
        let coordinator = try #require(probe.coordinator)
        probe.model.offersRetry = false
        await probe.settle()
        var cells: [TranscriptCell] = Array(coordinator.prepared.values)
        table.enumerateAvailableRowViews { rowView, _ in cells += rowView.subviews.compactMap { $0 as? TranscriptCell } }
        #expect(!cells.isEmpty)
        #expect(cells.allSatisfy { $0.rootView.retry == nil }, "a cell kept the old context")
        await probe.scrollToTop()
        var later: [TranscriptCell] = []
        table.enumerateAvailableRowViews { rowView, _ in later += rowView.subviews.compactMap { $0 as? TranscriptCell } }
        #expect(later.allSatisfy { $0.rootView.retry == nil }, "a cell made after the change has the old context")
    }

    // MARK: Accessibility

    /// Asks the table for every row's view, as an accessibility client walking the table does.
    static func realizeEveryRow(_ table: NSTableView) {
        for row in 0 ..< table.numberOfRows { _ = table.view(atColumn: 0, row: row, makeIfNecessary: true) }
    }

    /// A hosted row the walk left a placeholder, scrolled into view while that row view still exists, gets its hosted
    /// cell in place (the placeholder is upgraded, not left showing).
    @Test func aWalkedPlaceholderScrolledIntoViewIsUpgradedInPlace() async throws {
        // Every row hosted (unrecognized output, #742).
        let rows = (0 ..< 120).map { TranscriptRow.notice(id: "hosted-\($0)", .object(["type": .string("mystery \($0)")])) }
        let probe = await Probe(Model(rows, hasMore: false))
        let table = try #require(probe.table)
        let coordinator = try #require(probe.coordinator)
        let clip = try #require(probe.scrollView?.contentView)
        await probe.settle { coordinator.layoutStore.isIdle && !coordinator.hasPendingLandings }
        Self.realizeEveryRow(table)
        #expect(coordinator.counters.placeholders > 0)
        clip.scroll(to: NSPoint(x: 0, y: table.bounds.height / 2))
        probe.scrollView?.reflectScrolledClipView(clip)
        await probe.settle()
        #expect(coordinator.counters.upgrades > 0, "\(coordinator.counters)")
        let visible = table.rows(in: table.visibleRect)
        let shown = (visible.lowerBound ..< visible.upperBound).filter { $0 > 0 && $0 <= rows.count }
            .map { table.view(atColumn: 0, row: $0, makeIfNecessary: false) }
        #expect(!shown.isEmpty && shown.allSatisfy { $0 is TranscriptCell })
    }

    /// An accessibility walk (every row's view asked for) makes no hosted cell for rows far from the viewport and
    /// schedules no measurement: they get placeholders.
    @Test func anAccessibilityWalkHostsNoRowFarFromTheViewport() async throws {
        let probe = await Probe(Model(TranscriptLargeConversation.rows(), hasMore: true))
        let table = try #require(probe.table)
        let coordinator = try #require(probe.coordinator)
        coordinator.counters = .init()
        Self.realizeEveryRow(table)
        #expect(coordinator.counters.cellsMade <= 4, "the walk hosted \(coordinator.counters.cellsMade) new cells")
        // Far hosted rows get placeholders; drawn rows need none.
        #expect(coordinator.counters.placeholders > 0, "no placeholders")
        let visible = table.visibleRect
        for row in 1 ..< table.numberOfRows - 1 where !table.rect(ofRow: row).intersects(visible.insetBy(dx: 0, dy: -2 * visible.height)) {
            let view = table.view(atColumn: 0, row: row, makeIfNecessary: false)
            // A drawn cell is a view and a finished layout, no hosting root: cheap at any distance (ADR 0014).
            #expect(!(view is TranscriptCell), "row \(row), far away, is \(String(describing: view))")
        }
        await runMainLoop(for: 0.3)
        // Only rows near the viewport that had no view yet are hosted, and only they are measured.
        #expect(coordinator.counters.measurements <= coordinator.counters.cellsMade, "the walk measured far rows: \(coordinator.counters)")
    }

    /// Rows that got placeholders during a walk, scrolled into view while those row views still exist, are hosted,
    /// drawn and measured, and the reading position holds.
    @Test func placeholderedRowsScrolledIntoViewAreHostedAndDrawn() async throws {
        // Rows that stay hosted (unrecognized output, #742) among drawn ones: those get placeholders far away.
        let rows = TranscriptLargeConversation.rows().enumerated().flatMap { index, row in
            [row, TranscriptRow.notice(id: "hosted-\(index)", .object(["type": .string("mystery")]))]
        }
        let probe = await Probe(Model(rows, hasMore: true))
        let table = try #require(probe.table)
        let coordinator = try #require(probe.coordinator)
        let clip = try #require(probe.scrollView?.contentView)
        // Every row resolved (drawn or hosted): a row still waiting for its layout keeps its placeholder by design.
        await probe.settle { coordinator.layoutStore.isIdle && !coordinator.hasPendingLandings }
        Self.realizeEveryRow(table)
        // Same turn: the table still holds the placeholder row views when the rows come into view.
        clip.scroll(to: NSPoint(x: 0, y: table.bounds.height / 2))
        probe.scrollView?.reflectScrolledClipView(clip)
        let row = table.row(at: NSPoint(x: 0, y: table.visibleRect.minY + 1))
        let before = table.rect(ofRow: row).minY - table.visibleRect.minY
        await probe.settle()
        let after = table.rect(ofRow: row).minY - table.visibleRect.minY
        #expect(abs(after - before) <= 2, "the first visible row moved from \(before) to \(after)")
        // The walk left placeholders; none stays in view (below), whether its row view was upgraded in place or remade.
        #expect(coordinator.counters.placeholders > 0, "the walk made no placeholder: \(coordinator.counters)")
        var shown: [NSView?] = []
        let visible = table.rows(in: table.visibleRect)
        for index in visible.lowerBound ..< visible.upperBound where index > 0 && index < table.numberOfRows - 1 {
            shown.append(table.view(atColumn: 0, row: index, makeIfNecessary: false))
        }
        // Hosted, or drawn from its layout (ADR 0014): never a placeholder left in view.
        #expect(!shown.isEmpty && shown.allSatisfy { $0 is TranscriptCell || $0 is TranscriptDrawnCell },
                "rows in view: \(shown.map { String(describing: $0.map { type(of: $0) }) })")
        #expect(probe.ink() > 1000, "the placeholdered rows drew nothing")
        for index in visible.lowerBound ..< visible.upperBound where index > 0 && index < table.numberOfRows - 1
            && table.view(atColumn: 0, row: index, makeIfNecessary: false) is TranscriptCell {
            guard case .row(let item) = coordinator.items[index - 1], let measured = coordinator.measuredHeight(of: item, width: 764) else { continue }
            // Measured, not estimated: within 1% (a hosted 7,200-point table settles a few points from a fresh measure).
            #expect(abs(table.rect(ofRow: index).height - measured) <= measured / 100, "row \(index) is \(table.rect(ofRow: index).height) high, measured \(measured)")
        }
    }

    /// Rows that render far shorter than their estimate: lines starting with `|` but no table (no separator row), which
    /// the estimator counts as table rows and markdown joins into one paragraph.
    static func overestimatedRows(_ count: Int) -> [TranscriptRow] {
        (0 ..< count).map { .text(id: "pipe-\($0)", text: String(repeating: "|pipe \($0)\n", count: 120), isStreaming: false) }
    }

    /// After a walk, visible rows measuring much shorter than their estimates pull rows that got placeholders into view
    /// with no scroll (the anchor, at the top, stays put): those rows are hosted and drawn too.
    @Test func placeholderedRowsPulledIntoViewByShrinkingRowsAreHosted() async throws {
        let rows = Self.overestimatedRows(40)
        let probe = await Probe(Model(rows, hasMore: false))
        let table = try #require(probe.table)
        let coordinator = try #require(probe.coordinator)
        let clip = try #require(probe.scrollView?.contentView)
        let measured = try #require(coordinator.measuredHeight(of: rows[0], width: 764))
        let estimate = RowHeightEstimator.height(for: .row(rows[0]), width: 764)
        try #require(estimate > measured * 4, "the fixture isn't overestimated: \(estimate) vs \(measured)")
        Self.realizeEveryRow(table)
        // Same turn: to the top, where the rows are still estimates; measuring them shrinks them by many viewports.
        clip.scroll(to: .zero)
        probe.scrollView?.reflectScrolledClipView(clip)
        // The scroll is the person's: its tick measures within a budget (#629), so at once only the first rows may have
        // shrunk; settled, the rest have.
        func expectHosted(_ label: String, atLeast minimum: Int) {
            var shown: [NSView?] = []
            let visible = table.rows(in: table.visibleRect)
            for index in visible.lowerBound ..< visible.upperBound where index > 0 && index < table.numberOfRows - 1 {
                shown.append(table.view(atColumn: 0, row: index, makeIfNecessary: false))
            }
            #expect(shown.count >= minimum && shown.allSatisfy { $0 is TranscriptCell || $0 is TranscriptDrawnCell },
                    "\(label): rows in view: \(shown.map { String(describing: $0.map { type(of: $0) }) })")
        }
        // Before the run loop turns: nothing else (a cell's late report, say) may be what upgrades them.
        probe.host.layoutSubtreeIfNeeded()
        expectHosted("at once", atLeast: 1)
        await probe.settle()
        #expect(table.visibleRect.minY == 0)
        expectHosted("settled", atLeast: 3)
        #expect(probe.ink() > 1000, "the rows in view drew nothing")
    }

    /// The app's large conversation goes idle once it has settled, at the bottom and after a 4000-point scroll up (one
    /// scroll-wheel step of the UI test): no height pass, measurement, scroll or run-loop block keeps the main thread
    /// busy, and the scroll makes a bounded number of cells.
    @Test func theLargeConversationGoesIdleAfterSettlingAndScrolling() async throws {
        let probe = await Probe(Model(TranscriptLargeConversation.rows(), hasMore: true))
        let coordinator = try #require(probe.coordinator)
        let clip = try #require(probe.scrollView?.contentView)
        func expectIdle(_ label: String) async {
            coordinator.counters = .init()
            await runMainLoop(for: 1)
            let work = coordinator.counters
            #expect(work.heightPasses == 0 && work.measurements == 0 && work.heightChanges == 0 && work.scrolls == 0
                && work.nextTurnBlocks == 0 && work.animationSteps == 0, "\(label): still working \(work)")
        }
        await expectIdle("at the bottom")
        coordinator.counters = .init()
        clip.scroll(to: NSPoint(x: 0, y: max(0, clip.bounds.minY - 4000)))
        probe.scrollView?.reflectScrolledClipView(clip)
        await probe.settle()
        #expect(coordinator.counters.cellsMade <= 20, "the scroll made \(coordinator.counters.cellsMade) cells")
        await expectIdle("after scrolling")
        var rowViews = 0
        probe.table?.enumerateAvailableRowViews { _, _ in rowViews += 1 }
        #expect(rowViews + coordinator.prepared.count <= 40, "\(rowViews) row views and \(coordinator.prepared.count) prepared cells")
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
    /// (the last one, as `AgentSession` gives it), on to the top again, then back down. On the way down every row is
    /// measured, so each gesture must move its full distance (nothing restores an older position) until the bottom, where
    /// the last row is in view, hosted and drawn.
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
        #expect(view is TranscriptCell || view is TranscriptDrawnCell, "the last row is \(String(describing: view))")
        #expect(probe.ink() > 1000, "the bottom drew nothing")
    }

    // MARK: Focus

    /// Clicking blank transcript space must not take focus from the Composer: the table never becomes first responder
    /// and only what lives inside a row may. (Whether a row's hosting view takes focus on a blank click is for the UI run.)
    @Test func theTableNeverTakesFocusItself() async throws {
        let probe = await Probe(Model(Self.hostedRows(), hasMore: false))
        let table = try #require(probe.table)
        #expect(!table.acceptsFirstResponder)
        #expect(!table.validateProposedFirstResponder(table, for: nil))
        var cell: TranscriptCell?
        table.enumerateAvailableRowViews { rowView, _ in cell = cell ?? rowView.subviews.compactMap { $0 as? TranscriptCell }.first }
        let hosted = try #require(cell?.subviews.first)
        #expect(table.validateProposedFirstResponder(hosted, for: nil))
        let rowView = try #require(cell?.superview)
        #expect(!table.validateProposedFirstResponder(rowView, for: nil))
    }
}
