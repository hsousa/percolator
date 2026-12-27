#if os(macOS)
import AppKit
#endif
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

@MainActor
@Suite(.timeLimit(.minutes(1))) struct MessageActionsTests {
    @MainActor final class Recorder { var strings: [String] = [] }

    private func context(_ recorder: Recorder) -> MessageActionContext {
        MessageActionContext(pasteboard: MessagePasteboard { recorder.strings.append($0) })
    }

    private let reply = "Here is **bold** and code:\n\n```swift\nlet x = 1\n```\n"

    @Test func promptAndReplyRowsBecomeTargets() {
        let prompt = TranscriptRow.prompt(UserMessage(id: "p1", text: "hello", parentToolUseID: nil))
        #expect(MessageTarget(row: prompt) == MessageTarget(rowID: "p1", kind: .prompt, text: "hello", isStreaming: false))
        let text = TranscriptRow.text(id: "m#0", text: reply, isStreaming: true)
        #expect(MessageTarget(row: text) == MessageTarget(rowID: "m#0", kind: .reply, text: reply, isStreaming: true, messageID: "m"))
    }

    @Test func theSendTimeReachesTheTarget() {
        let sent = Date(timeIntervalSince1970: 1_800_000_000)
        let prompt = TranscriptRow.prompt(UserMessage(id: "p1", text: "hello", parentToolUseID: nil, sentAt: sent))
        #expect(MessageTarget(row: prompt)?.sentAt == sent)
        let reply = TranscriptRow.text(id: "m#0", text: "x", isStreaming: false, sentAt: sent)
        #expect(MessageTarget(row: reply)?.sentAt == sent)
        #expect(MessageTarget(row: .text(id: "m#1", text: "x", isStreaming: false))?.sentAt == nil)
        #expect(MessageTarget(row: .prompt(UserMessage(id: "p2", text: "hi", parentToolUseID: nil)))?.sentAt == nil)
    }

    @Test func otherRowsAreNotTargets() {
        let result = TurnResult(isError: false, subtype: "success", text: nil, durationMs: nil, costUSD: nil)
        let rows: [TranscriptRow] = [
            .thinking(id: "th", text: "hmm", isStreaming: false),
            .tool(ToolRow(id: "k", name: "Bash", input: .object([:]), result: nil, children: [])),
            .turn(id: "u", result),
            .exit(id: "e", ProcessExit(status: 1, signaled: false, message: nil)),
            .agentExit(AgentExit(reason: .crashed, message: nil, at: .now)),
            .notice(id: "n", .object([:])),
            .agentNotice(id: "an", AgentNotice(level: .warning, text: "careful"))
        ]
        for row in rows { #expect(MessageTarget(row: row) == nil) }
    }

    @Test func everyKindGetsCopyEnabled() {
        for kind in [MessageKind.prompt, .reply, .queued] {
            let target = MessageTarget(rowID: "r", kind: kind, text: "t", isStreaming: false)
            let actions = MessageActions.actions(for: target, context: context(Recorder()))
            #expect(actions.map(\.id) == ["copy"])
            #expect(actions.first?.isEnabled == true)
            #expect(actions.first?.style == .icon)
            #expect(actions.first?.symbol == "doc.on.doc")
            #expect(actions.first?.confirmationSymbol == "checkmark")
            #expect(actions.first?.confirmation?.isEmpty == false)
            #expect(actions.first?.title.isEmpty == false)
            #expect(actions.first?.detail.isEmpty == false)
        }
    }

    @Test func aStreamingMessageHasNoActions() {
        let target = MessageTarget(rowID: "r", kind: .reply, text: "partial", isStreaming: true)
        #expect(MessageActions.actions(for: target, context: context(Recorder())).isEmpty)
    }

    @Test func copyWritesThePromptText() {
        let recorder = Recorder()
        let target = MessageTarget(rowID: "p", kind: .prompt, text: "hello there", isStreaming: false)
        MessageActions.actions(for: target, context: context(recorder)).first?.perform()
        #expect(recorder.strings == ["hello there"])
    }

    @Test func copyWritesTheReplyMarkdownSourceUnchanged() {
        let recorder = Recorder()
        let target = MessageTarget(rowID: "m#0", kind: .reply, text: reply, isStreaming: false)
        MessageActions.actions(for: target, context: context(recorder)).first?.perform()
        #expect(recorder.strings == [reply])
    }

    @Test func copyOfAnEmptyMessageWritesAnEmptyString() {
        let recorder = Recorder()
        let target = MessageTarget(rowID: "p", kind: .prompt, text: "", isStreaming: false)
        MessageActions.actions(for: target, context: context(recorder)).first?.perform()
        #expect(recorder.strings == [""])
    }

    /// A delivered message (#1512) reads as sent: its toolbar waits for hover.
    @Test func onlyMessagesStillQueuedKeepTheirToolbarAlwaysVisible() throws {
        for kind in [MessageKind.prompt, .reply] {
            #expect(!MessageActions.toolbarAlwaysVisible(for: MessageTarget(rowID: "r", kind: kind, text: "t", isStreaming: false)))
        }
        #expect(MessageActions.toolbarAlwaysVisible(for: try queuedTarget()))
        #expect(!MessageActions.toolbarAlwaysVisible(for: try queuedTarget(delivered: true)))
    }

    // MARK: Queued messages

    @MainActor final class QueueRecorder {
        var calls: [String] = []
    }

    private func queueContext(_ recorder: QueueRecorder, canEdit: Bool = true, locked: ComposerDisabledReason? = nil) -> MessageActionContext {
        MessageActionContext(
            pasteboard: MessagePasteboard { recorder.calls.append("copy:\($0)") },
            queue: QueueActions(
                sendNow: { recorder.calls.append("send-now:\($0)") },
                cancel: { recorder.calls.append("cancel:\($0)") },
                edit: { recorder.calls.append("edit:\($0)") },
                canEdit: canEdit, locked: locked, revision: 0
            )
        )
    }

    private let queuedPrompt = QueuedPrompt(id: "q1", text: "then run the tests", queuedAt: Date(timeIntervalSince1970: 1_800_000_000))

    @Test func aQueuedRowBecomesAQueuedTarget() throws {
        let target = try #require(MessageTarget(row: .queued(queuedPrompt, paused: true)))
        #expect(target.rowID == "queued-q1")
        #expect(target.kind == .queued)
        #expect(target.text == "then run the tests")
        #expect(!target.isStreaming)
        #expect(target.sentAt == nil)
        #expect(target.queuedID == "q1")
        // Other kinds carry no queue id.
        #expect(MessageTarget(row: .prompt(UserMessage(id: "p", text: "x", parentToolUseID: nil)))?.queuedID == nil)
    }

    @Test func aQueuedMessageGetsCopyEditCancelAndSendNowInOrder() throws {
        let target = try #require(MessageTarget(row: .queued(queuedPrompt, paused: false)))
        let actions = MessageActions.actions(for: target, context: queueContext(QueueRecorder()))
        #expect(actions.map(\.id) == ["copy", "edit", "cancel", "send-now"])
        let edit = try #require(actions.first { $0.id == "edit" })
        #expect(edit.title == "Edit")
        #expect(edit.symbol == "pencil")
        #expect(edit.isEnabled)
        #expect(edit.style == .icon)
        let cancel = try #require(actions.first { $0.id == "cancel" })
        #expect(cancel.title == "Cancel")
        #expect(cancel.symbol == "xmark")
        #expect(cancel.style == .icon)
        let sendNow = try #require(actions.first { $0.id == "send-now" })
        #expect(sendNow.title == "Send now")
        #expect(sendNow.style == .labeled)
        #expect(sendNow.isEnabled)
        for action in actions { #expect(!action.detail.isEmpty) }
    }

    /// #1644: the daemon won't give its text back to a composer.
    @Test func aQueuedMessageFromPageNotesHasNoEdit() throws {
        var prompt = queuedPrompt
        prompt.notes = PromptNotes(notes: [PromptNote(id: "n", text: "red", target: .unknown("x"))])
        let target = try #require(MessageTarget(row: .queued(prompt, paused: false)))
        let actions = MessageActions.actions(for: target, context: queueContext(QueueRecorder()))
        #expect(actions.map(\.id) == ["copy", "cancel", "send-now"])
    }

    /// #1645: Copy gives the card's words, queued or sent, never the prompt made for the agent; a message that starts like
    /// a command is still no command, so it goes into the running turn.
    @Test func aMessageFromPageNotesCopiesReadableText() throws {
        let element = PageElement(selector: ["#a"], tag: "button", role: "button", label: "Sign up", html: "<button>", x: 0, y: 0, width: 1, height: 1)
        let view = PageView(url: "https://example.com/pricing", width: 1, height: 1, scrollX: 0, scrollY: 0)
        let notes = PromptNotes(message: "/clear things up", notes: [
            PromptNote(id: "n", text: "red", target: .element(element), view: view), PromptNote(id: "o", text: "blue", target: .unknown("x"), view: view),
        ])
        let copied = "/clear things up\n\nhttps://example.com/pricing\n1. red (Button “Sign up”)\n2. blue"
        let sent = UserMessage(id: "p", text: "BEGIN PAGE TEXT", parentToolUseID: nil, notes: notes)
        #expect(MessageTarget(row: .prompt(sent))?.text == copied)
        var prompt = queuedPrompt
        prompt.notes = notes
        let target = try #require(MessageTarget(row: .queued(prompt, paused: false)))
        #expect(target.text == copied)
        let actions = MessageActions.actions(for: target, context: deliveringContext(QueueRecorder()))
        #expect(actions.map(\.id) == ["copy", "cancel", "send-now", "interrupt-send"])
    }

    @Test func withoutQueueActionsAQueuedMessageOnlyCopies() throws {
        let target = try #require(MessageTarget(row: .queued(queuedPrompt, paused: false)))
        #expect(MessageActions.actions(for: target, context: context(Recorder())).map(\.id) == ["copy"])
    }

    @Test func editIsDisabledWhileTheComposerHoldsText() throws {
        let target = try #require(MessageTarget(row: .queued(queuedPrompt, paused: false)))
        let actions = MessageActions.actions(for: target, context: queueContext(QueueRecorder(), canEdit: false))
        let edit = try #require(actions.first { $0.id == "edit" })
        #expect(!edit.isEnabled)
        #expect(edit.detail == "Clear the composer to edit.")
        #expect(actions.filter { $0.id != "edit" }.allSatisfy { $0.isEnabled })
    }

    /// An unavailable provider (#235) locks Edit and Send now and says why; Cancel (and Copy) still work.
    @Test func whileTheProviderIsUnavailableOnlyCancelAndCopyStayEnabledWithItsReason() throws {
        let target = try #require(MessageTarget(row: .queued(queuedPrompt, paused: true)))
        for canEdit in [true, false] {
            let actions = MessageActions.actions(
                for: target, context: queueContext(QueueRecorder(), canEdit: canEdit, locked: .providerUnavailable))
            #expect(actions.map(\.id) == ["copy", "edit", "cancel", "send-now"])
            #expect(actions.filter(\.isEnabled).map(\.id) == ["copy", "cancel"])
            for id in ["edit", "send-now"] {
                let action = try #require(actions.first { $0.id == id })
                #expect(action.detail == "This agent's provider isn't available on this host, so nothing can be sent.")
            }
        }
    }

    @Test func queuedActionsCallTheirClosureWithThePromptID() throws {
        let recorder = QueueRecorder()
        let target = try #require(MessageTarget(row: .queued(queuedPrompt, paused: false)))
        for action in MessageActions.actions(for: target, context: queueContext(recorder)) { action.perform() }
        #expect(recorder.calls == ["copy:then run the tests", "edit:q1", "cancel:q1", "send-now:q1"])
    }

    /// A composer without a field (iOS until #437) can't take the text back: Edit would lose the message.
    @Test func withoutAnEditorAQueuedMessageOffersNoEdit() throws {
        let target = try #require(MessageTarget(row: .queued(queuedPrompt, paused: false)))
        var context = queueContext(QueueRecorder())
        context.queue?.offersEdit = false
        #expect(MessageActions.actions(for: target, context: context).map(\.id) == ["copy", "cancel", "send-now"])
    }

    // MARK: Into the running turn (#1512)

    private func deliveringContext(_ recorder: QueueRecorder, locked: ComposerDisabledReason? = nil) -> MessageActionContext {
        var context = queueContext(recorder, locked: locked)
        context.queue?.deliversNow = true
        context.queue?.deliver = { recorder.calls.append("deliver:\($0)") }
        return context
    }

    private func queuedTarget(text: String = "then run the tests", delivered: Bool? = nil) throws -> MessageTarget {
        try #require(MessageTarget(row: .queued(QueuedPrompt(id: "q1", text: text, queuedAt: .distantPast, delivered: delivered), paused: false)))
    }

    /// Send now goes into the turn, so interrupting it is its own action.
    @Test func sendNowDeliversWhileTheTurnTakesMessages() throws {
        let recorder = QueueRecorder()
        let actions = MessageActions.actions(for: try queuedTarget(), context: deliveringContext(recorder))
        #expect(actions.map(\.id) == ["copy", "edit", "cancel", "send-now", "interrupt-send"])
        actions.suffix(2).forEach { $0.perform() }
        #expect(recorder.calls == ["deliver:q1", "send-now:q1"])
        #expect(actions[3].detail != actions[4].detail)
    }

    /// The turn already has it: only Interrupt and send is left, whether or not the turn still takes messages.
    @Test func aDeliveredMessageOffersOnlyInterruptAndSend() throws {
        for delivers in [true, false] {
            let recorder = QueueRecorder()
            let context = delivers ? deliveringContext(recorder) : queueContext(recorder)
            let target = try queuedTarget(delivered: true)
            #expect(target.delivered)
            let actions = MessageActions.actions(for: target, context: context)
            #expect(actions.map(\.id) == ["copy", "edit", "cancel", "interrupt-send"])
            #expect(actions.last?.style == .labeled)
            actions.last?.perform()
            #expect(recorder.calls == ["send-now:q1"])
        }
    }

    /// A slash command can't go into a turn: its Send now interrupts, as before.
    @Test func aQueuedCommandIsNeverDelivered() throws {
        let recorder = QueueRecorder()
        let actions = MessageActions.actions(for: try queuedTarget(text: " /compact"), context: deliveringContext(recorder))
        #expect(actions.map(\.id) == ["copy", "edit", "cancel", "send-now"])
        actions.last?.perform()
        #expect(recorder.calls == ["send-now:q1"])
    }

    @Test func whileLockedNeitherSendWorks() throws {
        let actions = MessageActions.actions(for: try queuedTarget(), context: deliveringContext(QueueRecorder(), locked: .providerUnavailable))
        #expect(actions.filter(\.isEnabled).map(\.id) == ["copy", "cancel"])
    }

    @Test func aQuickReplyIsCopiedAndReadLikeAReply() throws {
        let target = try #require(MessageTarget(row: .quickReply(id: "quick-reply-u", text: "On it.")))
        #expect(target.kind == .reply && target.text == "On it." && !target.forkable)
        let context = readerContext(MessageReader(synthesizer: SilentSpeechSynthesizer()))
        #expect(MessageActions.actions(for: target, context: context).map(\.id) == ["copy", "read-aloud"])
    }

    /// The queue's actions belong to queued rows only.
    @Test func promptsAndRepliesNeverGetQueueActions() {
        for kind in [MessageKind.prompt, .reply] {
            let target = MessageTarget(rowID: "r", kind: kind, text: "t", isStreaming: false)
            #expect(MessageActions.actions(for: target, context: queueContext(QueueRecorder())).map(\.id) == ["copy"])
        }
    }

    // MARK: Read Aloud

    private func readerContext(_ reader: MessageReader, _ recorder: Recorder = Recorder()) -> MessageActionContext {
        MessageActionContext(pasteboard: MessagePasteboard { recorder.strings.append($0) }, reader: reader)
    }

    private func replyTarget(_ id: String = "m#0", text: String? = nil, streaming: Bool = false) -> MessageTarget {
        MessageTarget(rowID: id, kind: .reply, text: text ?? "Hello there.", isStreaming: streaming)
    }

    @Test func aReplyWithAReaderGetsReadAloudAfterCopy() {
        let context = readerContext(MessageReader(synthesizer: SilentSpeechSynthesizer()))
        #expect(MessageActions.actions(for: replyTarget(), context: context).map(\.id) == ["copy", "read-aloud"])
    }

    @Test func promptsAndQueuedMessagesNeverGetReadAloud() {
        let context = readerContext(MessageReader(synthesizer: SilentSpeechSynthesizer()))
        for kind in [MessageKind.prompt, .queued] {
            let target = MessageTarget(rowID: "r", kind: kind, text: "Hello there.", isStreaming: false)
            #expect(MessageActions.actions(for: target, context: context).map(\.id) == ["copy"])
        }
    }

    @Test func withoutAReaderThereIsNoReadAloud() {
        #expect(MessageActions.actions(for: replyTarget(), context: context(Recorder())).map(\.id) == ["copy"])
    }

    @Test func aStreamingReplyHasNoReadAloud() {
        let context = readerContext(MessageReader(synthesizer: SilentSpeechSynthesizer()))
        #expect(MessageActions.actions(for: replyTarget(streaming: true), context: context).isEmpty)
    }

    @Test func idleReadAloudOffersToRead() throws {
        let context = readerContext(MessageReader(synthesizer: SilentSpeechSynthesizer()))
        let action = try #require(MessageActions.actions(for: replyTarget(), context: context).last)
        #expect(action.title == "Read Aloud")
        #expect(action.symbol == "speaker.wave.2")
        #expect(action.detail == "Reads this message aloud.")
        #expect(action.isEnabled)
        #expect(action.style == .icon)
        #expect(action.confirmation == nil)
        #expect(action.confirmationSymbol == nil)
    }

    @Test func theSpeakingRowOffersToStop() throws {
        let reader = MessageReader(synthesizer: SilentSpeechSynthesizer())
        reader.read(rowID: "m#0", markdown: "Hello there.")
        let action = try #require(MessageActions.actions(for: replyTarget(), context: readerContext(reader)).last)
        #expect(action.title == "Stop Reading")
        #expect(action.symbol == "stop.fill")
        #expect(action.detail == "Stops reading this message aloud.")
    }

    @Test func anotherRowSpeakingStillOffersToRead() throws {
        let reader = MessageReader(synthesizer: SilentSpeechSynthesizer())
        reader.read(rowID: "other#0", markdown: "Hello there.")
        let action = try #require(MessageActions.actions(for: replyTarget(), context: readerContext(reader)).last)
        #expect(action.title == "Read Aloud")
        #expect(action.symbol == "speaker.wave.2")
    }

    @Test func performingStartsThenStopsReading() throws {
        let reader = MessageReader(synthesizer: SilentSpeechSynthesizer())
        let context = readerContext(reader)
        let target = replyTarget()
        try #require(MessageActions.actions(for: target, context: context).last).perform()
        #expect(reader.speakingRowID == "m#0")
        // Rebuilt, as the row's next render does.
        try #require(MessageActions.actions(for: target, context: context).last).perform()
        #expect(reader.speakingRowID == nil)
    }

    @Test func performingWhileAnotherRowSpeaksMovesTheReading() throws {
        let reader = MessageReader(synthesizer: SilentSpeechSynthesizer())
        reader.read(rowID: "other#0", markdown: "Hello there.")
        try #require(MessageActions.actions(for: replyTarget(), context: readerContext(reader)).last).perform()
        #expect(reader.speakingRowID == "m#0")
    }

    @Test func aReplyWithNoProseCannotBeRead() throws {
        let reader = MessageReader(synthesizer: SilentSpeechSynthesizer())
        let target = replyTarget(text: "```swift\nlet x = 1\n```\n")
        let action = try #require(MessageActions.actions(for: target, context: readerContext(reader)).last)
        #expect(action.id == "read-aloud")
        #expect(!action.isEnabled)
        #expect(action.detail == "This message has no prose to read aloud.")
        action.perform()
        #expect(reader.speakingRowID == nil)
    }

    @Test func copyIsUnchangedForAReplyWithAReader() throws {
        let recorder = Recorder()
        let context = readerContext(MessageReader(synthesizer: SilentSpeechSynthesizer()), recorder)
        let target = MessageTarget(rowID: "m#0", kind: .reply, text: reply, isStreaming: false)
        let copy = try #require(MessageActions.actions(for: target, context: context).first)
        #expect(copy.id == "copy")
        #expect(copy.confirmationSymbol == "checkmark")
        copy.perform()
        #expect(recorder.strings == [reply])
    }

    @Test func theToolbarStaysShownOnlyForTheSpeakingRow() {
        let reader = MessageReader(synthesizer: SilentSpeechSynthesizer())
        let context = readerContext(reader)
        let target = replyTarget()
        #expect(!MessageActions.toolbarForcedVisible(for: target, context: context))
        reader.read(rowID: "m#0", markdown: "Hello there.")
        #expect(MessageActions.toolbarForcedVisible(for: target, context: context))
        #expect(!MessageActions.toolbarForcedVisible(for: replyTarget("m#1"), context: context))
        #expect(!MessageActions.toolbarForcedVisible(for: target, context: self.context(Recorder())))
    }

    /// Off unless a host turns it on: nested (subagent) rows rely on it.
    @Test func actionsAreOffByDefaultInTheEnvironment() {
        #expect(!EnvironmentValues().messageActionsEnabled)
    }

    #if os(macOS)
    /// The real writer, on a private pasteboard so the person's clipboard is untouched.
    @Test func thePasteboardWriterReplacesThePlainText() {
        let name = NSPasteboard.Name("percolator-tests-\(UUID().uuidString)")
        let board = NSPasteboard(name: name)
        defer { board.releaseGlobally() }
        board.clearContents()
        board.setString("old", forType: .string)
        board.setString("<b>old</b>", forType: .html)
        MessagePasteboard.named(name).setString("# new")
        #expect(board.string(forType: .string) == "# new")
        #expect(board.string(forType: .html) == nil)
    }
    #endif

    // MARK: Fork (#147)

    final class ForkRecorder: @unchecked Sendable { var targets: [MessageTarget] = [] }

    static func fork(_ recorder: ForkRecorder, revision: Int = 0) -> ForkAction {
        ForkAction(perform: { recorder.targets.append($0) }, revision: revision)
    }

    static let forkableReply = MessageTarget(
        rowID: "msg_1#2", kind: .reply, text: "t", isStreaming: false, messageID: "msg_1", forkable: true
    )

    @Test func forkFollowsCopyOnAForkableReplyAndCallsTheHost() {
        let recorder = ForkRecorder()
        var context = self.context(Recorder())
        context.fork = Self.fork(recorder)
        let actions = MessageActions.actions(for: Self.forkableReply, context: context)
        #expect(actions.map(\.id) == ["copy", "fork"])
        let fork = actions[1]
        #expect(fork.title == "Fork from Here")
        #expect(fork.detail == "Starts a new session from this point. This one stays as it is.")
        #expect(fork.symbol == "arrow.triangle.branch")
        fork.perform()
        #expect(recorder.targets == [Self.forkableReply])
    }

    @Test func forkComesBeforeReadAloud() {
        var context = readerContext(MessageReader(synthesizer: SilentSpeechSynthesizer()))
        context.fork = Self.fork(ForkRecorder())
        #expect(MessageActions.actions(for: Self.forkableReply, context: context).map(\.id) == ["copy", "fork", "read-aloud"])
    }

    @Test func forkNeedsTheContextAForkableReplyAndAMessageID() {
        var withFork = self.context(Recorder())
        withFork.fork = Self.fork(ForkRecorder())
        #expect(!MessageActions.actions(for: Self.forkableReply, context: self.context(Recorder())).map(\.id).contains("fork"))
        var notForkable = Self.forkableReply
        notForkable.forkable = false
        var noID = Self.forkableReply
        noID.messageID = nil
        var emptyID = Self.forkableReply
        emptyID.messageID = ""
        var streaming = Self.forkableReply
        streaming.isStreaming = true
        let prompt = MessageTarget(rowID: "u", kind: .prompt, text: "t", isStreaming: false, messageID: "msg_1", forkable: true)
        let queued = MessageTarget(rowID: "queued-q", kind: .queued, text: "t", isStreaming: false, queuedID: "q", messageID: "msg_1", forkable: true)
        for target in [notForkable, noID, emptyID, streaming, prompt, queued] {
            #expect(!MessageActions.actions(for: target, context: withFork).map(\.id).contains("fork"))
        }
    }

    @Test func aReplyRowCarriesItsMessageIDAndForkFlag() throws {
        let target = try #require(MessageTarget(row: .text(id: "msg_9#3", text: "x", isStreaming: false, forkable: true)))
        #expect(target.messageID == "msg_9")
        #expect(target.forkable)
        #expect(MessageTarget.messageID(fromRowID: "no-hash") == nil)
        #expect(MessageTarget(row: .prompt(UserMessage(id: "u", text: "p", parentToolUseID: nil)))?.messageID == nil)
    }
}
