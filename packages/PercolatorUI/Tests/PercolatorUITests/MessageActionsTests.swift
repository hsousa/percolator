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
