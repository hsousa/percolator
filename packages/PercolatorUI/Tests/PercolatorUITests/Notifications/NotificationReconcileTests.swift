import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// #438: which delivered notifications a connect finds stale. Only requests (live), never informational ones.
@MainActor @Suite(.timeLimit(.minutes(1))) struct NotificationReconcileTests {
    static let host = HostID(rawValue: "h")
    static let studio = HostRef.remote("h-studio")
    static let project = ProjectID(host: host, local: "p")
    static let now = Date(timeIntervalSince1970: 10_000)

    static func session(_ local: String, pending: PendingRequestSummary? = nil) -> Session {
        var agent = Agent(id: AgentID(host: host, local: "a-\(local)"), conversationID: nil, previousConversationIDs: [])
        agent.pendingRequest = pending
        return Session(
            id: SessionID(host: host, local: local), projectID: project, name: local, workspace: .root,
            status: pending == nil ? .idle : .waiting, agents: [agent],
            createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0))
    }

    static func sessions(_ list: Session...) -> [SessionID: Session] {
        Dictionary(uniqueKeysWithValues: list.map { ($0.id, $0) })
    }

    static func delivered(
        _ session: String, live: String?, request: String? = nil, host: HostRef = studio, age: TimeInterval = 5,
        suffix: String = ""
    ) -> DeliveredNotification {
        let id = SessionID(host: Self.host, local: session)
        var info = ["host": host.rawValue, "session": id.description]
        if let live { info["live"] = live }
        if let request { info["request"] = request; info["agent"] = "h:a-\(session)" }
        return DeliveredNotification(
            identifier: NotificationContent.identifier(host: host, session: id) + suffix, userInfo: info,
            date: now.addingTimeInterval(-age))
    }

    private func stale(_ delivered: [DeliveredNotification], _ sessions: [SessionID: Session]) -> [String] {
        NotificationReconcile.stale(delivered: delivered, host: Self.studio, sessions: sessions, now: Self.now)
    }

    @Test func anApprovalStillPendingStaysAndAnAnsweredOneGoes() {
        let pending = PendingRequestSummary(requestID: "r1", kind: .approval, tool: "Bash")
        let delivered = [Self.delivered("a", live: "approval", request: "r1"), Self.delivered("b", live: "approval", request: "r2")]
        let current = Self.sessions(Self.session("a", pending: pending), Self.session("b"))
        #expect(stale(delivered, current) == [delivered[1].identifier])
    }

    @Test func aQuestionAnsweredOrReplacedByAnotherRequestGoes() {
        let other = PendingRequestSummary(requestID: "q2", kind: .question, tool: "AskUserQuestion")
        let delivered = [Self.delivered("a", live: "question", request: "q1")]
        #expect(stale(delivered, Self.sessions(Self.session("a", pending: other))) == [delivered[0].identifier])
    }

    @Test func aRequestOfAGoneSessionGoes() {
        let delivered = [Self.delivered("gone", live: "approval", request: "r1")]
        #expect(stale(delivered, [:]) == [delivered[0].identifier])
    }

    @Test func informationalAndUnmarkedNotificationsAreNeverTouched() {
        let delivered = [
            Self.delivered("gone", live: nil),
            Self.delivered("gone", live: nil, suffix: "|slot"),
            Self.delivered("gone", live: "something-newer", request: "r1"),
        ]
        #expect(stale(delivered, [:]).isEmpty)
    }

    @Test func anotherHostsNotificationsAreLeftToThatHost() {
        let delivered = [Self.delivered("gone", live: "approval", request: "r1", host: .remote("h-other"))]
        #expect(stale(delivered, [:]).isEmpty)
    }

    /// Site prompts time out after 30 s and person approvals after 60 s on the host, so anything older is over; the
    /// replay of pending ones lands after the Welcome, so younger ones are left to the in-process withdrawal.
    @Test func sitePromptsAndPersonApprovalsGoOnceOlderThanTheirLifetime() {
        let site = [Self.delivered("a", live: "site", age: 29, suffix: "|site"), Self.delivered("b", live: "site", age: 30, suffix: "|site")]
        #expect(stale(site, Self.sessions(Self.session("a"), Self.session("b"))) == [site[1].identifier])
        let young = DeliveredNotification(
            identifier: "remote:h-studio|person|p1", userInfo: ["host": Self.studio.rawValue, "personApproval": "p1", "live": "person"],
            date: Self.now.addingTimeInterval(-59))
        let old = DeliveredNotification(
            identifier: "remote:h-studio|person|p2", userInfo: ["host": Self.studio.rawValue, "personApproval": "p2", "live": "person"],
            date: Self.now.addingTimeInterval(-60))
        #expect(stale([young, old], [:]) == [old.identifier])
    }

    @Test func aMalformedLiveNotificationIsLeftAlone() {
        let broken = DeliveredNotification(
            identifier: "remote:h-studio|x", userInfo: ["host": Self.studio.rawValue, "live": "approval", "session": "garbled"],
            date: Self.now)
        #expect(stale([broken], [:]).isEmpty)
    }

    // MARK: The controller reconciles on every connect

    @Test func everyConnectRemovesWhatWentStaleAndOnlyThat() async {
        let center = FakeCenter()
        let answered = Self.delivered("a", live: "approval", request: "r1")
        let finished = Self.delivered("a", live: nil, suffix: "|slot")
        center.deliveredList = [answered, finished]
        let current = Self.sessions(Self.session("a"))
        let controller = NotificationController(
            center: center, host: Self.studio, hostName: { "Studio" }, projects: { [] }, sessions: { current },
            viewing: { [] }, kinds: { [] }, markSeen: { _ in }, now: { Self.now })
        await controller.connected(current)
        #expect(center.removedIdentifiers.contains([answered.identifier]))
        #expect(!center.removedIdentifiers.flatMap(\.self).contains(finished.identifier))
        // The same link's later snapshots don't scan again; the next link does.
        await controller.sessionsChanged(current)
        #expect(center.deliveredFetches == 1)
        await controller.connected(current)
        #expect(center.deliveredFetches == 2)
    }

    @Test func aNotificationPostedOnThisLinkIsNeverReconciledAway() async {
        let center = FakeCenter()
        let current = Self.sessions(Self.session("s"))
        let controller = NotificationController(
            center: center, host: Self.studio, hostName: { "Studio" }, projects: { [] }, sessions: { current },
            viewing: { [] }, kinds: { [] }, markSeen: { _ in }, now: { Self.now })
        // Its push overtook the upsert: the mirror doesn't show the request yet.
        let note = SessionNotification(
            sessionID: SessionID(host: Self.host, local: "s"), kind: .waiting, sessionName: "s", projectName: "", detail: nil,
            approval: ApprovalRef(agent: AgentID(host: Self.host, local: "a-s"), request: "r9"), tool: "Bash")
        await controller.receive(note)
        center.deliveredList = [Self.delivered("s", live: "approval", request: "r9")]
        await controller.connected(current)
        #expect(center.removedIdentifiers.isEmpty)
    }

    /// A site prompt tracked from this process that a connect finds over is forgotten with it: a later snapshot without
    /// pending sites removes nothing more.
    @Test func aStaleSitePromptIsForgottenOnceReconciled() async {
        let center = FakeCenter()
        let current = Self.sessions(Self.session("s"))
        let controller = NotificationController(
            center: center, host: Self.studio, hostName: { "Studio" }, projects: { [] }, sessions: { current },
            viewing: { [] }, kinds: { [] }, markSeen: { _ in }, now: { Self.now })
        let site = SessionNotification(
            sessionID: SessionID(host: Self.host, local: "s"), kind: .browserApproval, sessionName: "s", projectName: "",
            detail: nil, title: "a.test")
        await controller.receive(site)
        controller.sitesChanged([SessionID(host: Self.host, local: "s")])
        controller.disconnected()
        let delivered = Self.delivered("s", live: "site", age: 31, suffix: "|site")
        center.deliveredList = [delivered]
        await controller.connected(current)
        #expect(center.removedIdentifiers == [[delivered.identifier]])
        controller.sitesChanged([])
        #expect(center.removedIdentifiers == [[delivered.identifier]])
    }

    /// Through a store: each link's first connected snapshot reconciles, later snapshots of the link don't.
    @Test func aFollowedStoreReconcilesOncePerLink() async {
        typealias P = HostScopeProvidersTests
        typealias F = HostFixtures
        let first = P.ProvidersLink(providers: [])
        let second = P.ProvidersLink(providers: [])
        let connector = P.SequenceConnector([first, second])
        let registry = HostRegistry(file: F.directory().appending(path: "hosts.json"), secrets: InMemorySecretStore())
        let hosts = HostsStore(
            local: connector, onLocalVersionMismatch: nil, registry: registry,
            backoff: Backoff(initial: .milliseconds(10), maximum: .milliseconds(10))
        ) { _, _ in F.NeverConnects() }
        let store = hosts.local!.store
        let center = FakeCenter()
        let controller = NotificationController(
            center: center, host: .local, hostName: { nil }, projects: { [] }, sessions: { store.sessionsByID },
            viewing: { [] }, kinds: { [] }, markSeen: { _ in })
        controller.observe(store)
        store.start()
        #expect(await F.eventually { center.deliveredFetches == 1 })
        first.send(.sessionUpserted(Session(
            id: SessionID(host: P.host, local: "s"), projectID: P.project.id, name: "s", workspace: .root, status: .idle,
            agents: [], createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0), unread: true)))
        #expect(await F.eventually { store.lastSeq == 1 })
        #expect(await staysFalse(for: .milliseconds(50)) { center.deliveredFetches != 1 })
        first.drop()
        #expect(await F.eventually { !HostScope.isConnected(store.connection) })
        connector.allowNext()
        #expect(await F.eventually { center.deliveredFetches == 2 })
        controller.stop()
        await hosts.stopAll()
    }
}
