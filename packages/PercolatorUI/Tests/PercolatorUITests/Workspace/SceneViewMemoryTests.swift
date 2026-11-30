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
        #expect(second.lastSecondary == nil && second.unseen.isEmpty && !second.showsTabs && second.errorMessage == nil)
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
}
