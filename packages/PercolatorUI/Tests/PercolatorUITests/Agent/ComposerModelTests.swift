import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// The composer's per-agent state (ADR 0016, #792): two agents' models, no view.
@MainActor @Suite(.timeLimit(.minutes(1))) struct ComposerModelTests {
    /// One agent's composer: its model, draft (optional) and the host's stored-draft writes.
    @MainActor final class Agent {
        let model: ComposerModel
        let draft: ComposerDraft?
        var initialText = ""
        var writes: [String] = []

        init(clock: ManualClock = ManualClock(), draft: ComposerDraft? = nil) {
            model = ComposerModel(clock: clock)
            self.draft = draft
        }

        var target: ComposerModel.Target {
            ComposerModel.Target(draft: draft, initialText: initialText, write: { [self] in writes.append($0) })
        }

        var text: String { model.text(in: target) }
    }

    /// A draft whose sends wait until `release()` (an in-flight send across a switch).
    @MainActor final class HeldSend {
        private var gate: CheckedContinuation<Void, Never>?
        private(set) var started = 0
        let texts = TextLog()

        var hooks: ComposerDraft.Hooks {
            ComposerDraft.Hooks(
                send: { [self] _, _, _ in
                    started += 1
                    await withCheckedContinuation { gate = $0 }
                    return .sent
                },
                persistText: { [texts] in texts.values.append($0) },
                persistAttachments: { _ in })
        }

        func release() {
            gate?.resume()
            gate = nil
        }
    }

    @MainActor final class TextLog { var values: [String] = [] }

    static let agent = AgentID(host: HostID(rawValue: "h"), local: "a")

    static func draft(text: String = "", hooks: ComposerDraft.Hooks = DraftHost().hooks) -> ComposerDraft {
        let uploads = AttachmentUploads(agent: agent, transport: { GatedAttachmentTransport() })
        return ComposerDraft(text: text, attachments: ComposerAttachments(), uploads: uploads, hooks: hooks)
    }

    // MARK: Per agent

    @Test func textSelectionAndNoticeArePerAgent() {
        let (one, other) = (Agent(), Agent())
        other.initialText = "stored"
        one.model.setText("typed in one", in: one.target)
        one.model.setSelection(ComposerSelection(range: 2..<5), in: one.target)
        one.model.raise(.attachment("full"), in: one.target)
        #expect(one.text == "typed in one")
        #expect(one.model.selection(in: one.text) == ComposerSelection(range: 2..<5))
        #expect(one.model.notice == .attachment("full"))
        #expect(other.text == "stored")
        #expect(other.model.selection(in: other.text) == .end(of: "stored"))
        #expect(other.model.notice == nil)
    }

    /// The draft holds the text when there is one (#395: the field starts from it, never the host's older stored text).
    @Test func theDraftsTextIsTheComposersText() {
        let agent = Agent(draft: Self.draft(text: "look [Image #1]"))
        agent.initialText = "look"
        #expect(agent.text == "look [Image #1]")
        agent.model.setText("look [Image #1] here", in: agent.target)
        #expect(agent.draft?.text == "look [Image #1] here")
    }

    /// The window's draft mirrors every keystroke and every stored attach (#395); the stored text can be older (a pending
    /// screenshot applied as the draft was made, after the host read it). Without a draft the stored text is all there is.
    @Test func theComposerStartsFromTheDraftsTextWhenThereIsOne() {
        let model = ComposerModel()
        func text(stored: String, draft: String?) -> String {
            model.text(in: ComposerModel.Target(draft: draft.map { Self.draft(text: $0) }, initialText: stored, write: { _ in }))
        }
        #expect(text(stored: "", draft: "[Image #1]") == "[Image #1]")
        #expect(text(stored: "kept", draft: "") == "")
        #expect(text(stored: "kept", draft: nil) == "kept")
    }

    @Test func typingDismissesTheNoticeButNotTheChangeItCameWith() {
        let agent = Agent()
        agent.model.setText("a", in: agent.target)
        agent.model.raise(.attachment("full"), in: agent.target)
        agent.model.setText("a", in: agent.target)
        #expect(agent.model.notice == .attachment("full"), "no change")
        agent.model.setText("", in: agent.target)
        #expect(agent.model.notice == .attachment("full"), "an emptied field keeps it")
        agent.model.setText("ab", in: agent.target)
        #expect(agent.model.notice == nil)
    }

    /// The draft changing its own text (a stored attach) is a text change for the notice and the popover.
    @Test func aDraftsOwnTextChangeDismissesTheNotice() {
        let agent = Agent(draft: Self.draft(text: "/x"))
        agent.model.raise(.invalid("no"), in: agent.target)
        agent.model.slashHighlightID = "x"
        agent.model.draftTextChanged(to: "/x")
        #expect(agent.model.notice == .invalid("no"), "the text it came with")
        agent.model.draftTextChanged(to: "/x [Image #1]")
        #expect(agent.model.notice == nil)
        #expect(agent.model.slashHighlightID == nil)
        #expect(agent.writes.isEmpty, "the draft stores its own text")
    }

    @Test func endingThePresentationsClosesThePickerAndQuickLook() {
        let model = ComposerModel()
        model.importing = true
        model.previewURL = URL(fileURLWithPath: "/tmp/a.png")
        model.endPresentations()
        #expect(!model.importing)
        #expect(model.previewURL == nil)
    }

    @Test func aTextChangeResetsTheSlashHighlightAndAnEscOnOtherText() {
        let agent = Agent()
        agent.model.setText("/co", in: agent.target)
        agent.model.slashHighlightID = "compact"
        agent.model.dismissSlash(in: agent.target)
        #expect(agent.model.slashDismissed != nil)
        agent.model.setText("/com", in: agent.target)
        #expect(agent.model.slashHighlightID == nil)
        #expect(agent.model.slashDismissed == nil)
    }

    @Test func movingTheCaretToAnotherTokenEndsAnEsc() {
        let agent = Agent()
        agent.model.setText("/co /mo", in: agent.target)
        agent.model.dismissSlash(in: agent.target)
        #expect(agent.model.slashDismissed != nil)
        agent.model.slashHighlightID = "model"
        agent.model.setSelection(ComposerSelection(range: 2..<2), in: agent.target)
        #expect(agent.model.slashDismissed == nil)
        #expect(agent.model.slashHighlightID == nil)
    }

    // MARK: Sends across a switch

    /// A send pressed in one agent finishes while the other is shown: it empties only its own agent's text and flag.
    @Test func aSendFinishingAfterASwitchTouchesOnlyItsAgent() async {
        let held = HeldSend()
        let one = Agent(draft: Self.draft(hooks: held.hooks))
        let other = Agent()
        let session = AgentSession(agent: Self.agent, source: { nil })
        one.model.setText("go", in: one.target)
        one.model.send("go", attachments: [], session: session, in: one.target)
        #expect(one.model.isSending)
        #expect(await waitFor { held.started == 1 })
        // The composer now shows the other agent, which gets typed into.
        other.model.setText("other's", in: other.target)
        held.release()
        #expect(await waitFor { !one.model.isSending })
        #expect(one.text == "")
        #expect(other.text == "other's")
        #expect(!other.model.isSending)
        #expect(other.writes.allSatisfy { $0 != "" })
    }

    @Test func aSendWithoutADraftEmptiesTheFieldOnlyWhileItHoldsThePrompt() async {
        let agent = Agent()
        let session = AgentSession(agent: Self.agent, source: { nil })
        var sent = 0
        agent.model.setText("go", in: agent.target)
        agent.model.send("go", attachments: [], session: session, in: agent.target, onSend: { sent += 1 })
        #expect(sent == 1)
        #expect(agent.text == "", "emptied as the send starts")
        agent.model.setText("on", in: agent.target)
        #expect(await waitFor { !agent.model.isSending })
        #expect(agent.text == "go\n\non", "refused (no connection): back ahead of what was typed meanwhile")
    }

    @Test func aCommandClearsItsAgentsTextOnlyWhenItSucceeds() async {
        let agent = Agent()
        agent.model.setText("/clear", in: agent.target)
        agent.model.run(typed: "/clear", in: agent.target) {}
        #expect(agent.model.isSending)
        #expect(await waitFor { !agent.model.isSending })
        #expect(agent.text == "")
        #expect(agent.writes.last == "")
        agent.model.setText("/clear", in: agent.target)
        agent.model.run(typed: "/clear", in: agent.target) { throw ProtocolError(code: .internalError, message: "busy") }
        #expect(await waitFor { !agent.model.isSending })
        #expect(agent.text == "/clear")
        #expect(agent.model.notice == .failure("busy"))
    }

    /// #848: typed within the last second, emptying included; a write that changes nothing doesn't count.
    @Test func typedRecentlyLastsTheQuietAfterEachChange() async {
        let typing = ManualClock()
        let model = ComposerModel(clock: ManualClock(), typingClock: typing)
        let target = ComposerModel.Target(draft: nil, initialText: "", write: { _ in })
        model.setText("", in: target)
        #expect(!model.typedRecently, "no change")
        model.setText("a", in: target)
        #expect(model.typedRecently)
        await typing.waitForSleepers(1)
        typing.advance(by: QuestionKeyGate.quiet - .milliseconds(1))
        model.setText("", in: target)
        #expect(model.typedRecently, "emptying is typing")
        await typing.waitForSleepers(1)
        typing.advance(by: QuestionKeyGate.quiet)
        #expect(await waitFor { !model.typedRecently })
    }

    // MARK: Draft writes

    @Test func typingIsWrittenAfterAPauseForItsOwnAgent() async {
        let clock = ManualClock()
        let (one, other) = (Agent(clock: clock), Agent(clock: clock))
        one.model.setText("a", in: one.target)
        one.model.setText("ab", in: one.target)
        await clock.waitForSleepers(1)
        #expect(clock.sleeperCount == 1, "each change replaces the pending write")
        #expect(one.writes.isEmpty)
        clock.advance(by: ComposerModel.draftWriteDelay)
        #expect(await waitFor { one.writes == ["ab"] })
        #expect(other.writes.isEmpty)
    }

    @Test func anEmptiedFieldIsWrittenAtOnceAndCancelsThePendingWrite() async {
        let clock = ManualClock()
        let agent = Agent(clock: clock)
        agent.model.setText("a", in: agent.target)
        await clock.waitForSleepers(1)
        agent.model.setText("", in: agent.target)
        #expect(agent.writes == [""])
        clock.advance(by: ComposerModel.draftWriteDelay)
        await settle()
        #expect(agent.writes == [""])
    }

    /// A switch flushes the pending write to the agent it belongs to, never the shown one.
    @Test func aFlushWritesThePendingTextToItsAgent() async {
        let clock = ManualClock()
        let (one, other) = (Agent(clock: clock), Agent(clock: clock))
        one.model.setText("half", in: one.target)
        one.model.flushDraftWrite()
        #expect(one.writes == ["half"])
        #expect(other.writes.isEmpty)
        one.model.flushDraftWrite()
        #expect(one.writes == ["half"], "nothing pending: nothing written")
        one.model.flushDraftWrite(orWriting: one.target)
        #expect(one.writes == ["half", "half"], "a disappearing composer writes its text either way")
        clock.advance(by: ComposerModel.draftWriteDelay)
        await settle()
        #expect(one.writes == ["half", "half"])
    }

    /// A pending write sends the text as it is when it fires (a draft's send emptied it meanwhile: never the old text).
    @Test func aPendingWriteWritesTheCurrentText() async {
        let clock = ManualClock()
        let host = DraftHost()
        let agent = Agent(clock: clock, draft: Self.draft(hooks: host.hooks))
        let session = AgentSession(agent: Self.agent, source: { nil })
        agent.model.setText("go", in: agent.target)
        await clock.waitForSleepers(1)
        agent.model.send("go", attachments: [], session: session, in: agent.target)
        #expect(await waitFor { !agent.model.isSending })
        clock.advance(by: ComposerModel.draftWriteDelay)
        await settle()
        #expect(agent.writes.allSatisfy { $0 == "" })
    }

    // MARK: A queued message's Edit

    @Test func aRestoreWithoutAViewLandsInTheModel() async {
        let agent = Agent()
        agent.model.setText("typed", in: agent.target)
        agent.model.restore(ComposerInsertion(text: "taken"), in: agent.target)
        #expect(agent.text == "typed\n\ntaken")
        #expect(agent.model.selection(in: agent.text) == .end(of: "typed\n\ntaken"))
        agent.model.restore(ComposerInsertion(text: "taken"), in: agent.target)
        #expect(agent.text == "typed\n\ntaken\n\ntaken", "the same text taken twice lands twice")
        agent.model.flushDraftWrite()
        #expect(agent.writes.last == "typed\n\ntaken\n\ntaken")
    }

    @Test func aRestoreWithADraftPutsTheAttachmentsBack() {
        let agent = Agent(draft: Self.draft())
        let info = AttachmentInfo(id: AttachmentID(hashing: Data([7])), name: "a.png", kind: .image, mimeType: "image/png", size: 1)
        agent.model.restore(
            ComposerInsertion(text: "see [Image #1]", attachments: [PromptAttachment(number: 1, id: info.id, info: info)]),
            in: agent.target)
        #expect(agent.text == "see [Image #1]")
        #expect(agent.draft?.attachments.items.count == 1)
        #expect(agent.model.selection(in: agent.text) == .end(of: "see [Image #1]"))
    }

    @Test func aRestoresNoticeSurvivesItsOwnChange() {
        let agent = Agent(draft: Self.draft())
        for _ in 0..<20 { _ = agent.draft?.attach([ComposerAttachmentFlow.described(ComposerDraftTests.png)], text: agent.text, selection: nil) }
        let info = AttachmentInfo(id: AttachmentID(hashing: Data([7])), name: "a.png", kind: .image, mimeType: "image/png", size: 1)
        agent.model.restore(
            ComposerInsertion(text: "[Image #1]", attachments: [PromptAttachment(number: 1, id: info.id, info: info)]),
            in: agent.target)
        #expect(agent.model.notice == .attachment("1 attachment didn't fit"))
    }

    // MARK: Prompt history (#613)

    /// A recalled prompt lands with the caret at its end and no slash popover over a `/command`; ↓ past the newest
    /// brings the draft back.
    @Test func aHistoryStepFillsTheFieldWithTheCaretAtTheEnd() {
        let agent = Agent()
        let source = ComposerHistorySource(prompts: { ["/review", "older"] })
        agent.model.setText("draft", in: agent.target)
        #expect(Composer.stepHistory(older: true, caret: .end, source: source, model: agent.model, target: agent.target))
        #expect(agent.text == "/review")
        #expect(agent.model.selection(in: agent.text) == .end(of: "/review"))
        #expect(agent.model.slashDismissed != nil, "the arrows go on through the history")
        #expect(Composer.stepHistory(older: false, caret: .end, source: source, model: agent.model, target: agent.target))
        #expect(agent.text == "draft")
        #expect(!Composer.stepHistory(older: false, caret: .end, source: source, model: agent.model, target: agent.target))
    }

    /// ↑ on an empty composer with a queued prompt hands it to the queue row's Edit.
    @Test func aHistoryStepTakesTheQueuedPromptThroughEdit() {
        let agent = Agent()
        var taken: [String] = []
        let source = ComposerHistorySource(prompts: { ["sent"] }, newestQueued: { "q" }, takeQueued: { taken.append($0) })
        let empty = ComposerCaretEdge(onFirstLine: true, onLastLine: true, atStart: true, atEnd: true)
        #expect(Composer.stepHistory(older: true, caret: empty, source: source, model: agent.model, target: agent.target))
        #expect(taken == ["q"])
        #expect(agent.text == "")
    }

    /// Past the oldest loaded prompt it loads older conversation and steps on, unless the text changed meanwhile.
    @Test func aHistoryStepLoadsOlderThenStepsOn() async {
        let agent = Agent()
        var prompts = ["new"]
        var loads = 0
        let source = ComposerHistorySource(
            prompts: { prompts }, hasOlder: { true },
            loadOlder: {
                loads += 1
                prompts = ["new", "old"]
                return true
            })
        #expect(Composer.stepHistory(older: true, caret: .end, source: source, model: agent.model, target: agent.target))
        #expect(agent.text == "new")
        #expect(Composer.stepHistory(older: true, caret: .end, source: source, model: agent.model, target: agent.target))
        #expect(await waitFor { agent.text == "old" })
        #expect(loads == 1)
    }

    /// A send starts the history over: edits kept for entries are forgotten.
    @Test func aSendResetsTheHistory() async {
        let agent = Agent()
        let source = ComposerHistorySource(prompts: { ["one"] })
        let session = AgentSession(agent: Self.agent, source: { nil })
        Composer.stepHistory(older: true, caret: .end, source: source, model: agent.model, target: agent.target)
        agent.model.setText("one!", in: agent.target)
        #expect(Composer.stepHistory(older: false, caret: .end, source: source, model: agent.model, target: agent.target))
        agent.model.send("x", attachments: [], session: session, in: agent.target)
        #expect(!agent.model.history.isNavigating)
        #expect(await waitFor { !agent.model.isSending })
        agent.model.setText("", in: agent.target)
        Composer.stepHistory(older: true, caret: .end, source: source, model: agent.model, target: agent.target)
        #expect(agent.text == "one", "the edit was forgotten")
    }
}
