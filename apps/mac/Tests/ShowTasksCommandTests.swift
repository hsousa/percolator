import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import Percolator_Dev

/// A Claude, a Codex, an unlisted provider's and an agentless session.
private enum TasksFixture {
    static let host = HostID(rawValue: "h")
    static let codex = ProviderID("codex")

    static func session(_ local: String, provider: ProviderID?, agents: Bool = true) -> Session {
        Session(
            id: SessionID(host: host, local: local), projectID: ProjectID(host: host, local: "p"), name: local, workspace: .root,
            status: .idle,
            agents: agents ? [Agent(id: AgentID(host: host, local: "a-\(local)"), conversationID: nil, previousConversationIDs: [], provider: provider)] : [],
            createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0))
    }

    static let claude = session("c", provider: nil)
    static let codexSession = session("x", provider: codex)
    static let unknown = session("u", provider: ProviderID("other"))
    static let empty = session("e", provider: nil, agents: false)
}

/// Session > Show Tasks (#865): enabled for a session whose tasks agent's provider has background tasks (or whose agent
/// isn't mirrored yet), the same rule as the toolbar's Add > Tasks (`DaemonStore.offersTasks`).
@MainActor @Suite(.timeLimit(.minutes(1))) struct ShowTasksCommandTests {
    private typealias F = TasksFixture

    private final class SnapshotLink: DaemonLink, Sendable {
        let welcome = Welcome(
            protocolVersion: ProtocolVersion.current, daemonVersion: "test", hostID: F.host,
            snapshot: Snapshot(
                projects: [Project(id: ProjectID(host: F.host, local: "p"), name: "demo", path: "/tmp/demo", isGitRepository: true)],
                sessions: [F.claude, F.codexSession, F.unknown, F.empty],
                providers: [
                    ProviderInfo(id: .claude, displayName: "Claude", available: true, backgroundTasks: true),
                    ProviderInfo(id: F.codex, displayName: "Codex", available: true, backgroundTasks: false),
                ]),
            seq: 0)
        let events = AsyncStream<SequencedEvent>.makeStream().stream
        func request(_ request: Request) async throws -> Response { .accepted }
        func close() async {}
    }

    private final class Connector: DaemonConnecting, Sendable {
        let link = SnapshotLink()
        func connect() async throws -> any DaemonLink { link }
    }

    func canOpenTasks(_ session: Session, in store: DaemonStore) -> Bool {
        let scene = SceneModel()
        scene.selectedSessionID = session.id
        return SceneActions(scene: scene, store: store).commandContext.canOpenTasks
    }

    @Test func followsTheTasksAgentsProvider() async {
        let store = DaemonStore(connector: Connector())
        store.start()
        _ = await HostScopeFixtures.eventually { if case .connected = store.connection { true } else { false } }
        #expect(canOpenTasks(F.claude, in: store))
        #expect(!canOpenTasks(F.codexSession, in: store), "Codex has no background tasks")
        #expect(!canOpenTasks(F.unknown, in: store), "a provider the host doesn't list has no tasks (toolbar too)")
        #expect(store.offersTasks(for: AgentID(host: F.host, local: "not-mirrored")), "an agent not mirrored yet keeps the entry")
        #expect(!canOpenTasks(F.empty, in: store), "no agent, no tasks")
        #expect(store.offersTasks(for: F.claude.agents[0].id))
        #expect(!store.offersTasks(for: F.codexSession.agents[0].id))
    }
}
