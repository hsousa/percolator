import Foundation
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import Testing
@testable import Percolator_Dev

/// The window's per-agent surface state objects (ADR 0016, #791): one per agent, dropped with it.
@MainActor @Suite(.timeLimit(.minutes(1))) struct SceneModelSurfaceStateTests {
    static let host = HostID(rawValue: "h")
    static let agent = AgentID(host: host, local: "a")
    static let other = AgentID(host: host, local: "b")
    static let project = Project(id: ProjectID(host: host, local: "p"), name: "demo", path: "/r/demo", isGitRepository: true)

    static func session(_ local: String, agents: [AgentID]) -> Session {
        Session(
            id: SessionID(host: host, local: local), projectID: project.id, name: local,
            workspace: .root, status: .idle,
            agents: agents.map { Agent(id: $0, conversationID: nil, previousConversationIDs: []) },
            createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0)
        )
    }

    @Test func anAgentGetsTheSameObjectOnEveryAsk() {
        let scene = SceneModel()
        let first = scene.surfaceState(for: Self.agent)
        #expect(scene.surfaceState(for: Self.agent) === first)
        // Still there when the host's projects change around it.
        scene.projectsChanged([Self.project], sessions: [Self.session("s", agents: [Self.agent])])
        #expect(scene.surfaceState(for: Self.agent) === first)
    }

    @Test func eachAgentHasItsOwn() {
        let scene = SceneModel()
        #expect(scene.surfaceState(for: Self.agent) !== scene.surfaceState(for: Self.other))
    }

    @Test func anotherWindowsIsSeparate() {
        let (scene, second) = (SceneModel(), SceneModel())
        #expect(scene.surfaceState(for: Self.agent) !== second.surfaceState(for: Self.agent))
    }

    @Test func itGoesWithItsAgentAndTheOthersStay() {
        let scene = SceneModel()
        let gone = scene.surfaceState(for: Self.agent)
        let kept = scene.surfaceState(for: Self.other)
        scene.projectsChanged([Self.project], sessions: [Self.session("s", agents: [Self.other])])
        #expect(scene.surfaceState(for: Self.other) === kept)
        #expect(scene.surfaceState(for: Self.agent) !== gone)
    }

    @Test func itGoesWithItsSession() {
        let scene = SceneModel()
        let gone = scene.surfaceState(for: Self.agent)
        let kept = scene.surfaceState(for: Self.other)
        scene.projectsChanged([Self.project], sessions: [Self.session("t", agents: [Self.other])])
        #expect(scene.surfaceState(for: Self.other) === kept)
        #expect(scene.surfaceState(for: Self.agent) !== gone)
    }

    @Test func aHostSwitchDropsThemAll() {
        let scene = SceneModel()
        let before = scene.surfaceState(for: Self.agent)
        scene.selectHost(.remote("studio"))
        #expect(scene.surfaceState(for: Self.agent) !== before)
    }

    /// Selecting the host already shown is no switch: nothing is dropped.
    @Test func selectingTheShownHostKeepsThem() {
        let scene = SceneModel()
        let before = scene.surfaceState(for: Self.agent)
        scene.selectHost(scene.selectedHost)
        #expect(scene.surfaceState(for: Self.agent) === before)
    }
}
