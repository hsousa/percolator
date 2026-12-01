import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// #1069 (ADR 0032): pending spawn plans ride `Session.plan`; the store lists them as cards and sends the person's answer.
@MainActor @Suite(.timeLimit(.minutes(1))) struct DaemonStoreSpawnPlansTests {
    nonisolated private static let session = SessionID(host: HostID(rawValue: "test"), local: "s")
    nonisolated private static let other = SessionID(host: HostID(rawValue: "test"), local: "t")

    nonisolated private static func plan(_ id: String, at seconds: TimeInterval = 0, state: SpawnPlanState = .pending) -> SpawnPlan {
        SpawnPlan(id: id, summary: "epic", items: [SpawnPlanItem(id: "i", title: "a", purpose: "")], state: state, requestedAt: Date(timeIntervalSince1970: seconds))
    }

    nonisolated private static func session(_ id: SessionID = session, plan: SpawnPlan?, status: SessionStatus = .idle) -> Session {
        Session(
            id: id, projectID: ProjectID(host: id.host, local: "p"), name: "epic-\(id.local)", workspace: .root, status: status,
            agents: [], createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0), plan: plan
        )
    }

    private func connected(
        sessions: [Session] = [], seq: UInt64 = 5, responder: @escaping @Sendable (Request) -> Response = { _ in .accepted }
    ) async -> (DaemonStore, ScriptedLink) {
        let link = ScriptedLink(welcome: Fixtures.welcome(sessions: sessions, seq: seq), responder: responder)
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        return (store, link)
    }

    private func ids(_ store: DaemonStore) -> [String] { store.pendingSpawnPlans.map(\.id) }

    @Test func theWelcomeListsPendingPlansOldestFirst() async {
        let (store, _) = await connected(sessions: [
            Self.session(plan: Self.plan("late", at: 9)), Self.session(Self.other, plan: Self.plan("early", at: 1)),
        ])
        #expect(ids(store) == ["early", "late"])
        #expect(store.pendingSpawnPlans.last?.sessionName == "epic-s")
        await store.stop()
    }

    @Test func approvedPlansAndArchivedSessionsShowNoCard() async {
        let (store, _) = await connected(sessions: [
            Self.session(plan: Self.plan("ok", state: .approved)), Self.session(Self.other, plan: Self.plan("gone"), status: .archived),
        ])
        #expect(ids(store).isEmpty)
        await store.stop()
    }

    /// #1132 (ADR 0034): a card names the project of each item outside the asking session's, and follows a rename.
    @Test func aCrossProjectItemCarriesItsProjectsNameAndFollowsARename() async {
        let host = Self.session.host
        let own = Project(id: ProjectID(host: host, local: "p"), name: "snout", path: "/p", isGitRepository: true)
        let relay = Project(id: ProjectID(host: host, local: "r"), name: "relay", path: "/r", isGitRepository: true)
        var plan = Self.plan("x")
        plan.items.append(SpawnPlanItem(id: "j", title: "b", purpose: "", projectID: relay.id))
        plan.items.append(SpawnPlanItem(id: "k", title: "c", purpose: "", projectID: ProjectID(host: host, local: "gone")))
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: [own, relay], sessions: [Self.session(plan: plan)], seq: 5), responder: { _ in .accepted })
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        #expect(store.pendingSpawnPlans.first?.projectNames == [relay.id: "relay"], "own items and unknown projects carry no name")
        var renamed = relay
        renamed.name = "push relay"
        link.emit(6, .projectUpserted(renamed))
        await waitUntil { store.pendingSpawnPlans.first?.projectNames[relay.id] == "push relay" }
        #expect(store.pendingSpawnPlans.first?.projectNames[relay.id] == "push relay")
        await store.stop()
    }

    @Test func anUpsertAddsAndEndsACard() async {
        let (store, link) = await connected(sessions: [Self.session(plan: nil)])
        link.emit(6, .sessionUpserted(Self.session(plan: Self.plan("p"))))
        await waitUntil { ids(store) == ["p"] }
        link.emit(7, .sessionUpserted(Self.session(plan: Self.plan("p", state: .approved))))
        await waitUntil { ids(store).isEmpty }
        #expect(ids(store).isEmpty)
        await store.stop()
    }

    @Test func answeringSendsThePlanAndHidesTheCardWhileInFlight() async throws {
        let (store, link) = await connected(sessions: [Self.session(plan: Self.plan("p"))])
        let pending = try #require(store.pendingSpawnPlans.first)
        try await store.answerSpawnPlan(pending, .allow)
        #expect(link.intents == [.sessionPlanAnswer(SpawnPlanAnswerParams(sessionID: Self.session, planID: "p", answer: .allow, itemIDs: ["i"]))])
        #expect(ids(store).isEmpty, "answered, its upsert not here yet: the card stays gone")
        link.emit(6, .sessionUpserted(Self.session(plan: Self.plan("p", state: .approved))))
        link.emit(7, .sessionUpserted(Self.session(Self.other, plan: Self.plan("q"))))
        await waitUntil { ids(store) == ["q"] }
        #expect(store.answeringSpawnPlans.isEmpty, "the upsert that ended it forgets the answer")
        await store.stop()
    }

    @Test func aPlanThatGrowsIsANewCard() {
        let one = PendingSpawnPlan(sessionID: Self.session, sessionName: "s", plan: Self.plan("p"))
        var grown = one
        grown.plan.items.append(SpawnPlanItem(id: "j", title: "b", purpose: ""))
        #expect(one.id == grown.id && one.cardKey != grown.cardKey, "Allow must never cover an item the card didn't show")
    }

    @Test func aFailedAnswerShowsTheCardAgain() async throws {
        let (store, _) = await connected(sessions: [Self.session(plan: Self.plan("p"))]) { request in
            if case .sessionPlanAnswer = request { .failure(ProtocolError(code: .internalError, message: "down")) } else { .accepted }
        }
        let pending = try #require(store.pendingSpawnPlans.first)
        await #expect(throws: ProtocolError.self) { try await store.answerSpawnPlan(pending, .deny) }
        #expect(ids(store) == ["p"])
        await store.stop()
    }

    @Test func revokingAndTheProjectOverrideSendTheirRequests() async throws {
        let project = ProjectID(host: Self.session.host, local: "p")
        let (store, link) = await connected { request in
            switch request {
            case .sessionRevokePlan: .session(Self.session(plan: nil))
            case .projectSetPlanApproval: .project(Project(id: project, name: "p", path: "/p", isGitRepository: true, planApproval: .allow))
            default: .accepted
            }
        }
        try await store.revokeSpawnPlan(sessionID: Self.session)
        try await store.setProjectPlanApproval(projectID: project, .allow)
        try await store.setProjectPlanApproval(projectID: project, nil)
        #expect(link.intents == [
            .sessionRevokePlan(SessionTarget(sessionID: Self.session)),
            .projectSetPlanApproval(ProjectPlanApprovalParams(projectID: project, value: .allow)),
            .projectSetPlanApproval(ProjectPlanApprovalParams(projectID: project, value: nil)),
        ])
        await store.stop()
    }

    /// #439: Stop sends `session.stop`; a refusal throws, any other answer is unexpected.
    @Test func stoppingSendsSessionStopAndThrowsItsRefusal() async throws {
        let (store, link) = await connected { request in
            guard case .sessionStop(let target) = request else { return .accepted }
            return target.sessionID == Self.session
                ? .session(Self.session(plan: nil)) : .failure(ProtocolError(code: .notFound, message: "gone"))
        }
        try await store.stopSession(Self.session)
        await #expect(throws: ProtocolError.self) { try await store.stopSession(Self.other) }
        #expect(link.intents == [
            .sessionStop(SessionTarget(sessionID: Self.session)), .sessionStop(SessionTarget(sessionID: Self.other)),
        ])
        await store.stop()
        let (odd, _) = await connected { _ in .accepted }
        await #expect(throws: ClientError.self) { try await odd.stopSession(Self.session) }
        await odd.stop()
    }

    @Test func detachingSendsTheRequestThenThePlacement() async throws {
        let (store, link) = await connected { request in
            switch request {
            case .sessionDetach: .session(Self.session(plan: nil))
            case .sidebarApply: .sidebarLayout(.empty)
            default: .accepted
            }
        }
        let project = ProjectID(host: Self.session.host, local: "p")
        let placement: [SidebarOp] = [.moveSession(project, Self.session, index: 1)]
        try await store.detachSession(DetachConfirmation(child: Self.session, childName: "c", parentName: "p", placement: placement))
        #expect(link.intents == [
            .sessionDetach(SessionTarget(sessionID: Self.session)), .sidebarApply(SidebarApplyParams(ops: placement)),
        ])
        await store.stop()
    }

    @Test func aRefusedDetachSendsNoPlacement() async {
        let (store, link) = await connected { request in
            if case .sessionDetach = request { .failure(ProtocolError(code: .invalidRequest, message: "No parent")) } else { .accepted }
        }
        let placement: [SidebarOp] = [.moveSession(ProjectID(host: Self.session.host, local: "p"), Self.session, index: 1)]
        await #expect(throws: ProtocolError.self) {
            try await store.detachSession(DetachConfirmation(child: Self.session, childName: "c", parentName: "p", placement: placement))
        }
        #expect(link.intents == [.sessionDetach(SessionTarget(sessionID: Self.session))])
        await store.stop()
    }
}
