import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing

@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct ComposerStateTests {
    @Test func sendNeedsNonBlankTextAndNothingInFlight() {
        #expect(ComposerState.canSend(text: "hi", isSending: false))
        #expect(!ComposerState.canSend(text: "  \n", isSending: false))
        #expect(!ComposerState.canSend(text: "hi", isSending: true))
    }

    /// #989: Retry shows beside a not-connected send failure only while there is something it can send.
    @Test func retryIsOfferedForANotConnectedFailureWithSomethingToSend() {
        let none = ComposerAttachments()
        #expect(ComposerState.offersRetry(sendNotConnected: true, text: "hi", attachments: none, isSending: false))
        #expect(!ComposerState.offersRetry(sendNotConnected: false, text: "hi", attachments: none, isSending: false))
        #expect(!ComposerState.offersRetry(sendNotConnected: true, text: " ", attachments: none, isSending: false))
        #expect(!ComposerState.offersRetry(sendNotConnected: true, text: "hi", attachments: none, isSending: true))
        #expect(!ComposerState.offersRetry(sendNotConnected: true, text: "hi", attachments: none, isSending: false, isDisabled: true))
    }

    /// Text typed while a send was in flight stays, in the field and in the stored draft.
    @Test func aSentPromptClearsTheFieldOnlyWhileItHoldsWhatWasSent() {
        #expect(ComposerState.draftAfterSend(current: "hi", sent: "hi") == "")
        #expect(ComposerState.draftAfterSend(current: "hi and more", sent: "hi") == nil)
        #expect(ComposerState.draftAfterSend(current: "", sent: "hi") == nil)
    }

    @Test func aFinishedCommandClearsTheFieldOnlyWhileItHoldsWhatRan() {
        #expect(ComposerState.draftAfterCommand(current: "/model opus", ranWith: "/model opus") == "")
        #expect(ComposerState.draftAfterCommand(current: "/model opus and more", ranWith: "/model opus") == nil)
        #expect(ComposerState.draftAfterCommand(current: "", ranWith: "/clear") == nil)
    }

}

@Suite(.timeLimit(.minutes(1))) struct ComposerInterruptTests {
    /// Esc in the field interrupts a running turn; other keys and an idle agent leave it alone.
    @Test func escapeInTheFieldInterruptsOnlyARunningTurn() {
        func action(_ key: ComposerKey, _ active: Bool) -> ComposerEscape {
            ComposerState.escapeAction(key, isTurnActive: active, windowFullScreen: false)
        }
        #expect(action(.escape, true) == .interrupt)
        #expect(action(.escape, false) == .none)
        for key in [ComposerKey.up, .down, .tab, .returnKey] {
            #expect(action(key, true) == .none)
        }
    }

    /// #895: in a full-screen window the Esc that would interrupt leaves full screen instead; the next one interrupts.
    /// Where Esc wouldn't interrupt (idle, another key) full screen changes nothing.
    @Test func escapeInAFullScreenWindowLeavesFullScreenBeforeItInterrupts() {
        func action(_ key: ComposerKey, _ active: Bool) -> ComposerEscape {
            ComposerState.escapeAction(key, isTurnActive: active, windowFullScreen: true)
        }
        #expect(action(.escape, true) == .exitFullScreen)
        #expect(action(.escape, false) == .none)
        #expect(action(.returnKey, true) == .none)
    }

    /// Outside the field Esc binds only on the focused surface, never while the field (whose Esc meets the popover first)
    /// has focus.
    @Test func escapeShortcutBindsOnTheFocusedSurfaceOutsideTheField() {
        #expect(ComposerState.bindsEscapeShortcut(isTurnActive: true, fieldFocused: false, surfaceHasFocus: true))
        #expect(!ComposerState.bindsEscapeShortcut(isTurnActive: true, fieldFocused: true, surfaceHasFocus: true))
        #expect(!ComposerState.bindsEscapeShortcut(isTurnActive: true, fieldFocused: false, surfaceHasFocus: false))
        #expect(!ComposerState.bindsEscapeShortcut(isTurnActive: false, fieldFocused: false, surfaceHasFocus: true))
    }
}

