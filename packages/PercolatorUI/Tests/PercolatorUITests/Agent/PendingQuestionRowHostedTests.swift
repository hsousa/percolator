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
        window.contentView = NSHostingView(rootView: AgentSurfaceView(session: session, activity: AgentActivity()))
        window.contentView?.layoutSubtreeIfNeeded()
        #expect(await waitUntil { self.cell(in: window) != nil })
        return (window, session, source)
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
              let row = coordinator.tableRow(forID: PendingQuestion.idPrefix + "q") else { return nil }
        return Double(table.rect(ofRow: row).height)
    }

    @Test func theCardIsTheLastRowAtItsCardsHeight() async throws {
        let (window, session, _) = await surface()
        let coordinator = try #require(coordinator(in: window))
        let last = try #require(coordinator.items.last { if case .row = $0 { true } else { false } })
        #expect(last.id == PendingQuestion.idPrefix + "q")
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

    /// Opening the note grows the card: the row follows its height.
    @Test func theRowFollowsTheCardsHeight() async throws {
        let (window, session, _) = await surface()
        #expect(await waitUntil { (self.rowHeight(window) ?? 0) > 200 })
        let before = try #require(rowHeight(window))
        session.questionDraftBinding(for: Self.request).wrappedValue.openNotes(question: 0)
        #expect(await waitUntil { (self.rowHeight(window) ?? 0) > before + 20 })
        window.close()
        await session.stop()
    }

    /// Answered elsewhere: the card's row goes.
    @Test func aResolvedRequestLeavesTheTranscript() async throws {
        let (window, session, source) = await surface()
        source.feed.yield(Self.event(3, .permissionResolved(PermissionResolution(requestID: "q", outcome: .answered))))
        #expect(await waitUntil { self.coordinator(in: window)?.indexByID[PendingQuestion.idPrefix + "q"] == nil })
        #expect(await waitUntil { self.cell(in: window) == nil })
        window.close()
        await session.stop()
    }
}
#endif
