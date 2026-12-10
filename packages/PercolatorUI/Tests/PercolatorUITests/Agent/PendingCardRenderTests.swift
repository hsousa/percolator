#if os(macOS)
import AppKit
import PercolatorClient
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

/// #939: the SwiftUI card and record lay out in every state (in-process hosting builds no AX tree: sizes stand in).
/// Each state that shows more is taller; ids and keys are the UI tests' (`AgentQuestionUITests`).
@MainActor @Suite(.timeLimit(.minutes(1))) struct PendingCardRenderTests {
    static let width = 640.0

    static func height(_ view: some View) -> Double {
        Double(NSHostingController(rootView: view.frame(width: width)).sizeThatFits(in: CGSize(width: width, height: 100_000)).height)
    }

    static func size(_ view: some View) -> CGSize {
        NSHostingController(rootView: view).sizeThatFits(in: CGSize(width: 1_000, height: 1_000))
    }

    static let questions = [
        UserQuestion(question: "Which layout?", header: "Layout", options: [
            QuestionOption(label: "Stacked (Recommended)", description: "One column.", preview: "[A]\n[B]"),
            QuestionOption(label: "Side by side", description: nil, preview: "[A][B]"),
        ], multiSelect: false),
        UserQuestion(question: "Which colours?", header: "Colours", options: [
            QuestionOption(label: "Red", description: nil, preview: nil), QuestionOption(label: "Blue", description: nil, preview: nil),
        ], multiSelect: true),
    ]

    static let request = PermissionRequest(id: "q", toolName: "AskUserQuestion", toolUseID: nil, input: .object([:]),
                                           description: nil, questions: questions)

    static func card(_ draft: QuestionDraft, bindsShortcuts: Bool = true) -> some View {
        QuestionBlock(request: request, draft: .constant(draft), isResponding: false, bindsShortcuts: bindsShortcuts) { _ in }
    }

    /// Other picked (its field), the note open (its section) and a multi-select page with a typed Other: each lays out,
    /// and the field and the note make the card taller.
    @Test func theCardGrowsWithOtherAndTheNote() {
        var draft = QuestionDraft(questions: Self.questions)
        let plain = Self.height(Self.card(draft))
        #expect(plain > 200)
        draft.pickOther(question: 0)
        draft.setOther("Neither", question: 0)
        let other = Self.height(Self.card(draft))
        draft.openNotes(question: 0)
        let noted = Self.height(Self.card(draft))
        #expect(noted > other + 20, "the note section: \(noted) vs \(other)")
        #expect(other >= plain, "the Other field: \(other) vs \(plain)")
        draft.next()
        draft.pickOther(question: 1)
        draft.setOther("Teal", question: 1)
        #expect(Self.height(Self.card(draft, bindsShortcuts: false)) > 200)
    }

    /// A footer too narrow for its keys drops them: no title breaks onto a second line.
    @Test func aNarrowFooterKeepsItsButtonsOnOneLine() {
        let footer = PendingCardFooter {
            EmptyView()
        } trailing: {
            Button {} label: { PendingCardButtonLabel(title: Text(verbatim: "Skip")) }.buttonStyle(PendingCardButtonStyle())
            Button {} label: { PendingCardButtonLabel(title: Text(verbatim: "Next"), keys: ["⌘", "↩"], onAccent: true) }
                .buttonStyle(PendingCardButtonStyle(prominent: true))
        }
        func height(_ width: Double) -> Double {
            Double(NSHostingController(rootView: footer.frame(width: width)).sizeThatFits(in: CGSize(width: width, height: 1_000)).height)
        }
        #expect(abs(height(170) - height(Self.width)) < 1)
    }

    static func record(result: ToolResult?) throws -> (ToolRow, QuestionRecord) {
        let tool = ToolRow(id: "k", name: AnsweredQuestions.toolName, input: CardRowLayoutTests.input, result: result, children: [])
        return (tool, try #require(QuestionRecord.make(for: tool)))
    }

    /// Collapsed: the compact lines; expanded (the row state's key): the read-only cards, much taller. Every outcome.
    @Test(arguments: [
        CardRowLayoutTests.answered.result,
        ToolResult(toolUseID: "k", content: "The user skipped this question", isError: true, truncated: false),
        nil,
    ])
    func theRecordExpandsToItsCards(result: ToolResult?) throws {
        let (tool, record) = try Self.record(result: result)
        let state = TranscriptRowState()
        let block = QuestionRecordBlock(tool: tool, record: record).environment(\.transcriptRowState, state)
        let collapsed = Self.height(block)
        state.setExpanded("k", true)
        let expanded = Self.height(block)
        #expect(collapsed > 40)
        #expect(expanded > collapsed + 150, "expanded \(expanded) vs collapsed \(collapsed)")
        // Without a row state (outside the table) it keeps its own flag: collapsed.
        #expect(abs(Self.height(QuestionRecordBlock(tool: tool, record: record)) - collapsed) < 1)
    }

    /// The pill: "Needs your input" with the waiting glyph is wider than "Latest"; a count lays out too.
    @Test func thePillSaysNeedsYourInput() {
        let latest = Self.size(JumpToLatestPill(content: .latest, flagged: true) {})
        let needs = Self.size(JumpToLatestPill(content: .needsInput, flagged: true) {})
        let count = Self.size(JumpToLatestPill(content: .unseen(3), flagged: false) {})
        #expect(needs.width > latest.width + 40)
        #expect(count.width > 0 && latest.height > 0)
    }
}
#endif
