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

    /// A queued message's taken text lands in the composer of the surface that was handed the state.
    @Test func anInsertionOnTheHandedStateLandsInTheComposer() async {
        let state = AgentSurfaceState()
        let (window, session) = await surface(state: state)
        #expect(composer(in: window)?.string == "")
        state.insert(taking: QueueTaken(text: "taken back"))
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
        other.insert(taking: QueueTaken(text: "elsewhere"))
        #expect(await staysFalse(for: .milliseconds(200)) {
            coordinator(in: window)?.lastFollowRequest != 0 || coordinator(in: window)?.lastJumpRequest != 0
                || composer(in: window)?.string != ""
        })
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
