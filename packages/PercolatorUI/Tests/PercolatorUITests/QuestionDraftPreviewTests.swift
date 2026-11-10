import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// Previews and notes in `QuestionDraft` (#407): the pane shows the highlighted option's preview, else the chosen one's;
/// the decision carries trimmed notes and the single chosen option's preview.
@Suite(.timeLimit(.minutes(1))) struct QuestionDraftPreviewTests {
    static let layout = UserQuestion(
        question: "Layout?", header: nil,
        options: [
            QuestionOption(label: "Stacked", description: nil, preview: "[A]\n[B]"),
            QuestionOption(label: "Side", description: nil, preview: "[A][B]"),
            QuestionOption(label: "None", description: nil),
        ],
        multiSelect: false
    )
    static let features = UserQuestion(
        question: "Features?", header: nil,
        options: [QuestionOption(label: "X", description: nil, preview: "x"), QuestionOption(label: "Y", description: nil, preview: "y")],
        multiSelect: true
    )
    static let plain = UserQuestion(question: "Plain?", header: nil, options: [QuestionOption(label: "P", description: nil)], multiSelect: false)

    @Test func aQuestionHasPreviewsWhenAnyOptionHasOne() {
        let draft = QuestionDraft(questions: [Self.layout, Self.plain])
        #expect(draft.hasPreviews(question: 0))
        #expect(!draft.hasPreviews(question: 1))
        #expect(!draft.hasPreviews(question: 5))
    }

    @Test func thePaneShowsTheHighlightedOptionElseTheChosenOne() {
        var draft = QuestionDraft(questions: [Self.layout])
        #expect(draft.preview(question: 0, highlighted: nil) == nil)
        #expect(draft.preview(question: 0, highlighted: 1) == "[A][B]")
        draft.toggle(option: 0, question: 0)
        #expect(draft.preview(question: 0, highlighted: nil) == "[A]\n[B]")
        #expect(draft.preview(question: 0, highlighted: 1) == "[A][B]")
        // An option without a preview leaves the chosen one's showing; an out-of-range highlight is ignored.
        #expect(draft.preview(question: 0, highlighted: 2) == "[A]\n[B]")
        #expect(draft.preview(question: 0, highlighted: 9) == "[A]\n[B]")
    }

    /// The pane stacks every preview and shows one by option index; it agrees with `preview(question:highlighted:)`.
    @Test func theShownOptionIsTheOneWhosePreviewThePaneShows() {
        var draft = QuestionDraft(questions: [Self.layout])
        #expect(draft.shownPreviewOption(question: 0, highlighted: nil) == nil)
        #expect(draft.shownPreviewOption(question: 0, highlighted: 1) == 1)
        draft.toggle(option: 0, question: 0)
        #expect(draft.shownPreviewOption(question: 0, highlighted: nil) == 0)
        #expect(draft.shownPreviewOption(question: 0, highlighted: 2) == 0)
        #expect(draft.shownPreviewOption(question: 0, highlighted: 9) == 0)
        #expect(draft.shownPreviewOption(question: 7, highlighted: 0) == nil)
    }

    @Test func multiSelectShowsOnlyTheHighlightedPreview() {
        var draft = QuestionDraft(questions: [Self.features])
        draft.toggle(option: 0, question: 0)
        #expect(draft.preview(question: 0, highlighted: nil) == nil)
        #expect(draft.preview(question: 0, highlighted: 1) == "y")
    }

    @Test func theDecisionCarriesNotesAndTheChosenPreview() {
        var draft = QuestionDraft(questions: [Self.layout, Self.features])
        draft.toggle(option: 1, question: 0)
        draft.setNotes("  tighter please \n", question: 0)
        draft.toggle(option: 0, question: 1)
        draft.toggle(option: 1, question: 1)
        draft.setNotes("   ", question: 1)
        #expect(draft.notesText(question: 0) == "  tighter please \n")
        #expect(draft.decision() == .answers([
            QuestionAnswer(question: "Layout?", answer: "Side", notes: "tighter please", preview: "[A][B]"),
            QuestionAnswer(question: "Features?", answer: "X, Y"),
        ]))
    }

    @Test func aTypedAnswerHasNoPreview() {
        var draft = QuestionDraft(questions: [Self.layout])
        draft.toggle(option: 0, question: 0)
        draft.setOther("Grid", question: 0)
        #expect(draft.preview(question: 0, highlighted: nil) == nil)
        #expect(draft.decision() == .answers([QuestionAnswer(question: "Layout?", answer: "Grid")]))
    }

    @Test func notesAloneDoNotAnswerAndOutOfRangeNotesAreIgnored() {
        var draft = QuestionDraft(questions: [Self.layout])
        draft.setNotes("hmm", question: 0)
        #expect(!draft.isAnswered(question: 0))
        draft.setNotes("x", question: 4)
        #expect(draft.notesText(question: 4).isEmpty)
        draft.setNotes("", question: 0)
        #expect(draft.notesText(question: 0).isEmpty)
    }

    @Test func notesStayWithTheirQuestionWhilePaging() {
        var draft = QuestionDraft(questions: [Self.layout, Self.plain])
        draft.setNotes("first", question: 0)
        draft.toggle(option: 0, question: 0)
        draft.next()
        draft.setNotes("second", question: 1)
        draft.previous()
        #expect(draft.notesText(question: 0) == "first")
        #expect(draft.notesText(question: 1) == "second")
    }

    /// Digit keys: on a single-select question a digit picks (never unpicks), on multi-select it toggles.
    @Test func pickSelectsSingleAndTogglesMulti() {
        var draft = QuestionDraft(questions: [Self.layout, Self.features])
        draft.setOther("typed", question: 0)
        draft.pick(option: 1, question: 0)
        draft.pick(option: 1, question: 0)
        #expect(draft.isSelected(option: 1, question: 0))
        #expect(draft.otherText(question: 0).isEmpty)
        draft.pick(option: 0, question: 0)
        #expect(draft.selections[0] == [0])
        draft.pick(option: 1, question: 1)
        #expect(draft.isSelected(option: 1, question: 1))
        draft.pick(option: 1, question: 1)
        #expect(!draft.isSelected(option: 1, question: 1))
        draft.pick(option: 7, question: 0)
        #expect(draft.selections[0] == [0])
    }

    @Test func thePreviewSitsBesideTheOptionsOnlyInAWideColumn() {
        #expect(QuestionDraft.previewBeside(width: QuestionDraft.previewBesideMinWidth))
        #expect(QuestionDraft.previewBeside(width: 900))
        #expect(!QuestionDraft.previewBeside(width: QuestionDraft.previewBesideMinWidth - 1))
        #expect(!QuestionDraft.previewBeside(width: 0))
        #expect(!QuestionDraft.previewBeside(width: .nan))
    }

    @Test func previewTextDropsOneWrappingCodeFence() {
        #expect(QuestionDraft.previewText("```swift\nlet a = 1\n```") == "let a = 1")
        #expect(QuestionDraft.previewText("```\n[A]\n[B]\n```\n") == "[A]\n[B]")
        #expect(QuestionDraft.previewText("[A]\n[B]") == "[A]\n[B]")
        #expect(QuestionDraft.previewText("```\nopen") == "```\nopen")
        #expect(QuestionDraft.previewText("a\n```\nb\n```") == "a\n```\nb\n```")
    }

    @Test func theFirstNineOptionsHaveDigitKeys() {
        #expect(QuestionDraft.digitKey(option: 0) == "1")
        #expect(QuestionDraft.digitKey(option: 8) == "9")
        #expect(QuestionDraft.digitKey(option: 9) == nil)
        #expect(QuestionDraft.digitKey(option: -1) == nil)
    }
}
