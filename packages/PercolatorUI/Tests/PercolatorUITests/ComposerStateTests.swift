import Testing

@testable import PercolatorUI

@Suite struct ComposerStateTests {
    @Test func sendNeedsNonBlankTextAndNothingInFlight() {
        #expect(ComposerState.canSend(text: "hi", isSending: false))
        #expect(!ComposerState.canSend(text: "  \n", isSending: false))
        #expect(!ComposerState.canSend(text: "hi", isSending: true))
    }
}

@Suite struct PendingShortcutsTests {
    @Test func onlyTheOldestRequestBindsShortcutsAndNotWhileTyping() {
        #expect(PendingShortcuts.binds(index: 0, composerFocused: false))
        #expect(!PendingShortcuts.binds(index: 0, composerFocused: true))
        #expect(!PendingShortcuts.binds(index: 1, composerFocused: false))
    }
}

@Suite struct ComposerResignFocusTests {
    @Test func resignsWhenFirstPendingAppearsOrChanges() {
        #expect(PendingShortcuts.shouldResignComposerFocus(previousFirst: nil, currentFirst: "a"))
        #expect(PendingShortcuts.shouldResignComposerFocus(previousFirst: "a", currentFirst: "b"))
        #expect(!PendingShortcuts.shouldResignComposerFocus(previousFirst: "a", currentFirst: "a"))
        #expect(!PendingShortcuts.shouldResignComposerFocus(previousFirst: "a", currentFirst: nil))
        #expect(!PendingShortcuts.shouldResignComposerFocus(previousFirst: String?.none, currentFirst: nil))
    }

    @Test func aDisabledComposerNeverSends() {
        #expect(!ComposerState.canSend(text: "hi", isSending: false, isDisabled: true))
        #expect(ComposerState.canSend(text: "hi", isSending: false, isDisabled: false))
    }
}
