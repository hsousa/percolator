import Foundation
import PercolatorClient
import PercolatorProtocol
import Synchronization
import Testing
@testable import PercolatorUI

/// Home: a; Work: G[b], c; Play: empty.
enum SpaceFixtures {
    static let host = HostID(rawValue: "h")
    static let a = ProjectID(host: host, local: "a"), b = ProjectID(host: host, local: "b"), c = ProjectID(host: host, local: "c")
    static let home = SpaceID(host: host, local: "home"), work = SpaceID(host: host, local: "work"), play = SpaceID(host: host, local: "play")
    static let group = GroupID(host: host, local: "g")
    static let session = SessionID(host: host, local: "s")

    static func space(_ id: SpaceID, _ name: String, color: SpaceColor = .gray) -> SidebarSpace { SidebarSpace(id: id, name: name, color: color) }

    static let layout = SidebarLayout(
        entries: [.project(a), .group(SidebarGroup(id: group, name: "G", projectIDs: [b], space: work)), .project(c)],
        spaces: [space(home, "Home"), space(work, "Work"), space(play, "Play")], projectSpaces: [a: home, c: work])

    static let projects = [a, b, c].map { Project(id: $0, name: $0.local, path: "/\($0.local)", isGitRepository: false) }

    static func session(_ local: String, in project: ProjectID, status: SessionStatus = .idle, busy: Bool = false) -> Session {
        let agent = Agent(id: AgentID(host: host, local: local), conversationID: nil, previousConversationIDs: [], turn: busy ? .running : nil)
        return Session(
            id: SessionID(host: host, local: local), projectID: project, name: local, workspace: .root, status: status, agents: [agent],
            createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0))
    }

    /// Answers `sidebar.apply` and `project.remove` with `answer` (nil: accepted) and records both. `push` sends an event.
    final class Link: DaemonLink, Sendable {
        let welcome: Welcome
        let events: AsyncStream<SequencedEvent>
        private let continuation: AsyncStream<SequencedEvent>.Continuation
        private let sent = Mutex<[Request]>([])
        private let answer: @Sendable (Request) async -> Response?

        init(layout: SidebarLayout, sessions: [Session], answer: @escaping @Sendable (Request) async -> Response?) {
            welcome = Welcome(
                protocolVersion: ProtocolVersion.current, daemonVersion: "test", hostID: SpaceFixtures.host,
                snapshot: Snapshot(projects: SpaceFixtures.projects, sessions: sessions, sidebar: layout), seq: 0)
            (events, continuation) = AsyncStream.makeStream(of: SequencedEvent.self)
            self.answer = answer
        }

        var ops: [[SidebarOp]] { sent.withLock { $0 }.compactMap { if case .sidebarApply(let params) = $0 { params.ops } else { nil } } }
        var removals: [ProjectRemoveParams] { sent.withLock { $0 }.compactMap { if case .projectRemove(let params) = $0 { params } else { nil } } }

        func push(_ layout: SidebarLayout) { continuation.yield(SequencedEvent(seq: 1, event: .sidebar(layout))) }

        func request(_ request: Request) async throws -> Response {
            switch request {
            case .sidebarApply:
                sent.withLock { $0.append(request) }
                return await answer(request) ?? .sidebarLayout(.empty)
            case .projectRemove(let params):
                sent.withLock { $0.append(request) }
                return await answer(request) ?? .projectRemoved(ProjectRemoval(projectID: params.projectID, keptWorktrees: []))
            default:
                return .accepted
            }
        }

        func close() async { continuation.finish() }
    }

    struct Connector: DaemonConnecting {
        let link: Link
        func connect() async throws -> any DaemonLink { link }
    }

    @MainActor static func connected(
        layout: SidebarLayout = layout, sessions: [Session] = [], answer: @escaping @Sendable (Request) async -> Response? = { _ in nil }
    ) async -> (DaemonStore, Link) {
        let link = Link(layout: layout, sessions: sessions, answer: answer)
        let store = DaemonStore(connector: Connector(link: link))
        store.start()
        #expect(await waitUntil { if case .connected = store.connection { true } else { false } })
        return (store, link)
    }

    static func refusal(_ code: ProtocolError.Code) -> Response { .failure(ProtocolError(code: code, message: "refused")) }
}
