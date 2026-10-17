import Foundation
import PercolatorClient
import PercolatorProtocol
import Synchronization
import Testing
@testable import Percolator_Dev

final class FakeCenter: NotificationPosting, Sendable {
    private struct State {
        var posted: [NotificationContent] = []
        var removed: [SessionID] = []
        var authorizations = 0
    }

    private let state = Mutex(State())
    var posted: [NotificationContent] { state.withLock { $0.posted } }
    var removed: [SessionID] { state.withLock { $0.removed } }
    var authorizations: Int { state.withLock { $0.authorizations } }

    func requestAuthorization() async { state.withLock { $0.authorizations += 1 } }
    func post(_ content: NotificationContent) async { state.withLock { $0.posted.append(content) } }
    func removeDelivered(for session: SessionID) async { state.withLock { $0.removed.append(session) } }
}

@MainActor @Suite struct NotificationControllerTests {
    static let host = HostID(rawValue: "h")
    static let project = Project(id: ProjectID(host: host, local: "p"), name: "demo", path: "/", isGitRepository: false)
    static let id = SessionID(host: host, local: "s")

    static func session(status: SessionStatus = .idle, unread: Bool = false) -> [SessionID: Session] {
        [id: Session(
            id: id, projectID: project.id, name: "main", workspace: .root, status: status, agents: [],
            createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0), unread: unread
        )]
    }

    @MainActor final class Rig {
        let center = FakeCenter()
        var viewing: Set<SessionID> = []
        var marked: [SessionID] = []
        lazy var controller = NotificationController(
            center: center, projects: { [NotificationControllerTests.project] }, viewing: { [unowned self] in viewing },
            markSeen: { [unowned self] in marked.append($0) }
        )
    }

    @Test func nothingIsPostedForTheBaselineAndAWaitingTransitionPostsOnce() async {
        let rig = Rig()
        await rig.controller.sync(Self.session(status: .running))
        #expect(rig.center.posted.isEmpty)
        await rig.controller.sync(Self.session(status: .waiting))
        await rig.controller.sync(Self.session(status: .waiting))
        #expect(rig.center.posted.count == 1)
        #expect(rig.center.posted[0].sessionID == Self.id)
        #expect(rig.center.posted[0].title.contains("main"))
    }

    @Test func aSessionBeingViewedIsNotPostedAndItsUnreadIsClearedInstead() async {
        let rig = Rig()
        rig.viewing = [Self.id]
        await rig.controller.sync(Self.session(status: .running))
        await rig.controller.sync(Self.session(status: .idle, unread: true))
        #expect(rig.center.posted.isEmpty)
        #expect(rig.marked == [Self.id])
        #expect(rig.center.removed.contains(Self.id))
    }

    @Test func aFinishedTurnInTheBackgroundPostsAndKeepsUnread() async {
        let rig = Rig()
        await rig.controller.sync(Self.session(status: .running))
        await rig.controller.sync(Self.session(status: .idle, unread: true))
        #expect(rig.center.posted.count == 1)
        #expect(rig.marked.isEmpty)
    }

    @Test func startingToViewAnUnreadSessionClearsItAndItsDeliveredNotification() async {
        let rig = Rig()
        await rig.controller.sync(Self.session(status: .idle, unread: true))
        rig.viewing = [Self.id]
        await rig.controller.viewingChanged(Self.session(status: .idle, unread: true))
        #expect(rig.marked == [Self.id])
        #expect(rig.center.removed == [Self.id])
    }

    @Test func changesWhileDisconnectedAreBaselineNotNewsAfterReconnecting() async {
        let rig = Rig()
        await rig.controller.sync(Self.session(status: .running))
        rig.controller.resetBaseline()
        await rig.controller.sync(Self.session(status: .waiting, unread: true))
        #expect(rig.center.posted.isEmpty)
        await rig.controller.sync(Self.session(status: .stopped))
        #expect(rig.center.posted.count == 1)
    }

    @Test func contentForEachKindIsLocalizedAndNamesTheSession() {
        let id = Self.id
        let waiting = NotificationContent.make(from: SessionNotification(sessionID: id, kind: .waiting, sessionName: "main", projectName: "demo", detail: nil))
        let stopped = NotificationContent.make(from: SessionNotification(sessionID: id, kind: .stopped, sessionName: "main", projectName: "demo", detail: "boom"))
        #expect(waiting.title == "demo · main")
        #expect(!waiting.body.isEmpty)
        #expect(stopped.body == "boom")
    }
}
