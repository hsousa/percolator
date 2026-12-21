import Testing
import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct TextDraftTests {
    @Test func startsAtTheHostsValue() {
        let draft = TextDraft("one")
        #expect(draft.text == "one")
        #expect(!draft.isDirty)
        #expect(draft.committable == nil)
    }

    @Test func aChangeFromTheHostFillsAnIdleField() {
        var draft = TextDraft("one")
        draft.reseed(to: "two", isEditing: false)
        #expect(draft.text == "two")
        #expect(!draft.isDirty)
    }

    @Test func aChangeFromTheHostFillsAFocusedFieldTheUserHasNotTouched() {
        var draft = TextDraft("one")
        draft.reseed(to: "two", isEditing: true)
        #expect(draft.text == "two")
    }

    @Test func typingIsNeverClobberedWhileEditing() {
        var draft = TextDraft("one")
        draft.text = "one, typing"
        #expect(draft.isDirty)
        draft.reseed(to: "two", isEditing: true)
        #expect(draft.text == "one, typing")
        // The host's newer value is the baseline now, so the pending text still counts as an edit.
        #expect(draft.committable == "one, typing")
    }

    @Test func anUnrelatedEventLeavesTheTextAlone() {
        var draft = TextDraft("one")
        draft.text = "one, typing"
        draft.reseed(to: "one", isEditing: true)
        #expect(draft.text == "one, typing")
        draft.reseed(to: "one", isEditing: false)
        #expect(draft.text == "one, typing")
    }

    @Test func committingReturnsTheTextOnlyWhenItDiffers() {
        var draft = TextDraft("one")
        #expect(draft.committable == nil)
        draft.text = "two"
        #expect(draft.committable == "two")
        draft.text = "one"
        #expect(draft.committable == nil)
    }

    @Test func afterACommitTheHostsEchoLeavesTheText() {
        var draft = TextDraft("one")
        draft.text = "two"
        draft.reseed(to: "two", isEditing: false)
        #expect(draft.text == "two")
        #expect(!draft.isDirty)
    }

    @Test func aValueTheHostChangedWhileTheUserEditedWinsOnceTheUserLeavesUntouched() {
        var draft = TextDraft("one")
        draft.text = "one!"
        draft.reseed(to: "two", isEditing: true)
        draft.text = "one"
        #expect(draft.committable == "one")
    }

    @Test func aCommittedTextIsNotCommittedAgain() {
        var draft = TextDraft("one")
        draft.text = "two"
        #expect(draft.committable == "two")
        draft.markCommitted()
        #expect(draft.committable == nil)
        #expect(!draft.isDirty)
    }

    @Test func theHostsEchoOfACommittedTextLeavesTheField() {
        var draft = TextDraft("one")
        draft.text = "two"
        draft.markCommitted()
        draft.reseed(to: "two", isEditing: false)
        #expect(draft.text == "two")
        #expect(draft.committable == nil)
        // A host that coerced the text (blank instructions unset) wins once the user isn't editing.
        var blank = TextDraft("one")
        blank.text = "   "
        blank.markCommitted()
        blank.reseed(to: "", isEditing: false)
        #expect(blank.text == "")
    }

    @Test func aRefusedCommitDoesNotCommitAgainFromTheOldField() {
        var draft = TextDraft("one")
        draft.text = "two"
        draft.markCommitted()
        // The host kept "one" (refused): no event arrives, the old field going away sends nothing, and the rebuilt
        // field starts from the host's value.
        #expect(draft.committable == nil)
        let rebuilt = TextDraft("one")
        #expect(rebuilt.text == "one")
        #expect(rebuilt.committable == nil)
    }

    @Test func aRefusedTextThatStaysCanBeSentAgain() {
        var draft = TextDraft("one")
        draft.text = "two"
        draft.markCommitted()
        draft.markRefused(keeping: "one")
        #expect(draft.text == "two" && draft.committable == "two")
    }
}
