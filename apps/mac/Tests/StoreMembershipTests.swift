import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import Percolator_Dev

/// `StoreMembership`: what makes a window run `SceneModel.projectsChanged` (#242).
@Suite(.timeLimit(.minutes(1))) @MainActor struct StoreMembershipTests {
    static let host = HostID(rawValue: "h")
    static let project = Project(id: ProjectID(host: host, local: "p"), name: "demo", path: "/r/demo", isGitRepository: true)
    static let other = Project(id: ProjectID(host: host, local: "q"), name: "other", path: "/r/other", isGitRepository: true)

    static func session(_ local: String, project: Project = project, status: SessionStatus = .idle, name: String = "main") -> Session {
        Session(
            id: SessionID(host: host, local: local), projectID: project.id, name: name, workspace: .root, status: status,
            agents: [], createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0)
        )
    }

    private func membership(
        _ projects: [Project], _ sessions: [Session], connection: DaemonStore.Connection = .connected(daemonVersion: "test")
    ) -> StoreMembership {
        StoreMembership(projects: projects, sessions: Set(sessions.map(\.id)), connection: connection)
    }

    @Test func aSessionChangingInPlaceIsNoChange() {
        let before = membership([Self.project], [Self.session("a"), Self.session("b")])
        let after = membership([Self.project], [Self.session("b", status: .running), Self.session("a", name: "renamed")])
        #expect(before == after)
    }

    @Test func aRemovedProjectOrSessionIsAChange() {
        let before = membership([Self.project, Self.other], [Self.session("a"), Self.session("b", project: Self.other)])
        #expect(before != membership([Self.project], [Self.session("a")]))
        #expect(before != membership([Self.project, Self.other], [Self.session("a")]))
    }

    @Test func anAddedProjectIsAChange() {
        #expect(membership([Self.project], []) != membership([Self.project, Self.other], []))
    }

    @Test func onlyAConnectedStoreActs() {
        #expect(membership([Self.project], []).isConnected)
        let reconnecting = membership([], [], connection: .connecting)
        #expect(!reconnecting.isConnected)
        #expect(reconnecting != membership([], []))
    }
}
