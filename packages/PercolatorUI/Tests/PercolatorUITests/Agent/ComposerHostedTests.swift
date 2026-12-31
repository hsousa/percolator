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
        var archives = 0
        var diffs = 0
        var renames: [String?] = []
        var forks = 0

        /// The session hooks of #923, each counting here; `/fork` throws while `forkFails`.
        func hooks(forkFails: Bool = false) -> SessionSlashHooks {
            SessionSlashHooks(
                archive: { self.archives += 1 }, rename: { self.renames.append($0) }, openDiff: { self.diffs += 1 },
                fork: {
                    if forkFails { throw SessionSlashError.nothingToFork }
                    self.forks += 1
                })
        }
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

    private func host(draft: ComposerDraft?, record: Record, hooks: SessionSlashHooks = SessionSlashHooks()) async throws -> Hosted {
        let source = IncrementalTranscriptTests.Source([.user(UserMessage(id: "u", text: "go", parentToolUseID: nil))])
        let session = AgentSession(agent: IncrementalTranscriptTests.Source.agent, source: { source }, flushInterval: .zero)
        session.start()
        #expect(await waitUntil { session.phase == .live })
        let state = AgentSurfaceState()
        let view = AgentSurfaceView(
            session: session, activity: AgentActivity(), onDraftChange: { record.writes.append($0) },
            onClear: { record.clears += 1 }, sessionHooks: hooks,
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

    /// #1676: a region's drag moves and resizes the composer on every step; the slash popover's frames ran it all again.
    @Test func aResizeRunsNoComposerAgain() async throws {
        let source = IncrementalTranscriptTests.Source([.user(UserMessage(id: "u", text: "go", parentToolUseID: nil))])
        let session = AgentSession(agent: IncrementalTranscriptTests.Source.agent, source: { source }, flushInterval: .zero)
        session.start()
        #expect(await waitUntil { session.phase == .live })
        let probe = ComposerProbe()
        let view = AgentSurfaceView(
            session: session, activity: AgentActivity(), onDraftChange: { _ in }, onClear: {}, attachments: nil, state: AgentSurfaceState())
        let window = TestWindow(width: 600, height: 400)
        let host = NSHostingView(rootView: view.environment(\.composerProbe, probe))
        host.sizingOptions = []
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        host.frame = container.bounds
        container.addSubview(host)
        window.contentView = container
        window.show()
        #expect(await waitUntil { probe.bodies > 0 })
        await runMainLoop(for: 0.5)
        probe.bodies = 0
        for step in 1 ... 10 {
            host.frame = NSRect(x: step * 6, y: 0, width: 600 - step * 6, height: 400)
            host.layoutSubtreeIfNeeded()
            await runMainLoop(for: 0.02)
        }
        #expect(probe.bodies == 0)
        window.close()
        await session.stop()
    }

    /// #1696: narrower text wraps and grows the field in the same layout pass; invalidated in the middle of it, the window
    /// was laid out twice on every step.
    @Test func aNarrowerFieldGrowsWithoutAnotherPass() async throws {
        let hosted = try await host(draft: nil, record: Record())
        type("a prompt long enough to take a second line once the region it is typed in is dragged narrower", in: hosted)
        let scroll = try #require(hosted.field.enclosingScrollView as? ComposerScrollView)
        await runMainLoop(for: 0.1)
        let (height, width, invalidations) = (scroll.frame.height, scroll.frame.width, scroll.heightInvalidations)
        hosted.window.setContentSize(NSSize(width: 340, height: 400))
        hosted.window.contentView?.layoutSubtreeIfNeeded()
        #expect(scroll.frame.width < width)
        #expect(scroll.frame.height > height)
        #expect(scroll.frame.height == hosted.field.fittingHeight(forWidth: scroll.frame.width))
        #expect(scroll.heightInvalidations == invalidations)
        hosted.window.setContentSize(NSSize(width: 600, height: 400))
        hosted.window.contentView?.layoutSubtreeIfNeeded()
        #expect(scroll.frame.height == height)
        await hosted.close()
    }

    /// ↑ in the empty field recalls the agent's sent prompt through the surface's history source (#613; nothing queued),
    /// ↓ past it brings the empty draft back.
    @Test func arrowsRecallTheAgentsPromptThroughTheSurface() async throws {
        let hosted = try await host(draft: nil, record: Record())
        hosted.field.doCommand(by: #selector(NSResponder.moveUp(_:)))
        #expect(await waitUntil { hosted.field.modelText == "go" })
        #expect(hosted.state.composer.history.isNavigating)
        hosted.field.doCommand(by: #selector(NSResponder.moveDown(_:)))
        #expect(await waitUntil { hosted.field.modelText == "" })
        await hosted.close()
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

    /// ↓ moves the highlight, Esc dismisses the popover on this text, typing on brings it back; Return on `/cle` only
    /// completes to `/clear ` (#1112), the next Return runs it from the model and empties the field.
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
        #expect(await waitUntil { model.text(in: hosted.target) == "/clear " })
        #expect(record.clears == 0, "the completing Return ran nothing")
        hosted.window.contentView?.layoutSubtreeIfNeeded()
        hosted.field.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        #expect(await waitUntil { record.clears == 1 && !model.isSending })
        #expect(model.text(in: hosted.target) == "")
        #expect(await waitUntil { hosted.field.modelText == "" })
        await hosted.close()
    }

    /// #923: Return on `/archive`, `/diff` and `/fork` runs the host's hook once and empties the field.
    @Test(arguments: ["/archive", "/diff", "/fork"])
    func aSessionCommandRunsItsHookAndEmptiesTheField(_ command: String) async throws {
        let record = Record()
        let hosted = try await host(draft: nil, record: record, hooks: record.hooks())
        let model = hosted.state.composer
        type(command, in: hosted)
        hosted.field.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        #expect(await waitUntil { record.archives + record.diffs + record.forks == 1 && !model.isSending })
        #expect(record.archives == (command == "/archive" ? 1 : 0))
        #expect(record.diffs == (command == "/diff" ? 1 : 0))
        #expect(record.forks == (command == "/fork" ? 1 : 0))
        #expect(await waitUntil { model.text(in: hosted.target) == "" })
        await hosted.close()
    }

    /// `/rename <title>` hands the title to the host, a trimmed one.
    @Test func renameWithATitleRunsItsHookWithTheTitle() async throws {
        let record = Record()
        let hosted = try await host(draft: nil, record: record, hooks: record.hooks())
        let model = hosted.state.composer
        type("/rename  Fix login ", in: hosted)
        hosted.field.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        #expect(await waitUntil { record.renames == ["Fix login"] && !model.isSending })
        #expect(await waitUntil { model.text(in: hosted.target) == "" })
        await hosted.close()
    }

    /// A refused session command keeps the draft and shows the reason inline.
    @Test func aFailingForkKeepsTheDraftAndShowsTheReason() async throws {
        let record = Record()
        let hosted = try await host(draft: nil, record: record, hooks: record.hooks(forkFails: true))
        let model = hosted.state.composer
        type("/fork", in: hosted)
        hosted.field.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        #expect(await waitUntil {
            if case .failure(let message)? = model.notice { message == SessionSlashError.nothingToFork.errorDescription } else { false }
        })
        #expect(model.text(in: hosted.target) == "/fork")
        #expect(SessionSlashError.nothingToFork.errorDescription?.isEmpty == false)
        await hosted.close()
    }

    /// Without a hook a session command is sent as the prompt it is typed as.
    @Test func withoutAHookASessionCommandIsNotRun() async throws {
        let record = Record()
        let hosted = try await host(draft: nil, record: record)
        type("/diff", in: hosted)
        hosted.field.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        #expect(record.diffs == 0)
        await hosted.close()
    }
}
#endif
