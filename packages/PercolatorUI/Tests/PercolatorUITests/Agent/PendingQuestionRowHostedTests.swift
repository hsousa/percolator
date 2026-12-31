#if os(macOS)
import AppKit
import PercolatorClient
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

/// #939: on the Mac a pending question is the transcript's last row, a hosted cell (its fields need focus) at the height
/// its card takes, following the card as it grows; answered, the row goes and the call's record shows.
@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct PendingQuestionRowHostedTests {
    typealias Source = IncrementalTranscriptTests.Source

    static let questions = [
        UserQuestion(question: "Where should it go?", header: "Placement", options: [
            QuestionOption(label: "Inline (Recommended)", description: "Scrolls with the transcript.", preview: nil),
            QuestionOption(label: "Pinned", description: nil, preview: nil),
        ], multiSelect: false),
    ]

    static let request = PermissionRequest(id: "q", toolName: "AskUserQuestion", toolUseID: nil, input: .object([:]),
                                           description: nil, questions: questions)

    static func event(_ seq: UInt64, _ event: AgentEvent) -> AgentStreamEvent {
        AgentStreamEvent(agentID: Source.agent, seq: seq, event: event)
    }

    /// A surface over a one-prompt conversation asking `request`, in an unseen window, once the table shows the card.
    private func surface() async -> (NSWindow, AgentSession, Source) {
        let source = Source([.user(UserMessage(id: "u", text: "go", parentToolUseID: nil))])
        let session = AgentSession(agent: Source.agent, source: { source }, flushInterval: .zero)
        session.start()
        #expect(await waitUntil { session.phase == .live && !session.conversation.items.isEmpty })
        source.feed.yield(Self.event(2, .permissionRequested(Self.request)))
        #expect(await waitUntil { session.pendingRequests.map(\.id) == ["q"] })
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view(session))
        window.contentView?.layoutSubtreeIfNeeded()
        #expect(await waitUntil { self.cell(in: window) != nil })
        return (window, session, source)
    }

    /// The host's layout stores, one per agent: what makes the kept table retarget on a switch (ADR 0016).
    private let layouts = TranscriptLayoutStores()

    private func view(_ session: AgentSession) -> AnyView {
        AnyView(AgentSurfaceView(session: session, activity: AgentActivity())
            .environment(\.transcriptLayouts, TranscriptLayoutSource(stores: layouts, agent: session.agentID)))
    }

    static func count<View: NSView>(_ type: View.Type, in view: NSView) -> Int {
        (view is View ? 1 : 0) + view.subviews.reduce(0) { $0 + count(type, in: $1) }
    }

    private func coordinator(in window: NSWindow) -> TranscriptTableCoordinator? {
        window.contentView.flatMap { TranscriptRenderTests.Probe.find(TranscriptTableView.self, in: $0) }?.coordinator
    }

    private func cell(in window: NSWindow) -> TranscriptPendingQuestionCell? {
        window.contentView.flatMap { TranscriptRenderTests.Probe.find(TranscriptPendingQuestionCell.self, in: $0) }
    }

    private func rowHeight(_ window: NSWindow) -> Double? {
        guard let coordinator = coordinator(in: window), let table = coordinator.tableView,
              let row = coordinator.tableRow(forID: PendingQuestion.questionsID) else { return nil }
        // Under its gap (#1338): the card's own height.
        return Double(table.rect(ofRow: row).height) - coordinator.gap(ofTableRow: row)
    }

    /// #1703: a request arriving, and the first one going, change the live card in place: one cell, the answers kept.
    @Test func requestsJoinAndLeaveTheSameCard() async throws {
        let (window, session, source) = await surface()
        let card = try #require(cell(in: window))
        session.questionDraftBinding(for: [Self.request]).wrappedValue.pick(option: 1, question: 0)
        var second = Self.request
        second.id = "q2"
        source.feed.yield(Self.event(3, .permissionRequested(second)))
        #expect(await waitUntil { self.coordinator(in: window)?.items.last { if case .row = $0 { true } else { false } }
            .map { if case .row(.pendingQuestion(let pending)) = $0 { pending.requests.count == 2 } else { false } } ?? false })
        #expect(cell(in: window) === card)
        #expect(Self.count(TranscriptPendingQuestionCell.self, in: try #require(window.contentView)) == 1)
        #expect(session.questionDraft.isSelected(option: 1, question: 0))
        source.feed.yield(Self.event(4, .permissionResolved(PermissionResolution(requestID: "q", outcome: .cancelled))))
        #expect(await waitUntil { session.pendingRequests.map(\.id) == ["q2"] })
        await runMainLoop(for: 0.05)
        #expect(cell(in: window) === card)
        window.close()
        await session.stop()
    }

    @Test func theCardIsTheLastRowAtItsCardsHeight() async throws {
        let (window, session, _) = await surface()
        let coordinator = try #require(coordinator(in: window))
        let last = try #require(coordinator.items.last { if case .row = $0 { true } else { false } })
        #expect(last.id == PendingQuestion.questionsID)
        // Laid out: the row is as tall as the card (chip, header, two options, Other, footer), not a placeholder.
        #expect(await waitUntil { (self.rowHeight(window) ?? 0) > 200 })
        let cell = try #require(cell(in: window))
        #expect(await waitUntil { abs(Double(cell.bounds.height) - (self.rowHeight(window) ?? 0)) < 1 })
        // The row follows the card's report after the table's pass.
        #expect(await waitUntil { abs((cell.measured ?? 0) - (self.rowHeight(window) ?? 0)) < 1 }, "the row is the card's reported height")
        #expect(Self.count(TranscriptPendingQuestionCell.self, in: try #require(window.contentView)) == 1)
        window.close()
        await session.stop()
    }

    /// The table lets the card's controls take a click (else it keeps every mouse-down: no option, tab, Skip or Add note).
    @Test func theCardTakesClicks() async throws {
        let (window, session, _) = await surface()
        let table = try #require(coordinator(in: window)?.tableView)
        let cell = try #require(cell(in: window))
        let inner = try #require(cell.subviews.first)
        #expect(table.validateProposedFirstResponder(inner, for: nil))
        #expect(table.validateProposedFirstResponder(cell, for: nil))
        window.close()
        await session.stop()
    }

    /// #770: the card's hover follows the table's pointer (SwiftUI's never fired in the VM), located from the hosted
    /// card's top-left; off the table it is nowhere.
    @Test func theCardFollowsTheTablesPointer() async throws {
        let (window, session, _) = await surface()
        let coordinator = try #require(coordinator(in: window))
        let table = try #require(coordinator.tableView)
        let cell = try #require(cell(in: window))
        #expect(await waitUntil { (self.rowHeight(window) ?? 0) > 200 && cell.bounds.height > 200 })
        let hosting = try #require(cell.subviews.first)
        // 10 points into the card from its top-left, in the window.
        let topLeft = hosting.convert(NSPoint(x: 10, y: hosting.isFlipped ? 10 : hosting.bounds.height - 10), to: nil)
        #expect(cell.pointer.location == nil)
        coordinator.pointerMoved(toWindow: topLeft)
        let location = try #require(cell.pointer.location)
        #expect(abs(location.x - 10) < 0.5 && abs(location.y - 10) < 0.5, "\(location)")
        // Outside the table's visible rect (left of it): nowhere, as when the pointer leaves.
        coordinator.pointerMoved(toWindow: table.convert(NSPoint(x: table.visibleRect.minX - 5, y: table.visibleRect.midY), to: nil))
        #expect(cell.pointer.location == nil)
        coordinator.pointerMoved(toWindow: topLeft)
        #expect(cell.pointer.location != nil)
        coordinator.pointerMoved(toWindow: nil)
        #expect(cell.pointer.location == nil)
        window.close()
        await session.stop()
    }

    /// The card taller than its hosting view (a row not yet grown to it) stays at that view's top, its pointer space too:
    /// centred, the pointer (from the hosting view's top-left) hit the row half the overflow away.
    @Test func anOverflowingCardKeepsItsPointerSpaceAtTheTop() async throws {
        @MainActor final class Frames { var named: CGRect?; var global: CGRect? }
        let frames = Frames()
        let hosting = NSHostingView(rootView: QuestionPointerSpace {
            Color.red.frame(height: 300)
                .onGeometryChange(for: [CGRect].self) { [$0.frame(in: .named(QuestionPointer.space)), $0.frame(in: .global)] } action: {
                    frames.named = $0[0]
                    frames.global = $0[1]
                }
        })
        hosting.sizingOptions = []
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 600))
        window.contentView?.addSubview(hosting)
        // The hosting view's top at the content's top, first as tall as the card, then shorter than it.
        hosting.frame = NSRect(x: 0, y: 300, width: 400, height: 300)
        hosting.layoutSubtreeIfNeeded()
        #expect(await waitUntil { frames.global != nil })
        let fitting = try #require(frames.global)
        hosting.frame = NSRect(x: 0, y: 500, width: 400, height: 100)
        hosting.layoutSubtreeIfNeeded()
        #expect(await staysFalse(for: .milliseconds(200)) { frames.global != fitting }, "\(String(describing: frames.global))")
        #expect(frames.named?.minY == 0)
        window.close()
    }

    /// Opening the note grows the card: the row follows its height.
    @Test func theRowFollowsTheCardsHeight() async throws {
        let (window, session, _) = await surface()
        #expect(await waitUntil { (self.rowHeight(window) ?? 0) > 200 })
        let before = try #require(rowHeight(window))
        session.questionDraftBinding(for: [Self.request]).wrappedValue.openNotes(question: 0)
        #expect(await waitUntil { (self.rowHeight(window) ?? 0) > before + 20 })
        window.close()
        await session.stop()
    }

    /// A second agent's session over `count` prompts, nothing pending.
    private func other(_ count: Int) async -> AgentSession {
        let id = AgentID(host: Source.agent.host, local: "other")
        let source = Source((0 ..< count).map { .user(UserMessage(id: "o\($0)", text: "line \($0)", parentToolUseID: nil)) })
        let session = AgentSession(agent: id, source: { source }, flushInterval: .zero)
        session.start()
        #expect(await waitUntil { session.phase == .live && session.conversation.items.count == count })
        return session
    }

    private func show(_ session: AgentSession, in window: NSWindow) {
        (window.contentView as? NSHostingView<AnyView>)?.rootView = view(session)
        window.contentView?.layoutSubtreeIfNeeded()
    }

    /// The view the table's row for the request shows.
    private func rowContent(_ window: NSWindow) -> NSView? {
        guard let coordinator = coordinator(in: window), let table = coordinator.tableView,
              let row = coordinator.tableRow(forID: PendingQuestion.questionsID) else { return nil }
        return table.view(atColumn: 0, row: row, makeIfNecessary: false)
    }

    /// The request's row shows its card, at the height the row took. (The cell's frame follows only when the unseen
    /// window next lays out.)
    private func showsCard(_ window: NSWindow) -> Bool {
        guard let cell = rowContent(window) as? TranscriptPendingQuestionCell, let height = rowHeight(window), height > 200,
              let card = cell.subviews.first else { return false }
        return card.frame.width > 0 && card.frame.height > 1 && abs((cell.measured ?? 0) - height) < 0.5
    }

    /// #952: switched away and back, the table keeps its row views (#816): the one the pending row gets held the other
    /// agent's drawn cell, which must give way to the card, whether that transcript has fewer rows than this one or more.
    @Test(arguments: [1, 6]) func switchingBackShowsTheCard(otherRows: Int) async throws {
        let source = Source([])
        let session = AgentSession(agent: Source.agent, source: { source }, flushInterval: .zero)
        let pending = PendingQuestion(request: Self.request)
        let rows = TranscriptDrawnRowsTests.proseRows(3) + [.pendingQuestion(pending)]
        let opened = try await TranscriptRetargetTests.Opened(rows)
        let (probe, coordinator) = (opened.probe, opened.coordinator)
        probe.model.pendingQuestionHost = PendingQuestionHost(session: session, composerFocused: false, surfaceHasFocus: false)
        let other = TranscriptRetargetTests.rowsB(0 ..< otherRows)
        await opened.warmB(other)
        opened.back(to: rows + [.text(id: "more", text: "More.", isStreaming: false)])  // an update: the host is taken
        opened.back(to: rows)
        await opened.settle()
        let reloads = coordinator.counters.fullReloads
        for _ in 0 ..< 3 {
            #expect(await waitUntil { coordinator.heightAnimationsRunning == 0 })
            opened.retarget(to: other)
            await opened.settle()
            #expect(coordinator.pendingQuestions.cells.isEmpty, "no card stays in another agent's transcript")
            let drawn = TranscriptDrawnRowsTests.drawnCells(probe).keys
            #expect(!drawn.isEmpty && drawn.allSatisfy { $0.hasPrefix("b-") }, "\(drawn.sorted())")
            #expect(await waitUntil { coordinator.heightAnimationsRunning == 0 })
            opened.back(to: rows)
            await opened.settle()
            let table = try #require(probe.table)
            let row = try #require(coordinator.tableRow(forID: pending.id))
            let view = table.view(atColumn: 0, row: row, makeIfNecessary: false)
            #expect(view === coordinator.pendingQuestions.cells[pending.id] && view is TranscriptPendingQuestionCell,
                    "shows \(String(describing: view))")
            #expect(table.rect(ofRow: row).height > 200)
            #expect(coordinator.geometryMismatches(frames: false) == [])
        }
        #expect(coordinator.counters.fullReloads == reloads, "retargets kept the row views")
    }

    /// #952: the first height the table is told is the one the live card reports: no second pass a point or two off.
    @Test func theFirstMeasureIsTheCardsHeight() async throws {
        let (window, session, _) = await surface()
        #expect(await waitUntil { self.showsCard(window) })
        let height = try #require(rowHeight(window))
        let host = try #require(coordinator(in: window)?.pendingQuestions.host)
        let pending = PendingQuestion(request: Self.request)
        let fresh = TranscriptPendingQuestionCell(pending: pending, host: host)
        let width = Double(try #require(coordinator(in: window)?.tableView).bounds.width)
        #expect(abs(fresh.measure(width: width) - height) < 0.5)
        window.close()
        await session.stop()
    }

    /// #952: the card is as tall with its ⌘↩ keycaps as without (they follow the surface's and composer's focus, which
    /// a switch changes): the row never moves a point or two with them.
    @Test func theCardsHeightDoesNotFollowItsShortcutKeys() async throws {
        let (window, session, _) = await surface()
        let pending = PendingQuestion(request: Self.request)
        let heights = [false, true].map { composerFocused in
            let host = PendingQuestionHost(session: session, composerFocused: composerFocused, surfaceHasFocus: true)
            return TranscriptPendingQuestionCell(pending: pending, host: host).measure(width: 700)
        }
        #expect(PendingShortcuts.binds(requestID: "q", pending: session.pendingRequests, composerFocused: false, surfaceHasFocus: true))
        #expect(heights[0] == heights[1], "\(heights)")
        window.close()
        await session.stop()
    }

    /// #952: a digit keycap shows on hover while the card has the keys: the option row is as tall with it hidden, even
    /// where its room decides how the description wraps.
    @Test func anOptionRowsHeightDoesNotFollowItsKeycap() {
        let option = QuestionOption(label: "Inline", description: String(repeating: "Scrolls with it. ", count: 8), preview: nil)
        for width in stride(from: 300.0, through: 420, by: 8) {
            let heights = [false, true].map { shows in
                let row = QuestionOptionRowContent(option: option, selected: false, multi: false, keycap: "1", showsKeycap: shows)
                return NSHostingController(rootView: row).sizeThatFits(in: CGSize(width: width, height: 10_000)).height
            }
            #expect(heights[0] == heights[1], "width \(width): \(heights)")
        }
    }

    /// The geometry check says so when the pending row shows anything but its card (#952).
    @Test func theGeometryCheckReportsAWrongViewInThePendingRow() async throws {
        let (window, session, _) = await surface()
        #expect(await waitUntil { self.showsCard(window) })
        let coordinator = try #require(coordinator(in: window))
        let id = PendingQuestion.questionsID
        let table = try #require(coordinator.tableView)
        table.scrollRowToVisible(try #require(coordinator.tableRow(forID: id)))
        #expect(coordinator.geometryMismatches(frames: false) == [])
        let shown = coordinator.pendingQuestions.cells.removeValue(forKey: id)
        #expect(coordinator.geometryMismatches(frames: false) == ["\(id) hosted: shows TranscriptPendingQuestionCell"])
        coordinator.pendingQuestions.cells[id] = shown
        window.close()
        await session.stop()
    }

    /// Later updates keep the cell and the row's height; a reload of the row does too.
    @Test func updatesKeepTheCellAndItsHeight() async throws {
        let (window, session, source) = await surface()
        #expect(await waitUntil { self.showsCard(window) })
        let cell = try #require(cell(in: window))
        let height = try #require(rowHeight(window))
        let coordinator = try #require(coordinator(in: window))
        source.feed.yield(Self.event(3, .userMessage(UserMessage(id: "u2", text: "more", parentToolUseID: nil))))
        #expect(await waitUntil { coordinator.indexByID["u2"] != nil && !coordinator.hasPendingLandings })
        coordinator.refreshDrawnCells()
        #expect(rowContent(window) === cell)
        let table = try #require(coordinator.tableView)
        let row = try #require(coordinator.tableRow(forID: PendingQuestion.questionsID))
        table.reloadData(forRowIndexes: [row], columnIndexes: [0])
        #expect(await waitUntil { self.rowContent(window) === cell })
        #expect(await staysFalse(for: .milliseconds(200)) { self.rowHeight(window) != height || self.rowContent(window) !== cell })
        window.close()
        await session.stop()
    }

    /// Answered while another agent was shown: no row and no cell on return.
    @Test func aRequestAnsweredWhileAwayLeavesNothing() async throws {
        let (window, session, source) = await surface()
        let other = await other(2)
        show(other, in: window)
        #expect(await waitUntil { self.coordinator(in: window)?.indexByID["o0"] != nil })
        source.feed.yield(Self.event(3, .permissionResolved(PermissionResolution(requestID: "q", outcome: .answered))))
        #expect(await waitUntil { session.pendingRequests.isEmpty })
        show(session, in: window)
        #expect(await waitUntil { self.coordinator(in: window)?.indexByID["u"] != nil })
        #expect(coordinator(in: window)?.indexByID[PendingQuestion.questionsID] == nil)
        #expect(await waitUntil { self.cell(in: window) == nil })
        window.close()
        await session.stop()
        await other.stop()
    }

    /// Answered elsewhere: the card's row goes.
    @Test func aResolvedRequestLeavesTheTranscript() async throws {
        let (window, session, source) = await surface()
        source.feed.yield(Self.event(3, .permissionResolved(PermissionResolution(requestID: "q", outcome: .answered))))
        #expect(await waitUntil { self.coordinator(in: window)?.indexByID[PendingQuestion.questionsID] == nil })
        #expect(await waitUntil { self.cell(in: window) == nil })
        window.close()
        await session.stop()
    }
}
#endif
