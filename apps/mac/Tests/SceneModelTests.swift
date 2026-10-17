import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import Percolator_Dev

@MainActor @Suite struct SceneModelTests {
    static let host = HostID(rawValue: "h")
    static let session = Session(
        id: SessionID(host: host, local: "s"), projectID: ProjectID(host: host, local: "p"), name: "main", workspace: .root, status: .idle,
        agents: [], createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0)
    )

    @Test func restoresWhatItEncoded() {
        let model = SceneModel()
        model.state.selectedSession = Self.session.id
        model.state.sidebarFilter = "x"
        let restored = SceneModel()
        restored.restore(from: model.encoded)
        #expect(restored.state == model.state)
    }

    @Test func aGarbledStoredStateLeavesTheModelAtItsDefaults() {
        let model = SceneModel()
        model.restore(from: "not json")
        #expect(model.state == ClientSceneState())
    }

    @Test func reconcilingDropsASelectionForASessionTheDaemonNoLongerHas() {
        let model = SceneModel()
        model.state.selectedSession = Self.session.id
        model.reconcile(with: [])
        #expect(model.state.selectedSession == nil)
    }
}
