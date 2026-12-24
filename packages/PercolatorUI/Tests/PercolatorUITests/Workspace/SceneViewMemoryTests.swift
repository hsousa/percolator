import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// A window's view state kept outside the views (ADR 0016, #796): one `AgentSurfaceState` per agent, one
/// `WorkspaceViewState` per session, dropped with their agent, session or host.
@MainActor @Suite(.timeLimit(.minutes(1))) struct SceneViewMemoryTests {
    typealias W = WorkspacePresentationTests
    static let other = AgentID(host: W.host, local: "other")

    static func session(_ local: String, agents: [AgentID]) -> Session {
        let created = Date(timeIntervalSince1970: 0)
        return Session(
            id: SessionID(host: W.host, local: local), projectID: ProjectID(host: W.host, local: "p"), name: local,
            workspace: .root, status: .idle,
            agents: agents.map { Agent(id: $0, conversationID: nil, previousConversationIDs: []) },
            terminals: [], createdAt: created, lastActivityAt: created, layout: nil, git: nil)
    }

    @Test func anAgentKeepsItsOneStateAndAnotherAgentHasItsOwn() {
        let states = AgentSurfaceStates()
        let core = states.state(for: W.core)
        let target = ComposerModel.Target(draft: nil, initialText: "", write: { _ in })
        core.composer.restore(ComposerInsertion(text: "typed in core"), in: target)
        #expect(states.state(for: W.core) === core)
        #expect(core.composer.text(in: target) == "typed in core")
        let other = states.state(for: Self.other)
        #expect(other !== core)
        #expect(other.composer.text(in: target).isEmpty)
    }

    @Test func retainingDropsOnlyTheAgentsThatAreGone() {
        let states = AgentSurfaceStates()
        let core = states.state(for: W.core)
        let other = states.state(for: Self.other)
        states.retain(agents: [W.core])
        #expect(states.state(for: W.core) === core)
        #expect(states.state(for: Self.other) !== other)
        states.removeAll()
        #expect(states.state(for: W.core) !== core)
    }

    @Test func aSessionKeepsItsWorkspaceStateAndAnotherSessionStartsFresh() {
        let memory = SceneViewMemory()
        let first = memory.workspace(for: SessionID(host: W.host, local: "a"))
        first.lastSecondary = .bottom
        first.unseen = [.diff]
        #expect(memory.workspace(for: SessionID(host: W.host, local: "a")) === first)
        let second = memory.workspace(for: SessionID(host: W.host, local: "b"))
        #expect(second !== first)
        #expect(second.lastSecondary == nil && second.unseen.isEmpty && second.errorMessage == nil)
    }

    @Test func aGoneSessionOrAgentDropsItsStateTheRestStays() {
        let memory = SceneViewMemory()
        memory.show(host: .local)
        let a = Self.session("a", agents: [W.core, W.second])
        let b = Self.session("b", agents: [Self.other])
        let workspaceA = memory.workspace(for: a.id)
        let workspaceB = memory.workspace(for: b.id)
        let core = memory.surfaces.state(for: W.core)
        let second = memory.surfaces.state(for: W.second)
        let other = memory.surfaces.state(for: Self.other)

        // `second` closed, session b gone.
        memory.retain(sessions: [Self.session("a", agents: [W.core])])
        #expect(memory.workspace(for: a.id) === workspaceA)
        #expect(memory.surfaces.state(for: W.core) === core)
        #expect(memory.workspace(for: b.id) !== workspaceB)
        #expect(memory.surfaces.state(for: W.second) !== second)
        #expect(memory.surfaces.state(for: Self.other) !== other)
    }

    /// ADR 0056: a closed agent can come back, with what the window kept of it.
    @Test func aClosedAgentKeepsItsState() {
        let memory = SceneViewMemory()
        memory.show(host: .local)
        let state = memory.surfaces.state(for: W.second), tasks = memory.tasks(for: W.second)
        var session = Self.session("a", agents: [W.core, W.second])
        session.closedAgents = [session.agents.removeLast()]
        memory.retain(sessions: [session])
        #expect(memory.surfaces.state(for: W.second) === state)
        #expect(memory.tasks(for: W.second) === tasks)
    }

    /// #926: an agent's Tasks tab state (selection, cleared rows) is the window's, kept across tab switches and dropped
    /// with its agent or host.
    @Test func anAgentKeepsItsTasksStateUntilItOrItsHostIsGone() {
        let memory = SceneViewMemory()
        memory.show(host: .local)
        let core = memory.tasks(for: W.core)
        let other = memory.tasks(for: Self.other)
        #expect(memory.tasks(for: W.core) === core)
        #expect(other !== core)

        memory.retain(sessions: [Self.session("a", agents: [W.core])])
        #expect(memory.tasks(for: W.core) === core)
        #expect(memory.tasks(for: Self.other) !== other)

        memory.show(host: HostRef(rawValue: "remote:abc")!)
        #expect(memory.tasks(for: W.core) !== core)
    }

    /// A restored selection draws before the shell reports its host: the first host shown keeps what that pass made.
    @Test func theFirstHostShownKeepsWhatWasMadeBeforeIt() {
        let memory = SceneViewMemory()
        let session = SessionID(host: W.host, local: "a")
        let workspace = memory.workspace(for: session)
        let core = memory.surfaces.state(for: W.core)
        memory.show(host: .local)
        #expect(memory.workspace(for: session) === workspace)
        #expect(memory.surfaces.state(for: W.core) === core)
        // No host (the last one removed) then one: nothing of the old one's can be shown, nothing to keep either way.
        memory.show(host: nil)
        #expect(memory.workspace(for: session) !== workspace)
    }

    @Test func anotherHostDropsEverythingTheSameHostNothing() {
        let memory = SceneViewMemory()
        let session = SessionID(host: W.host, local: "a")
        memory.show(host: .local)
        let workspace = memory.workspace(for: session)
        let core = memory.surfaces.state(for: W.core)
        memory.show(host: .local)
        #expect(memory.workspace(for: session) === workspace)
        #expect(memory.surfaces.state(for: W.core) === core)

        memory.show(host: HostRef(rawValue: "remote:abc")!)
        #expect(memory.workspace(for: session) !== workspace)
        #expect(memory.surfaces.state(for: W.core) !== core)
    }

    /// #441: a session's diff review (Viewed, collapse, scope, Wrap Lines) is the window's, kept while another session
    /// shows and dropped with its session or host.
    @Test func aSessionsDiffReviewStaysUntilItOrItsHostIsGone() {
        let memory = SceneViewMemory()
        memory.show(host: .local)
        let a = Self.session("a", agents: [W.core])
        let b = Self.session("b", agents: [Self.other])
        var review = DiffReviewState(layout: .compact)
        review.scope = .uncommitted
        memory.workspace(for: a.id).diffReview = review
        #expect(memory.workspace(for: b.id).diffReview == nil)
        #expect(memory.workspace(for: a.id).diffReview == review)

        memory.retain(sessions: [b])
        #expect(memory.workspace(for: a.id).diffReview == nil)

        memory.workspace(for: b.id).diffReview = review
        memory.show(host: HostRef(rawValue: "remote:abc")!)
        #expect(memory.workspace(for: b.id).diffReview == nil)
    }

    // MARK: Active editor (#1173)

    private static func document() -> EditorDocument {
        let key = FilePreviewKey(session: SessionID(host: W.host, local: "a"), path: "a.txt")
        return EditorDocument(session: EditorSession(key: key, source: { FakeEditorSource(text: "x") }), language: nil)
    }

    private static func editor(_ document: EditorDocument, session: String = "a", tab: String = "t") -> SceneViewMemory.ActiveEditor {
        SceneViewMemory.ActiveEditor(
            tab: PreviewTabID(host: W.host, local: tab), session: SessionID(host: W.host, local: session), document: document, name: "a.txt")
    }

    @MainActor private final class Host: EditorTextHost {
        func apply(_ ops: [TextOp], selection: EditorSelection) {}
        func select(_ selection: EditorSelection) {}
        func highlightsChanged() {}
        func highlightsReset() {}
        func scroll(toTop location: Int) {}
    }

    /// Go to Line acts on the editor focused last whose view is attached, only while its session is the one shown.
    @Test func theActiveEditorIsTheLastFocusedShownInItsSessionOnly() {
        let memory = SceneViewMemory()
        let first = Self.document(), second = Self.document()
        let host = Host()
        first.host = host
        second.host = host
        let a = SessionID(host: W.host, local: "a")
        #expect(memory.activeEditor(in: a) == nil)
        memory.activate(Self.editor(first))
        memory.activate(Self.editor(second, tab: "u"))
        #expect(memory.activeEditor(in: a)?.document === second)
        #expect(memory.activeEditor(in: SessionID(host: W.host, local: "b")) == nil)
        #expect(memory.activeEditor(in: nil) == nil)
        // Its view detached (rendered Markdown, Source off): the one before it, still shown, is the target.
        second.host = nil
        #expect(memory.activeEditor(in: a)?.document === first)
        second.host = host
        memory.activate(Self.editor(first))
        #expect(memory.activeEditor(in: a)?.document === first, "focusing again moves it to the front")
        first.close()
        second.close()
    }

    /// A view going away drops only its own document and the one focused before it takes over; another host drops all.
    @Test func deactivatingFallsBackToTheEditorFocusedBefore() {
        let memory = SceneViewMemory()
        memory.show(host: .local)
        let shown = Self.document(), gone = Self.document()
        let host = Host()
        shown.host = host
        gone.host = host
        let a = SessionID(host: W.host, local: "a")
        memory.activate(Self.editor(shown))
        memory.activate(Self.editor(gone, tab: "u"))
        memory.deactivate(gone)
        #expect(memory.activeEditor(in: a)?.document === shown)
        memory.deactivate(shown)
        #expect(memory.activeEditor(in: a) == nil)
        memory.activate(Self.editor(shown))
        memory.show(host: HostRef(rawValue: "remote:abc")!)
        #expect(memory.activeEditor(in: a) == nil)
        shown.close()
        gone.close()
    }

    // MARK: Agent ranges (#1227)

    static let text = PreviewTabID(host: W.host, local: "p1")
    static let picture = PreviewTabID(host: W.host, local: "p2")

    /// Session "a" with a text and an image preview tab (`tabs` lists which are still open).
    static func previewSession(tabs: [PreviewTabID] = [text, picture]) -> Session {
        let created = Date(timeIntervalSince1970: 0)
        let all = [PreviewTab(id: text, path: "a.txt"), PreviewTab(id: picture, path: "logo.png")]
        return Session(
            id: SessionID(host: W.host, local: "a"), projectID: ProjectID(host: W.host, local: "p"), name: "a",
            workspace: .root, status: .idle, agents: [], createdAt: created, lastActivityAt: created,
            layout: SessionLayout(main: tabs.map { .preview($0) }), previewTabs: all.filter { tabs.contains($0.id) })
    }

    private static func reveal(_ range: EditorLineRange?, surface: Surface = .preview(text)) -> LayoutRevealParams {
        LayoutRevealParams(sessionID: SessionID(host: W.host, local: "a"), surface: surface, selection: range)
    }

    private static func opened(_ text: String = "one\ntwo\nthree\n") async -> EditorDocument {
        let key = FilePreviewKey(session: SessionID(host: W.host, local: "a"), path: "a.txt")
        let session = EditorSession(key: key, source: { FakeEditorSource(text: text) })
        session.start()
        #expect(await waitUntil { session.phase == .open })
        return EditorDocument(session: session, language: nil)
    }

    @Test func aShownEditorSelectsTheRange() async {
        let memory = SceneViewMemory()
        let document = await Self.opened()
        memory.setEditor(document, for: Self.text)
        memory.revealSelection(of: Self.reveal(EditorLineRange(line: 2)), in: Self.previewSession())
        #expect(document.selection == EditorSelection(location: 4, length: 3))
        document.close()
    }

    @Test func anEditorRegisteredLaterTakesTheRangeOnce() async {
        let memory = SceneViewMemory()
        memory.revealSelection(of: Self.reveal(EditorLineRange(line: 3)), in: Self.previewSession())
        let document = await Self.opened()
        memory.setEditor(document, for: Self.text)
        #expect(document.selection == EditorSelection(location: 8, length: 5))
        // Taken once: a later editor for the tab keeps its own place.
        let later = await Self.opened()
        memory.setEditor(later, for: Self.text)
        #expect(later.selection == EditorSelection(location: 0))
        document.close()
        later.close()
    }

    /// The tab's editor went (off screen): the range waits for the next one, never reaches the gone one.
    @Test func aRemovedEditorLeavesTheRangeForTheNextOne() async {
        let memory = SceneViewMemory()
        let gone = await Self.opened(), newer = await Self.opened()
        memory.setEditor(gone, for: Self.text)
        memory.setEditor(newer, for: Self.text)
        // The old view leaving keeps the newer one registered.
        memory.removeEditor(gone, for: Self.text)
        memory.revealSelection(of: Self.reveal(EditorLineRange(line: 2)), in: Self.previewSession())
        #expect(newer.selection == EditorSelection(location: 4, length: 3))
        #expect(gone.selection == EditorSelection(location: 0))
        memory.removeEditor(newer, for: Self.text)
        memory.revealSelection(of: Self.reveal(EditorLineRange(line: 3)), in: Self.previewSession())
        #expect(newer.selection == EditorSelection(location: 4, length: 3))
        let next = await Self.opened()
        memory.setEditor(next, for: Self.text)
        #expect(next.selection == EditorSelection(location: 8, length: 5))
        gone.close()
        newer.close()
        next.close()
    }

    /// An image tab never gets an editor: the range isn't held for a later one under that id.
    @Test func aRangeForAPictureIsNotHeld() async {
        let memory = SceneViewMemory()
        memory.revealSelection(of: Self.reveal(EditorLineRange(line: 2), surface: .preview(Self.picture)), in: Self.previewSession())
        let document = await Self.opened()
        memory.setEditor(document, for: Self.picture)
        #expect(document.selection == EditorSelection(location: 0))
        document.close()
    }

    @Test func aRevealWithoutARangeOrOfAnotherSurfaceLeavesTheEditor() async {
        let memory = SceneViewMemory()
        let document = await Self.opened()
        memory.setEditor(document, for: Self.text)
        memory.revealSelection(of: Self.reveal(nil), in: Self.previewSession())
        memory.revealSelection(of: Self.reveal(EditorLineRange(line: 2), surface: .diff), in: Self.previewSession())
        #expect(document.selection == EditorSelection(location: 0))
        document.close()
    }

    /// A parked range goes with its host (another daemon's ids) and with its tab (closed before its editor came up).
    @Test func aParkedRangeDropsWithTheHostOrTheTab() async {
        let memory = SceneViewMemory()
        memory.show(host: .local)
        memory.revealSelection(of: Self.reveal(EditorLineRange(line: 2)), in: Self.previewSession())
        memory.show(host: HostRef(rawValue: "remote:abc")!)
        let afterHost = await Self.opened()
        memory.setEditor(afterHost, for: Self.text)
        #expect(afterHost.selection == EditorSelection(location: 0))
        memory.removeEditor(afterHost, for: Self.text)

        memory.revealSelection(of: Self.reveal(EditorLineRange(line: 2)), in: Self.previewSession())
        // Still open: kept.
        memory.retain(sessions: [Self.previewSession()])
        memory.retain(sessions: [Self.previewSession(tabs: [Self.picture])])
        let afterClose = await Self.opened()
        memory.setEditor(afterClose, for: Self.text)
        #expect(afterClose.selection == EditorSelection(location: 0))
        afterHost.close()
        afterClose.close()
    }

    /// A new host's tab may register its editor before the shell reports the host: the switch keeps it.
    @Test func anEditorRegisteredBeforeAHostSwitchStays() async {
        let memory = SceneViewMemory()
        memory.show(host: .local)
        let document = await Self.opened()
        memory.setEditor(document, for: Self.text)
        memory.show(host: HostRef(rawValue: "remote:abc")!)
        memory.revealSelection(of: Self.reveal(EditorLineRange(line: 2)), in: Self.previewSession())
        #expect(document.selection == EditorSelection(location: 4, length: 3))
        document.close()
    }

    /// A kept range survives a retain listing its tab.
    @Test func aParkedRangeForAnOpenTabSurvivesRetain() async {
        let memory = SceneViewMemory()
        memory.revealSelection(of: Self.reveal(EditorLineRange(line: 2)), in: Self.previewSession())
        memory.retain(sessions: [Self.previewSession()])
        let document = await Self.opened()
        memory.setEditor(document, for: Self.text)
        #expect(document.selection == EditorSelection(location: 4, length: 3))
        document.close()
    }
}
