#if os(macOS)
import AppKit
import PercolatorClient
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

/// The composer's glue to its per-agent model (#792), through a hosted agent surface: Return sends from the agent's
/// model, the slash popover's keys and a running pick go through it.
@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct ComposerHostedTests {
    @MainActor final class Record {
        var writes: [String] = []
        var clears = 0
    }

    @MainActor private struct Hosted {
        let window: NSWindow
        let field: ComposerNSTextView
        let state: AgentSurfaceState
        let session: AgentSession

        var target: ComposerModel.Target { ComposerModel.Target(draft: nil, initialText: "", write: { _ in }) }

        func close() async {
            window.close()
            await session.stop()
        }
    }

    private func host(draft: ComposerDraft?, record: Record) async throws -> Hosted {
        let source = IncrementalTranscriptTests.Source([.user(UserMessage(id: "u", text: "go", parentToolUseID: nil))])
        let session = AgentSession(agent: IncrementalTranscriptTests.Source.agent, source: { source }, flushInterval: .zero)
        session.start()
        #expect(await waitUntil { session.phase == .live })
        let state = AgentSurfaceState()
        let view = AgentSurfaceView(
            session: session, activity: AgentActivity(), onDraftChange: { record.writes.append($0) },
            onClear: { record.clears += 1 },
            attachments: draft.map { ComposerAttachmentsInput(draft: $0, previews: nil, previewFile: { _, _ in nil }) },
            state: state)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view)
        window.contentView?.layoutSubtreeIfNeeded()
        #expect(await waitUntil { window.contentView.flatMap { TranscriptRenderTests.Probe.find(ComposerNSTextView.self, in: $0) } != nil })
        let field = try #require(window.contentView.flatMap { TranscriptRenderTests.Probe.find(ComposerNSTextView.self, in: $0) })
        return Hosted(window: window, field: field, state: state, session: session)
    }

    private func type(_ text: String, in hosted: Hosted) {
        hosted.field.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
        hosted.window.contentView?.layoutSubtreeIfNeeded()
    }

    @Test func returnSendsTheTypedTextThroughTheAgentsDraft() async throws {
        let draftHost = DraftHost()
        let draft = ComposerModelTests.draft(hooks: draftHost.hooks)
        let record = Record()
        let hosted = try await host(draft: draft, record: record)
        type("hello", in: hosted)
        hosted.field.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        #expect(await draftHost.nextSend() == "hello")
        #expect(await waitUntil { draft.text == "" && !hosted.state.composer.isSending })
        #expect(await waitUntil { hosted.field.modelText == "" })
        await hosted.close()
    }

    /// A stored attach changes the draft's text without the field: the shown composer takes it as a text change.
    @Test func aStoredAttachDismissesTheShownNotice() async throws {
        let draft = ComposerModelTests.draft()
        let hosted = try await host(draft: draft, record: Record())
        let model = hosted.state.composer
        let target = ComposerModel.Target(draft: draft, initialText: "", write: { _ in })
        type("/nope", in: hosted)
        model.raise(.invalid("no such command"), in: target)
        hosted.window.contentView?.layoutSubtreeIfNeeded()
        let info = AttachmentInfo(id: AttachmentID(hashing: Data([9])), name: "a.png", kind: .image, mimeType: "image/png", size: 1)
        #expect(draft.attachStored(info) == nil)
        #expect(await waitUntil { model.notice == nil })
        #expect(await waitUntil { hosted.field.modelText == draft.text })
        await hosted.close()
    }

    /// ↓ moves the highlight, Esc dismisses the popover on this text, typing on brings it back; Return on a bare
    /// `/clear` runs it from the model and empties the field.
    @Test func slashKeysAndARunningPickGoThroughTheModel() async throws {
        let record = Record()
        let hosted = try await host(draft: nil, record: record)
        let model = hosted.state.composer
        type("/cle", in: hosted)
        #expect(model.text(in: hosted.target) == "/cle")
        hosted.field.doCommand(by: #selector(NSResponder.moveDown(_:)))
        #expect(model.slashHighlightID != nil)
        hosted.field.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        #expect(model.slashDismissed != nil)
        type("a", in: hosted)
        #expect(model.slashDismissed == nil)
        hosted.field.doCommand(by: #selector(NSResponder.deleteBackward(_:)))
        hosted.window.contentView?.layoutSubtreeIfNeeded()
        #expect(await waitUntil { model.text(in: hosted.target) == "/cle" })
        hosted.field.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        #expect(await waitUntil { record.clears == 1 && !model.isSending })
        #expect(model.text(in: hosted.target) == "")
        #expect(await waitUntil { hosted.field.modelText == "" })
        await hosted.close()
    }
}
#endif
