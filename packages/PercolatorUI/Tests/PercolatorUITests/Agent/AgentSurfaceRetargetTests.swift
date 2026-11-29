#if os(macOS)
import AppKit
import PercolatorClient
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

/// ADR 0016, #794: one surface kept across agents (no `.id`) decides what is per agent for the agent it shows: the
/// queued message's Edit (from that agent's composer) and the focus restore.
@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct AgentSurfaceRetargetTests {
    static let target = AgentSurfaceStateHostTests.target

    private func session(_ local: String) async -> AgentSession {
        let source = IncrementalTranscriptTests.Source([.user(UserMessage(id: "u", text: "go", parentToolUseID: nil))])
        let agent = AgentID(host: HostID(rawValue: "h"), local: local)
        let session = AgentSession(agent: agent, source: { source }, flushInterval: .zero)
        session.start()
        #expect(await waitUntil { session.phase == .live && !session.conversation.items.isEmpty })
        return session
    }

    private func coordinator(in window: NSWindow) -> TranscriptTableCoordinator? {
        window.contentView.flatMap { TranscriptRenderTests.Probe.find(TranscriptTableView.self, in: $0) }?.coordinator
    }

    private func composer(in window: NSWindow) -> ComposerNSTextView? {
        window.contentView.flatMap { TranscriptRenderTests.Probe.find(ComposerNSTextView.self, in: $0) }
    }

    private func window(_ hosting: NSHostingView<AgentSurfaceView>) -> TestWindow {
        let window = TestWindow(width: 600, height: 400)
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        return window
    }

    /// The model's own writes keep its emptiness, so a surface shown an agent knows it in the first pass, before any
    /// composer reported it.
    @Test func aModelKnowsWhetherItsTextIsEmpty() {
        let model = ComposerModel()
        #expect(model.isEmpty)
        model.setText("typed", in: Self.target)
        #expect(!model.isEmpty)
        model.setText("  ", in: Self.target)
        #expect(model.isEmpty, "whitespace only is empty (`ComposerState.isEmpty`)")
        model.restore(ComposerInsertion(text: "taken", attachments: []), in: Self.target)
        #expect(!model.isEmpty)
        model.replaceText(in: Self.target) { "" }
        #expect(model.isEmpty)
    }

    /// A queued message's Edit follows the shown agent's composer in the first pass after a switch: never the previous
    /// agent's emptiness.
    @Test func queueEditFollowsTheShownAgentsComposerInTheFirstPass() async throws {
        let (one, other) = (AgentSurfaceState(), AgentSurfaceState())
        other.composer.setText("the other agent's text", in: Self.target)
        let (sessionOne, sessionOther) = (await session("a"), await session("b"))
        let hosting = NSHostingView(rootView: AgentSurfaceView(session: sessionOne, activity: AgentActivity(), state: one))
        let window = window(hosting)
        #expect(await waitUntil { coordinator(in: window)?.messageActionContext.queue?.canEdit == true })

        hosting.rootView = AgentSurfaceView(session: sessionOther, activity: AgentActivity(), state: other)
        hosting.layoutSubtreeIfNeeded()
        let queue = try #require(coordinator(in: window)?.messageActionContext.queue)
        #expect(!queue.canEdit, "the other agent's composer holds text")

        hosting.rootView = AgentSurfaceView(session: sessionOne, activity: AgentActivity(), state: one)
        hosting.layoutSubtreeIfNeeded()
        #expect(coordinator(in: window)?.messageActionContext.queue?.canEdit == true)
        window.close()
        await sessionOne.stop()
        await sessionOther.stop()
    }

    /// The host's text that never went through the model (a stored draft, the initial text) is reported by the composer
    /// showing it, to that agent's model.
    @Test func theComposerReportsTheShownAgentsStoredText() async {
        let (one, other) = (AgentSurfaceState(), AgentSurfaceState())
        let (sessionOne, sessionOther) = (await session("a"), await session("b"))
        let hosting = NSHostingView(rootView: AgentSurfaceView(session: sessionOne, activity: AgentActivity(), state: one))
        let window = window(hosting)
        #expect(await waitUntil { composer(in: window) != nil })
        hosting.rootView = AgentSurfaceView(session: sessionOther, activity: AgentActivity(), draft: "stored", state: other)
        hosting.layoutSubtreeIfNeeded()
        #expect(await waitUntil { !other.composer.isEmpty })
        #expect(one.composer.isEmpty, "never told the other agent's text")
        window.close()
        await sessionOne.stop()
        await sessionOther.stop()
    }

    /// #1100: the surface hands the session's queue status to its running Bash call's row.
    @Test func theRunningCallShowsTheSurfacesSlot() async {
        let source = IncrementalTranscriptTests.Source([
            .user(UserMessage(id: "u", text: "go", parentToolUseID: nil)),
            TranscriptBuilderTests.assistant("m", [TurnActivityTests.use("t", "Bash")]),
        ])
        let session = AgentSession(agent: AgentID(host: HostID(rawValue: "h"), local: "a"), source: { source }, flushInterval: .zero)
        session.start()
        #expect(await waitUntil { session.phase == .live && session.conversation.items.count == 2 })
        let hosting = NSHostingView(rootView: AgentSurfaceView(
            session: session, activity: TurnActivityTests.running, slot: { ToolJobInsertionTests.waitingSlot },
            state: AgentSurfaceState()))
        let window = window(hosting)
        func note() -> String? {
            coordinator(in: window)?.core.rows.lazy.compactMap { if case .tool(let tool) = $0 { tool.job?.status } else { nil } }.first
        }
        #expect(await waitUntil { note() == "Queued \u{B7} 1st" })
        #expect(coordinator(in: window)?.core.rows.contains { $0.id == TurnActivity.rowID } == false)
        window.close()
        await session.stop()
    }

    @MainActor final class Gains { var count = 0 }

    private func emptySession(_ local: String) async -> AgentSession {
        let source = IncrementalTranscriptTests.Source([])
        let session = AgentSession(agent: AgentID(host: HostID(rawValue: "h"), local: local), source: { source }, flushInterval: .zero)
        session.start()
        #expect(await waitUntil { session.phase == .live })
        return session
    }

    /// A fresh agent's empty state invites its first prompt when it appears in a shown surface, never because a kept
    /// surface was handed an agent that was already empty: that would take the window's focus (`onFocusGained`).
    @Test func aSwitchToAnEmptyAgentTakesNoFocus() async throws {
        let (one, other) = (AgentSurfaceState(), AgentSurfaceState())
        let gains = Gains()
        let (sessionOne, sessionEmpty) = (await session("a"), await emptySession("b"))
        func view(_ session: AgentSession, _ state: AgentSurfaceState) -> AgentSurfaceView {
            AgentSurfaceView(session: session, activity: AgentActivity(), onFocusGained: { gains.count += 1 }, state: state)
        }
        let hosting = NSHostingView(rootView: view(sessionOne, one))
        let window = window(hosting)
        window.showKey()
        #expect(await waitUntil { composer(in: window) != nil })
        let field = try #require(composer(in: window))
        window.makeFirstResponder(nil)
        gains.count = 0
        hosting.rootView = view(sessionEmpty, other)
        #expect(await staysFalse(for: .milliseconds(300)) { window.firstResponder === field || gains.count != 0 })
        window.close()
        await sessionOne.stop()
        await sessionEmpty.stop()
    }

    private func menuAnchor(in window: NSWindow) -> SettingsMenuPresenter.Anchor? {
        window.contentView.flatMap { TranscriptRenderTests.Probe.find(SettingsMenuPresenter.Anchor.self, in: $0) }
    }

    private func statusInput(_ agent: AgentID) -> StatusBarModel.Input {
        StatusBarModel.Input(
            agent: Agent(id: agent, conversationID: nil, previousConversationIDs: [], settings: nil, effective: nil, context: nil),
            projectDefaults: nil, catalog: StatusBarModelTests.catalog, usage: nil, accountName: "Personal", limitActive: false)
    }

    /// The toolbar's settings menu hangs off an AppKit anchor view: kept across agents (ADR 0016), not made again per
    /// switch (the insert, key-view loop and sizing a per-agent `.id` cost, #794's perf run).
    @Test func theStatusBarsMenusAreKeptAcrossAgents() async throws {
        let (one, other) = (AgentSurfaceState(), AgentSurfaceState())
        let (sessionOne, sessionOther) = (await session("a"), await session("b"))
        func view(_ session: AgentSession, _ state: AgentSurfaceState) -> AgentSurfaceView {
            AgentSurfaceView(
                session: session, activity: AgentActivity(), statusBar: statusInput(session.agentID), onPick: { _ in }, state: state)
        }
        let hosting = NSHostingView(rootView: view(sessionOne, one))
        let window = window(hosting)
        #expect(await waitUntil { menuAnchor(in: window) != nil })
        let menu = try #require(menuAnchor(in: window))
        hosting.rootView = view(sessionOther, other)
        hosting.layoutSubtreeIfNeeded()
        #expect(menuAnchor(in: window) === menu, "kept, not rebuilt")
        window.close()
        await sessionOne.stop()
        await sessionOther.stop()
    }

    /// The focus restore runs for each agent shown: a switch to an agent whose composer had focus focuses the kept field,
    /// one to an agent whose focus was elsewhere leaves it.
    @Test func theFocusRestoreFollowsEachAgentShown() async throws {
        let (one, other) = (AgentSurfaceState(), AgentSurfaceState())
        let (sessionOne, sessionOther) = (await session("a"), await session("b"))
        let hosting = NSHostingView(rootView: AgentSurfaceView(session: sessionOne, activity: AgentActivity(), wantsFocus: false, state: one))
        let window = window(hosting)
        window.showKey()
        #expect(await waitUntil { composer(in: window) != nil })
        let field = try #require(composer(in: window))
        // The window's own initial first responder is not the restore under test.
        window.makeFirstResponder(nil)
        #expect(await staysFalse(for: .milliseconds(200)) { window.firstResponder === field })

        hosting.rootView = AgentSurfaceView(session: sessionOther, activity: AgentActivity(), wantsFocus: true, state: other)
        #expect(await waitUntil { window.firstResponder === field })
        #expect(composer(in: window) === field, "kept, not rebuilt")

        hosting.rootView = AgentSurfaceView(session: sessionOne, activity: AgentActivity(), wantsFocus: false, state: one)
        #expect(await waitUntil { window.firstResponder !== field })
        window.close()
        await sessionOne.stop()
        await sessionOther.stop()
    }
}
#endif
