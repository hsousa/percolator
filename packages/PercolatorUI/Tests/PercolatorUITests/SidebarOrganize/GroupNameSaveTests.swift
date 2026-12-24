import Foundation
import PercolatorClient
import PercolatorProtocol
import Synchronization
import Testing
@testable import PercolatorUI

/// The group sheet's save (#509, both apps): a create moves its project in at that project's place, a rename sends the
/// trimmed name, a refusal throws.
@MainActor @Suite(.timeLimit(.minutes(1))) struct GroupNameSaveTests {
    nonisolated static let host = HostID(rawValue: "h")
    nonisolated static let a = ProjectID(host: host, local: "a")
    nonisolated static let b = ProjectID(host: host, local: "b")
    nonisolated static let work = GroupID(host: host, local: "work")

    /// A daemon with loose a, Work [b]; records each `sidebar.apply`, refuses one naming "Refused".
    final class SidebarLink: DaemonLink, Sendable {
        let welcome: Welcome
        let events: AsyncStream<SequencedEvent>
        private let continuation: AsyncStream<SequencedEvent>.Continuation
        private let sent = Mutex<[[SidebarOp]]>([])

        init() {
            let projects = [Project(id: GroupNameSaveTests.a, name: "a", path: "/a", isGitRepository: false),
                            Project(id: GroupNameSaveTests.b, name: "b", path: "/b", isGitRepository: false)]
            let layout = SidebarLayout(entries: [
                .project(GroupNameSaveTests.a), .group(SidebarGroup(id: GroupNameSaveTests.work, name: "Work", projectIDs: [GroupNameSaveTests.b])),
            ])
            welcome = Welcome(
                protocolVersion: ProtocolVersion.current, daemonVersion: "test", hostID: GroupNameSaveTests.host,
                snapshot: Snapshot(projects: projects, sessions: [], sidebar: layout), seq: 0)
            (events, continuation) = AsyncStream.makeStream(of: SequencedEvent.self)
        }

        var ops: [[SidebarOp]] { sent.withLock { $0 } }

        func request(_ request: Request) async throws -> Response {
            guard case .sidebarApply(let params) = request else { return .accepted }
            sent.withLock { $0.append(params.ops) }
            if params.ops.contains(where: { if case .renameGroup(_, let name) = $0 { name == "Refused" } else { false } }) {
                return .failure(ProtocolError(code: .invalidRequest, message: "no"))
            }
            return .sidebarLayout(.empty)
        }

        func close() async { continuation.finish() }
    }

    struct Connector: DaemonConnecting {
        let link: SidebarLink
        func connect() async throws -> any DaemonLink { link }
    }

    private func connected() async -> (DaemonStore, SidebarLink) {
        let link = SidebarLink()
        let store = DaemonStore(connector: Connector(link: link))
        store.start()
        #expect(await waitUntil { if case .connected = store.connection { true } else { false } })
        return (store, link)
    }

    @Test func aNewGroupWithAProjectTakesItsPlaceAndHoldsIt() async throws {
        let (store, link) = await connected()
        try await GroupNameRules.save(GroupNameRequest(mode: .create(project: Self.a)), name: "  Side ", store: store)
        let op = try #require(link.ops.first?.first)
        guard case .createGroup(_, let name, let index, let projects, _) = op else { Issue.record("\(op)"); return }
        #expect(name == "Side")
        #expect(index == 0)
        #expect(projects == [Self.a])
        await store.stop()
    }

    @Test func aRenameSendsTheTrimmedNameAndARefusalThrows() async throws {
        let (store, link) = await connected()
        try await GroupNameRules.save(GroupNameRequest(mode: .rename(Self.work, current: "Work")), name: " Jobs ", store: store)
        #expect(link.ops == [[.renameGroup(Self.work, name: "Jobs")]])
        await #expect(throws: ProtocolError.self) {
            try await GroupNameRules.save(GroupNameRequest(mode: .rename(Self.work, current: "Work")), name: "Refused", store: store)
        }
        await store.stop()
    }
}