@Suite(.timeLimit(.minutes(1))) struct PendingShortcutsTests {
    @Test func onlyTheOldestRequestBindsShortcutsAndNotWhileTyping() {
        #expect(PendingShortcuts.binds(index: 0, composerFocused: false, surfaceHasFocus: true))
        #expect(!PendingShortcuts.binds(index: 0, composerFocused: true, surfaceHasFocus: true))
        #expect(!PendingShortcuts.binds(index: 1, composerFocused: false, surfaceHasFocus: true))
    }

    /// Type-ahead (#600, #930) leaves a bound question card its rows' digits (options and Other, of its longest
    /// question): only the oldest request's, on the focused surface. An approval card has no bare keys.
    @Test func typeAheadKeepsDigitsOnlyForABoundQuestionCard() {
        func question(_ options: [Int]) -> PermissionRequest {
            PermissionRequest(
                id: "q", toolName: "AskUserQuestion", toolUseID: nil, input: .null, description: nil,
                questions: options.map { count in
                    UserQuestion(question: "?", header: "h", options: (0..<count).map { QuestionOption(label: "\($0)", description: "") }, multiSelect: false)
                })
        }
        let approval = PermissionRequest(id: "p", toolName: "Bash", toolUseID: nil, input: .null, description: nil, questions: nil)
        func kept(_ pending: [PermissionRequest], focus: Bool = true) -> Int {
            PendingShortcuts.keptDigits(pending: pending, surfaceHasFocus: focus)
        }
        #expect(kept([question([2, 4]), approval]) == 5)
        #expect(kept([question([2]), approval, question([5])]) == 6)  // one card (#1703)
        #expect(kept([question([12])]) == 9)
        #expect(kept([approval, question([2])]) == 0)
        #expect(kept([question([2])], focus: false) == 0)
        #expect(kept([question([])]) == 0)
        #expect(kept([]) == 0)
    }

    /// A pending card is a transcript row: a click on it must leave the keys with it, not move them to the composer.
    @Test func clicksClaimTheComposerOnlyWithoutABoundCard() {
        #expect(PendingShortcuts.claimsClicks(pendingRequests: 0, surfaceHasFocus: true))
        #expect(!PendingShortcuts.claimsClicks(pendingRequests: 1, surfaceHasFocus: true))
        #expect(PendingShortcuts.claimsClicks(pendingRequests: 1, surfaceHasFocus: false))
    }

    @Test func noShortcutsWhileAnotherSurfaceHasFocus() {
        #expect(!PendingShortcuts.binds(index: 0, composerFocused: false, surfaceHasFocus: false))
    }
}

