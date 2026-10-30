#if os(macOS)
import AppKit
#endif
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

@MainActor
@Suite struct MessageActionsTests {
    @MainActor final class Recorder { var strings: [String] = [] }

    private func context(_ recorder: Recorder) -> MessageActionContext {
        MessageActionContext(pasteboard: MessagePasteboard { recorder.strings.append($0) })
    }

    private let reply = "Here is **bold** and code:\n\n```swift\nlet x = 1\n```\n"

    @Test func promptAndReplyRowsBecomeTargets() {
        let prompt = TranscriptRow.prompt(UserMessage(id: "p1", text: "hello", parentToolUseID: nil))
        #expect(MessageTarget(row: prompt) == MessageTarget(rowID: "p1", kind: .prompt, text: "hello", isStreaming: false))
        let text = TranscriptRow.text(id: "m#0", text: reply, isStreaming: true)
        #expect(MessageTarget(row: text) == MessageTarget(rowID: "m#0", kind: .reply, text: reply, isStreaming: true))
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
            .turn(id: "u", result, limit: nil),
            .exit(id: "e", ProcessExit(status: 1, signaled: false, message: nil)),
            .agentExit(AgentExit(reason: .crashed, message: nil, at: .now)),
            .notice(id: "n", .object([:]))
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

    @Test func noKindKeepsItsToolbarAlwaysVisible() {
        for kind in [MessageKind.prompt, .reply, .queued] { #expect(!MessageActions.toolbarAlwaysVisible(for: kind)) }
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
}
