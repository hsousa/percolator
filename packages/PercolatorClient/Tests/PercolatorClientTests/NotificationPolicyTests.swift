import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

@Suite struct NotificationPolicyTests {
    static let host = HostID(rawValue: "h")
    static let project = Project(id: ProjectID(host: host, local: "p"), name: "demo", path: "/", isGitRepository: false)

    static func session(
        _ local: String = "s", name: String = "main", status: SessionStatus = .idle, unread: Bool = false, exit: AgentExit? = nil
    ) -> Session {
        Session(
            id: SessionID(host: host, local: local), projectID: project.id, name: name, workspace: .root, status: status,
            agents: [Agent(id: AgentID(host: host, local: "a-\(local)"), claudeSessionID: nil, previousClaudeSessionIDs: [], lastExit: exit)],
            createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0), unread: unread
        )
    }

    static func map(_ sessions: [Session]) -> [SessionID: Session] {
        Dictionary(uniqueKeysWithValues: sessions.map { ($0.id, $0) })
    }

    private func notify(_ before: [Session]?, _ after: [Session], viewing: Set<SessionID> = []) -> [SessionNotification] {
        NotificationPolicy.notifications(from: before.map(Self.map), to: Self.map(after), projects: [Self.project], viewing: viewing)
    }

    @Test func theFirstSnapshotNotifiesNothing() {
        #expect(notify(nil, [Self.session(status: .waiting)]).isEmpty)
    }

    @Test func aSessionThatStartsWaitingNotifiesOnce() {
        let before = [Self.session(status: .running)]
        let result = notify(before, [Self.session(status: .waiting)])
        #expect(result == [SessionNotification(sessionID: before[0].id, kind: .waiting, sessionName: "main", projectName: "demo", detail: nil)])
        // Already waiting before: no repeat.
        #expect(notify([Self.session(status: .waiting)], [Self.session(status: .waiting)]).isEmpty)
    }

    @Test func aTurnThatFinishesNotifiesWhenUnreadFlipsOn() {
        let result = notify([Self.session(status: .running)], [Self.session(status: .idle, unread: true)])
        #expect(result.map(\.kind) == [.finished])
        // Unread already set, or cleared again: nothing new.
        #expect(notify([Self.session(status: .idle, unread: true)], [Self.session(status: .idle, unread: true)]).isEmpty)
        #expect(notify([Self.session(status: .idle, unread: true)], [Self.session(status: .idle, unread: false)]).isEmpty)
    }

    @Test func aStopCarriesTheExitMessage() {
        let exit = AgentExit(reason: .crashed, message: "Claude exited with status 2", at: Date(timeIntervalSince1970: 0))
        let result = notify([Self.session(status: .running)], [Self.session(status: .stopped, exit: exit)])
        #expect(result.map(\.kind) == [.stopped])
        #expect(result.first?.detail == "Claude exited with status 2")
    }

    @Test func aSessionTheWindowIsShowingIsNeverNotified() {
        let before = [Self.session(status: .running)]
        let viewing: Set<SessionID> = [before[0].id]
        #expect(notify(before, [Self.session(status: .waiting)], viewing: viewing).isEmpty)
        #expect(notify(before, [Self.session(status: .idle, unread: true)], viewing: viewing).isEmpty)
    }

    @Test func newArchivedAndUnknownSessionsAreIgnored() {
        #expect(notify([Self.session("a")], [Self.session("a"), Self.session("b", status: .waiting)]).isEmpty) // appeared this snapshot
        #expect(notify([Self.session(status: .running)], [Self.session(status: .archived, unread: true)]).isEmpty)
        #expect(notify([Self.session(status: .running)], []).isEmpty)
    }

    @Test func severalNotificationsComeBackInAStableOrder() {
        let before = [Self.session("b", name: "beta", status: .running), Self.session("a", name: "alpha", status: .running)]
        let after = [Self.session("b", name: "beta", status: .waiting), Self.session("a", name: "alpha", status: .waiting)]
        #expect(notify(before, after).map(\.sessionName) == ["alpha", "beta"])
    }
}