@Suite(.timeLimit(.minutes(1))) struct ComposerResignFocusTests {
    @Test func resignsWhenFirstPendingAppearsOrChanges() {
        func resigns(_ old: String?, _ new: String?) -> Bool {
            PendingShortcuts.shouldResignComposerFocus(previousFirst: old, currentFirst: new, text: "", sending: nil)
        }
        #expect(resigns(nil, "a"))
        #expect(resigns("a", "b"))
        #expect(!resigns("a", "a"))
        #expect(!resigns("a", nil))
        #expect(!resigns(nil, nil))
    }

    /// A card arriving while the person is mid-message leaves the caret where it is (#930): sending it declines the card.
    /// The text of a send in flight, still in the field, isn't unsent; anything typed after it is.
    @Test func keepsFocusWhileTheComposerHoldsUnsentText() {
        func resigns(_ text: String, sending: String?) -> Bool {
            PendingShortcuts.shouldResignComposerFocus(previousFirst: nil, currentFirst: "a", text: text, sending: sending)
        }
        #expect(!resigns("half a mess", sending: nil))
        #expect(resigns("go", sending: "go"))
        #expect(!resigns("go on", sending: "go"))
    }

    /// #848: typed in within the last second (even a field just emptied) keeps the keyboard: the card never takes it from
    /// a live field.
    @Test func keepsFocusWhileTheComposerWasJustTypedIn() {
        #expect(!PendingShortcuts.shouldResignComposerFocus(previousFirst: nil, currentFirst: "a", text: "", sending: nil, typedRecently: true))
        #expect(PendingShortcuts.shouldResignComposerFocus(previousFirst: nil, currentFirst: "a", text: "", sending: nil, typedRecently: false))
    }

    /// Retry re-sends the last prompt's text with its attachments (number and id; the daemon fills `info`) (#130).
    @Test func retryResendsTheLastPromptWithItsAttachments() throws {
        let id = AttachmentID(hashing: Data([1]))
        let info = AttachmentInfo(id: id, name: "a.png", kind: .image, mimeType: "image/png", size: 1)
        var conversation = Conversation()
        #expect(AgentSurfaceRules.retryPrompt(in: conversation) == nil)
        conversation.apply(.userMessage(UserMessage(
            id: "u", text: "see [Image #2]", parentToolUseID: nil, attachments: [PromptAttachment(number: 2, id: id, info: info)])))
        let retry = try #require(AgentSurfaceRules.retryPrompt(in: conversation))
        #expect(retry.text == "see [Image #2]")
        #expect(retry.attachments == [PromptAttachment(number: 2, id: id)])
        conversation.apply(.userMessage(UserMessage(id: "v", text: "plain", parentToolUseID: nil)))
        #expect(AgentSurfaceRules.retryPrompt(in: conversation)?.attachments == [])
    }

    @Test func aDisabledComposerNeverSends() {
        #expect(!ComposerState.canSend(text: "hi", isSending: false, isDisabled: true))
        #expect(ComposerState.canSend(text: "hi", isSending: false, isDisabled: false))
    }
}

