#if os(macOS)
import AppKit
import PercolatorClient
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

/// A hosted agent surface reads its per-agent state from the object its host hands it (ADR 0016, #791).
@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct AgentSurfaceStateHostTests {
    /// A surface over a one-prompt conversation, in an unseen window, once its table and composer exist.
    private func surface(state: AgentSurfaceState?) async -> (window: NSWindow, session: AgentSession) {
        let source = IncrementalTranscriptTests.Source([.user(UserMessage(id: "u", text: "go", parentToolUseID: nil))])
        let session = AgentSession(agent: IncrementalTranscriptTests.Source.agent, source: { source }, flushInterval: .zero)
        session.start()
        #expect(await waitUntil { session.phase == .live && !session.conversation.items.isEmpty })
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: AgentSurfaceView(session: session, activity: AgentActivity(), state: state))
        window.contentView?.layoutSubtreeIfNeeded()
        #expect(await waitUntil { coordinator(in: window) != nil && composer(in: window) != nil })
        return (window, session)
    }

    private func coordinator(in window: NSWindow) -> TranscriptTableCoordinator? {
        window.contentView.flatMap { TranscriptRenderTests.Probe.find(TranscriptTableView.self, in: $0) }?.coordinator
    }

    private func composer(in window: NSWindow) -> ComposerNSTextView? {
        window.contentView.flatMap { TranscriptRenderTests.Probe.find(ComposerNSTextView.self, in: $0) }
    }

    @Test func aFollowOnTheHandedStateReachesTheSurfacesTranscript() async {
        let state = AgentSurfaceState()
        let (window, session) = await surface(state: state)
        #expect(coordinator(in: window)?.lastFollowRequest == 0)
        state.follow()
        #expect(await waitUntil { coordinator(in: window)?.lastFollowRequest == 1 })
        #expect(coordinator(in: window)?.lastJumpRequest == 0)
        window.close()
        await session.stop()
    }

    @Test func aJumpOnTheHandedStateReachesTheSurfacesTranscript() async {
        let state = AgentSurfaceState()
        let (window, session) = await surface(state: state)
        state.jump()
        #expect(await waitUntil { coordinator(in: window)?.lastJumpRequest == 1 })
        #expect(coordinator(in: window)?.lastFollowRequest == 0)
        window.close()
        await session.stop()
    }

    /// A panel's composer.insert held before the surface showed lands once it does, and one sent while it shows too; both
    /// through the window's host effects (#1425).
    @Test func aPanelInsertLandsInTheShownComposerThroughTheHostEffects() async {
        let state = AgentSurfaceState()
        let agent = IncrementalTranscriptTests.Source.agent
        let effects = PanelHostEffects(PanelHostActions(show: { _ in }, insert: { insert, _ in state.insert(insert) }))
        effects.insert(PanelComposerInsert(agentID: agent, content: .text("See #12")), in: SessionID(host: agent.host, local: "s"))
        let (window, session) = await surface(state: state)
        #expect(await waitUntil { composer(in: window)?.string == "See #12" })
        state.insert(PanelComposerInsert(agentID: agent, content: .text("and #13")))
        #expect(await waitUntil { composer(in: window)?.string == "See #12 and #13" })
        window.close()
        await session.stop()
    }

    /// A queued message's taken text lands in the composer of the surface that was handed the state.
    @Test func anInsertionOnTheHandedStateLandsInTheComposer() async {
        let state = AgentSurfaceState()
        let (window, session) = await surface(state: state)
        #expect(composer(in: window)?.string == "")
        state.insert(taking: QueueTaken(text: "taken back"), in: Self.target)
        #expect(await waitUntil { composer(in: window)?.string == "taken back" })
        window.close()
        await session.stop()
    }

    /// A state the surface was not handed is another agent's (or window's): nothing of it shows here.
    @Test func anotherStateChangesNothingHere() async {
        let (window, session) = await surface(state: AgentSurfaceState())
        let other = AgentSurfaceState()
        other.follow()
        other.jump()
        other.insert(taking: QueueTaken(text: "elsewhere"), in: Self.target)
        #expect(await staysFalse(for: .milliseconds(200)) {
            coordinator(in: window)?.lastFollowRequest != 0 || coordinator(in: window)?.lastJumpRequest != 0
                || composer(in: window)?.string != ""
        })
        window.close()
        await session.stop()
    }

    /// The surface's composer target in these tests: no attachments, no stored text.
    static let target = ComposerModel.Target(draft: nil, initialText: "", write: { _ in })

    private func session(_ local: String) async -> AgentSession {
        let source = IncrementalTranscriptTests.Source([.user(UserMessage(id: "u", text: "go", parentToolUseID: nil))])
        let agent = AgentID(host: HostID(rawValue: "h"), local: local)
        let session = AgentSession(agent: agent, source: { source }, flushInterval: .zero)
        session.start()
        #expect(await waitUntil { session.phase == .live && !session.conversation.items.isEmpty })
        return session
    }

    /// A kept surface handed another agent's session and state (ADR 0016, no `.id`) shows that agent's composer text and
    /// selection in the first pass, in the same field, and the first agent's again on the way back.
    @Test func aKeptSurfaceShowsTheHandedAgentsComposerInTheFirstPass() async throws {
        let (one, other) = (AgentSurfaceState(), AgentSurfaceState())
        one.composer.setText("first agent", in: Self.target)
        one.composer.setSelection(ComposerSelection(range: 0..<5), in: Self.target)
        other.composer.setText("second", in: Self.target)
        let (sessionOne, sessionOther) = (await session("a"), await session("b"))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let hosting = NSHostingView(rootView: AgentSurfaceView(session: sessionOne, activity: AgentActivity(), state: one))
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        #expect(await waitUntil { composer(in: window)?.modelText == "first agent" })
        let field = try #require(composer(in: window))
        #expect(field.modelSelection == ComposerSelection(range: 0..<5))

        one.composer.previewURL = URL(fileURLWithPath: "/tmp/a.png") // Quick Look open on the first agent
        hosting.rootView = AgentSurfaceView(session: sessionOther, activity: AgentActivity(), state: other)
        hosting.layoutSubtreeIfNeeded()
        #expect(composer(in: window) === field, "kept, not rebuilt")
        #expect(one.composer.previewURL == nil, "a presentation ends with its agent: it never reopens by itself")
        #expect(field.modelText == "second")
        #expect(field.modelSelection == .end(of: "second"))

        hosting.rootView = AgentSurfaceView(session: sessionOne, activity: AgentActivity(), state: one)
        hosting.layoutSubtreeIfNeeded()
        #expect(field.modelText == "first agent")
        #expect(field.modelSelection == ComposerSelection(range: 0..<5))
        #expect(other.composer.text(in: Self.target) == "second", "the switch wrote nothing into the other agent")
        window.close()
        await sessionOne.stop()
        await sessionOther.stop()
    }

    @MainActor final class Record {
        var writes: [String] = []
        var sent = 0
    }

    private func surface(
        _ session: AgentSession, state: AgentSurfaceState, draft: ComposerDraft, record: Record
    ) -> AgentSurfaceView {
        AgentSurfaceView(
            session: session, activity: AgentActivity(), onDraftChange: { record.writes.append($0) },
            onSent: { record.sent += 1 },
            attachments: ComposerAttachmentsInput(draft: draft, previews: nil, previewFile: { _, _ in nil }), state: state)
    }

    /// Switching a kept surface flushes the first agent's pending draft write to that agent in the same pass (not 150 ms
    /// later, never to the shown one), and showing a draft that sent before is no send.
    @Test func aSwitchFlushesThePendingWriteToItsAgentAndSendsNothing() async throws {
        let (one, other) = (AgentSurfaceState(), AgentSurfaceState())
        let (recordOne, recordOther) = (Record(), Record())
        let draftHost = DraftHost()
        let draftOne = ComposerModelTests.draft(hooks: draftHost.hooks)
        let draftOther = ComposerModelTests.draft(hooks: draftHost.hooks)
        await draftOther.send("earlier", attachments: []) // a draft that sent before it is shown
        let (sessionOne, sessionOther) = (await session("a"), await session("b"))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let hosting = NSHostingView(rootView: surface(sessionOne, state: one, draft: draftOne, record: recordOne))
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        #expect(await waitUntil { composer(in: window) != nil })
        let field = try #require(composer(in: window))
        recordOne.writes = []
        field.insertText("typed", replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(one.composer.text(in: .init(draft: draftOne, initialText: "", write: { _ in })) == "typed")

        // No suspension from the typing to the check: the debounce can't have run.
        hosting.rootView = surface(sessionOther, state: other, draft: draftOther, record: recordOther)
        hosting.layoutSubtreeIfNeeded()
        #expect(recordOne.writes == ["typed"])
        #expect(recordOther.writes.isEmpty)
        #expect(field.modelText == "")
        #expect(await staysFalse(for: .milliseconds(200)) { recordOne.sent + recordOther.sent != 0 || recordOne.writes.count != 1 })
        window.close()
        await sessionOne.stop()
        await sessionOther.stop()
    }

    /// #800: a draft's send runs the after-send step from the draft (`Hooks.didSend`), never also the shown composer's
    /// `onSent`: once per send, whether the agent shows or not.
    @Test func aShownDraftsSendRunsTheAfterSendStepOnce() async throws {
        let state = AgentSurfaceState()
        let record = Record()
        let draftHost = DraftHost()
        let draft = ComposerModelTests.draft(hooks: draftHost.hooks)
        let session = await session("a")
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let hosting = NSHostingView(rootView: surface(session, state: state, draft: draft, record: record))
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        #expect(await waitUntil { composer(in: window) != nil })
        await draft.send("go", attachments: [])
        #expect(draftHost.afterSends == [0])
        #expect(await staysFalse(for: .milliseconds(200)) { record.sent != 0 || draftHost.afterSends.count != 1 })
        window.close()
        await session.stop()
    }

    /// A surface whose host owns no state object keeps one itself: it still shows its transcript and composer
    /// (`surface(state:)` waits for both).
    @Test func aSurfaceWithoutAHandedStateKeepsItsOwn() async {
        let (window, session) = await surface(state: nil)
        #expect(coordinator(in: window)?.lastFollowRequest == 0)
        window.close()
        await session.stop()
    }
}
#endif
