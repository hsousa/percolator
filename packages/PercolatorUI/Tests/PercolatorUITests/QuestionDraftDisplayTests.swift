import PercolatorClient
import Testing
@testable import PercolatorUI

/// The question card's layout and labels (`QuestionDraft+Display`); the draft's answers are Client's tests.
@Suite(.timeLimit(.minutes(1))) struct QuestionDraftDisplayTests {
    @Test func recommendedIsMarkedByLabelSuffix() {
        #expect(QuestionDraft.isRecommended("SQLite (Recommended)"))
        #expect(!QuestionDraft.isRecommended("SQLite"))
        #expect(!QuestionDraft.isRecommended("(Recommended) first"))
        #expect(QuestionDraft.displayLabel("SQLite (Recommended)") == "SQLite")
        #expect(QuestionDraft.displayLabel("SQLite") == "SQLite")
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