@Suite(.timeLimit(.minutes(1))) struct ComposerQueueTests {
    /// #982: with no text field there is nothing to send, so the capsule shows only to interrupt or to say something.
    @Test func aComposerWithoutAFieldShowsOnlyWhenItHasSomethingToDo() {
        #expect(ComposerState.showsCapsule(hasField: true, isTurnActive: false, hasMessage: false))
        #expect(!ComposerState.showsCapsule(hasField: false, isTurnActive: false, hasMessage: false))
        // #1071: the toolbar row lives in the bubble, so a toolbar alone draws it.
        #expect(ComposerState.showsCapsule(hasField: false, hasToolbar: true, isTurnActive: false, hasMessage: false))
        #expect(!ComposerState.showsToolbarRow(hasField: false, hasToolbar: false, canAttach: false, isTurnActive: false),
                "a bubble with only a notice draws no blank row")
        #expect(ComposerState.showsToolbarRow(hasField: true, hasToolbar: false, canAttach: false, isTurnActive: false))
        #expect(ComposerState.showsToolbarRow(hasField: false, hasToolbar: true, canAttach: false, isTurnActive: false))
        #expect(ComposerState.showsToolbarRow(hasField: false, hasToolbar: false, canAttach: true, isTurnActive: false))
        #expect(ComposerState.showsToolbarRow(hasField: false, hasToolbar: false, canAttach: false, isTurnActive: true))
        #expect(ComposerState.showsCapsule(hasField: false, isTurnActive: true, hasMessage: false))
        #expect(ComposerState.showsCapsule(hasField: false, isTurnActive: false, hasMessage: true))
    }

    @Test func sendShowsBesideInterruptOnlyWithTextWhileATurnRuns() {
        #expect(ComposerState.showsSendWhileBusy(text: "second", isTurnActive: true))
        #expect(!ComposerState.showsSendWhileBusy(text: "", isTurnActive: true))
        #expect(!ComposerState.showsSendWhileBusy(text: " \n ", isTurnActive: true))
        // Idle, Send is the only button anyway.
        #expect(!ComposerState.showsSendWhileBusy(text: "second", isTurnActive: false))
    }

    @Test func blankTextCountsAsEmpty() {
        #expect(ComposerState.isEmpty(""))
        #expect(ComposerState.isEmpty("  \n"))
        #expect(!ComposerState.isEmpty("hi"))
    }

    @Test func takenTextFillsAnEmptyComposer() {
        #expect(ComposerState.text(afterTaking: "second", current: "") == "second")
        #expect(ComposerState.text(afterTaking: "second", current: "  \n") == "second")
    }

    @Test func textTypedBeforeTheTakeAnswersIsKeptAheadOfIt() {
        #expect(ComposerState.text(afterTaking: "second", current: "typed meanwhile") == "typed meanwhile\n\nsecond")
    }

    @Test func aTakeAnsweredWithNothingChangesNothing() {
        // The message was dispatched (or cancelled) before the take arrived.
        #expect(AgentSurfaceRules.insertion(taking: nil) == nil)
        #expect(AgentSurfaceRules.insertion(taking: QueueTaken(text: "second")) == ComposerInsertion(text: "second"))
    }

    @Test func aTakeLandsAfterTextTypedWhileItWasAnswered() throws {
        let insertion = try #require(AgentSurfaceRules.insertion(taking: QueueTaken(text: "second")))
        // What the composer does with it (`Composer`'s insertion handler).
        #expect(ComposerState.text(afterTaking: insertion.text, current: "") == "second")
        #expect(ComposerState.text(afterTaking: insertion.text, current: "typed") == "typed\n\nsecond")
    }

    @Test func editIsOfferedOnlyOnAnEmptyComposerAndItsRevisionFollows() {
        let empty = AgentSurfaceRules.queueEditState(composerEmpty: true, locked: nil)
        let typed = AgentSurfaceRules.queueEditState(composerEmpty: false, locked: nil)
        #expect(empty.canEdit)
        #expect(!typed.canEdit)
        // The table refreshes its cells only when the revision changes.
        #expect(empty.revision != typed.revision)
    }

    /// #1512: the choice between now and after the turn is there only while the turn takes messages, and the rows' Send now
    /// refreshes with it.
    @Test func deliveryIsAChoiceOnlyWhileARunningTurnTakesMessages() {
        let running = AgentActivity(isTurnActive: true, deliversMidTurn: true)
        #expect(AgentSurfaceRules.deliversNow(running, pendingRequests: 0))
        #expect(!AgentSurfaceRules.deliversNow(running, pendingRequests: 1), "typing declines the request")
        #expect(!AgentSurfaceRules.deliversNow(AgentActivity(isTurnActive: true, isWaiting: true, deliversMidTurn: true), pendingRequests: 0))
        #expect(!AgentSurfaceRules.deliversNow(AgentActivity(isTurnActive: true), pendingRequests: 0))
        #expect(!AgentSurfaceRules.deliversNow(AgentActivity(deliversMidTurn: true), pendingRequests: 0))
        let locks: [ComposerDisabledReason?] = [nil, .providerUnavailable]
        let revisions = locks.flatMap { lock in
            [true, false].flatMap { empty in
                [true, false].map { AgentSurfaceRules.queueEditState(composerEmpty: empty, locked: lock, deliversNow: $0).revision }
            }
        }
        #expect(Set(revisions).count == 8)
    }

    /// While locked (an unavailable provider, #235) Edit is never offered, and every change of the lock changes the revision whatever the composer holds, so the cells' Send now and Edit (and their
    /// reason) refresh.
    @Test func editIsNeverOfferedWhileLockedAndTheRevisionFollowsTheLock() {
        let locks: [ComposerDisabledReason?] = [nil, .providerUnavailable]
        let states = locks.flatMap { lock in
            [true, false].map { AgentSurfaceRules.queueEditState(composerEmpty: $0, locked: lock) }
        }
        #expect(states.map(\.canEdit) == [true, false, false, false])
        #expect(Set(states.map(\.revision)).count == states.count)
    }

    @Test func theAgentsLiveCommandsCountOnlyForAProviderWithSlashCommands() {
        #expect(ComposerState.liveCommands(["review", "init"], providerSlashCommands: true) == ["review", "init"])
        #expect(ComposerState.liveCommands(["review", "init"], providerSlashCommands: false).isEmpty)
    }

    @Test func theUnknownCommandNoticeSaysItWasSentAsAMessage() {
        #expect(ComposerNotice.unknownCommandMessage("foo")
            == "/foo isn't a command this agent lists. It was sent as a message.")
    }
}
