import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// #1132 (ADR 0034): an agent starts a child in another project added on the host. The child stays attached; consent
/// follows the target project's `planApproval`; a session grant covers only its own project.
@Suite(.timeLimit(.minutes(1))) struct CrossProjectSpawnTests {
    private struct Rig {
        let f: ManagerFixture
        let project: Project
        let relay: Project
        let relayRepo: URL
        let parent: Session
    }

    private func rig() async throws -> Rig {
        let f = try await ManagerFixture.make()
        let project = try await f.manager.addProject(path: f.repo.path)
        let relayRepo = try await GitFixture.makeRepository(in: f.temp.url, name: "relay")
        let relay = try await f.manager.addProject(path: relayRepo.path)
        let parent = try await f.rootSession(in: project.id, named: "epic")
        return Rig(f: f, project: project, relay: relay, relayRepo: relayRepo, parent: parent)
    }

    private func params(_ rig: Rig, project: ProjectID?, prompt: String = "build the relay", root: Bool = true, base: String? = nil) -> SessionSpawnParams {
        SessionSpawnParams(sessionID: rig.parent.id, prompt: prompt, base: base, projectRoot: root, projectID: project)
    }

    private func draft(_ title: String, project: ProjectID? = nil) -> SpawnPlanDraftItem {
        SpawnPlanDraftItem(title: title, purpose: "do \(title)", projectRoot: true, projectID: project)
    }

    private func declare(_ rig: Rig, _ items: [SpawnPlanDraftItem]) async throws -> SpawnPlan {
        try await rig.f.manager.planSessions(SessionPlanParams(sessionID: rig.parent.id, summary: "cross-repo epic", mode: .parallel, items: items))
    }

    private func setPolicy(_ rig: Rig, _ project: ProjectID, _ value: PlanApproval?) async throws {
        _ = try await rig.f.manager.setProjectPlanApproval(ProjectPlanApprovalParams(projectID: project, value: value))
    }

    private func setHost(_ rig: Rig, _ sessions: String) throws {
        let text = try String(contentsOf: rig.f.paths.configFile, encoding: .utf8)
        try text.replacingOccurrences(of: "{", with: #"{"sessions": \#(sessions), "#, options: [], range: text.range(of: "{"))
            .write(to: rig.f.paths.configFile, atomically: true, encoding: .utf8)
    }

    private func storedPlan(_ rig: Rig) async -> SpawnPlan? { await rig.f.store.session(rig.parent.id)?.plan }

    private func created(_ outcome: SpawnOutcome) -> Session? {
        if case .created(let created) = outcome { return created.session }
        return nil
    }

    private func pending(_ outcome: SpawnOutcome) -> SpawnPending? {
        if case .pending(let pending) = outcome { return pending }
        return nil
    }

    private func scriptTurns(_ rig: Rig, _ count: Int = 4, turns: Int = 1) throws {
        for index in 0..<count {
            try rig.f.fake.enqueue((0..<turns).flatMap { FakeLine.textTurn(reply: "ok \(index).\($0)") })
        }
    }

    private func expectCode(_ code: ProtocolError.Code, _ body: () async throws -> some Any) async {
        do {
            _ = try await body()
            Issue.record("expected \(code), but it succeeded")
        } catch let error as ProtocolError {
            #expect(error.code == code, "\(error.message)")
        } catch {
            Issue.record("expected a ProtocolError, got \(error)")
        }
    }

    private func stop(_ rig: Rig) async {
        let agents = await rig.f.allSessions().flatMap { $0.agents.map(\.id) }
        await rig.f.agents.stop(agents)
        rig.f.temp.remove()
    }

    // MARK: Spawn

    @Test func aSpawnIntoAnotherProjectMakesItsWorktreeInThatRepoFromItsBase() async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        try scriptTurns(rig)
        try await setPolicy(rig, rig.relay.id, .allow)
        // `relay-base` exists only in the relay repo: resolved in the parent's repo it would fail.
        _ = try await GitFixture.git(["branch", "relay-base"], in: rig.relayRepo)
        let child = try #require(created(try await rig.f.manager.spawnSession(params(rig, project: rig.relay.id, root: false, base: "relay-base"))))
        #expect(child.projectID == rig.relay.id && child.parentID == rig.parent.id)
        guard case let .worktree(path, _, baseRef, _) = child.workspace else { Issue.record("expected a worktree, got \(child.workspace)"); return }
        #expect(baseRef == "relay-base")
        let common = try await GitFixture.git(["rev-parse", "--path-format=absolute", "--git-common-dir"], in: URL(filePath: path))
        #expect(URL(filePath: common.trimmingCharacters(in: .whitespacesAndNewlines)).resolvingSymlinksInPath()
            == rig.relayRepo.appending(path: ".git").resolvingSymlinksInPath())
    }

    @Test func aSpawnNamingAnUnknownProjectIsNotFoundAndAsksNothing() async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        let projects = await rig.f.store.snapshot.projects.count
        await expectCode(.notFound) { try await rig.f.manager.spawnSession(params(rig, project: ProjectID(host: ManagerFixture.host, local: "nope"))) }
        await expectCode(.notFound) { try await declare(rig, [draft("x", project: ProjectID(host: ManagerFixture.host, local: "nope"))]) }
        #expect(await storedPlan(rig) == nil)
        #expect(await rig.f.store.snapshot.projects.count == projects, "never adds a project")
    }

    @Test func namingTheParentsOwnProjectIsTheSameAsOmittingIt() async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        _ = try #require(pending(try await rig.f.manager.spawnSession(params(rig, project: rig.project.id))))
        #expect(await storedPlan(rig)?.items.first?.projectID == nil)
        let plan = try await declare(rig, [draft("own", project: rig.project.id)])
        #expect(plan.items.first?.projectID == nil)
    }

    @Test func aCrossProjectChildUsesTheTargetProjectsDefaultAccountNotTheParents() async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        try scriptTurns(rig)
        let work = try await rig.f.accounts.create(label: "Work")
        let personal = try await rig.f.accounts.create(label: "Personal")
        _ = try await rig.f.store.updateSession(rig.parent.id) { $0.agents[0].accountID = work.id }
        _ = try await rig.f.manager.setProjectDefaultAccount(SetProjectAccountParams(projectID: rig.relay.id, accountID: personal.id))
        try await setPolicy(rig, rig.relay.id, .allow)
        try await setPolicy(rig, rig.project.id, .allow)
        let child = try #require(created(try await rig.f.manager.spawnSession(params(rig, project: rig.relay.id))))
        #expect(child.agents[0].accountID == personal.id)
        let own = try #require(created(try await rig.f.manager.spawnSession(params(rig, project: nil, prompt: "own"))))
        #expect(own.agents[0].accountID == work.id, "a child in the parent's own project keeps the parent's account")
    }

    @Test func removingTheParentsProjectDetachesItsChildrenElsewhere() async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        try scriptTurns(rig)
        try await setPolicy(rig, rig.relay.id, .allow)
        let child = try #require(created(try await rig.f.manager.spawnSession(params(rig, project: rig.relay.id))))
        await rig.f.agents.stop(rig.parent.agents.map(\.id))
        _ = try await rig.f.manager.removeProject(rig.project.id, removeWorktrees: false, force: true)
        #expect(await rig.f.store.session(child.id)?.parentID == nil, "no child points at a removed parent")
    }

    @Test func aRefusalNamesTheProjectOfEachItemLeft() async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        let plan = try await declare(rig, [draft("relay", project: rig.relay.id)])
        try await rig.f.manager.answerPlan(SpawnPlanAnswerParams(sessionID: rig.parent.id, planID: plan.id, answer: .allow))
        do {
            _ = try await rig.f.manager.spawnSession(params(rig, project: nil))
            Issue.record("expected a refusal")
        } catch let error as ProtocolError {
            #expect(error.message.contains("project \(rig.relay.name)"), "\(error.message)")
        }
        #expect(SessionManager.approvedByPolicyNotice(
            SpawnPlan(id: "p", summary: "", items: [SpawnPlanItem(id: "i", title: "t", purpose: "", projectID: rig.relay.id)], requestedAt: ManagerFixture.now),
            projectNames: [rig.relay.id: "relay"]
        ).contains("t (in relay)"))
    }

    // MARK: Policy

    @Test func theTargetProjectsPolicyDecidesNotTheParents() async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        try scriptTurns(rig)
        try await setPolicy(rig, rig.project.id, .allow)
        try await setPolicy(rig, rig.relay.id, .ask)
        _ = try #require(pending(try await rig.f.manager.spawnSession(params(rig, project: rig.relay.id))), "an ask project is never spawned into unasked")
        #expect(await storedPlan(rig)?.items.first?.projectID == rig.relay.id, "the implicit item carries the project")
        try await setPolicy(rig, rig.project.id, .ask)
        try await setPolicy(rig, rig.relay.id, nil)
        try setHost(rig, #"{"planApproval": "allow"}"#)
        let child = try #require(created(try await rig.f.manager.spawnSession(params(rig, project: rig.relay.id, prompt: "two"))), "falls back to the host's")
        #expect(child.projectID == rig.relay.id)
    }

    @Test func aSessionGrantCoversOnlyItsOwnProject() async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        try scriptTurns(rig)
        try await setPolicy(rig, rig.relay.id, .ask)
        _ = try await rig.f.store.updateSession(rig.parent.id) { $0.spawnGrant = .allow }
        _ = try #require(pending(try await rig.f.manager.spawnSession(params(rig, project: rig.relay.id))))
        _ = try #require(created(try await rig.f.manager.spawnSession(params(rig, project: nil, prompt: "own"))))
    }

    @Test func aPlanAsksWhenAnyItemsProjectAsks() async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        try await setPolicy(rig, rig.project.id, .allow)
        try await setPolicy(rig, rig.relay.id, .ask)
        let asked = try await declare(rig, [draft("own"), draft("relay", project: rig.relay.id)])
        #expect(asked.isPending && asked.items.map(\.projectID) == [nil, rig.relay.id])
        try await setPolicy(rig, rig.relay.id, .allow)
        let approved = try await declare(rig, [draft("own"), draft("relay", project: rig.relay.id)])
        #expect(approved.state == .approved && approved.approvedBy == .policy)
    }

    // MARK: Plan match

    @Test func anApprovedItemCoversOnlyASpawnIntoItsProject() async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        try scriptTurns(rig)
        let plan = try await declare(rig, [draft("relay", project: rig.relay.id)])
        try await rig.f.manager.answerPlan(SpawnPlanAnswerParams(sessionID: rig.parent.id, planID: plan.id, answer: .allow))
        await expectCode(.invalidRequest) { try await rig.f.manager.spawnSession(params(rig, project: nil)) }
        let child = try #require(created(try await rig.f.manager.spawnSession(params(rig, project: rig.relay.id))))
        #expect(child.projectID == rig.relay.id)
        #expect(await storedPlan(rig) == nil, "the spent plan ends")
    }

    @Test func anAllowStartsAnImplicitCrossProjectItemInItsProject() async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        try scriptTurns(rig, 4, turns: 2)
        _ = try await rig.f.manager.spawnSession(params(rig, project: rig.relay.id))
        let plan = try #require(await storedPlan(rig))
        try await rig.f.manager.answerPlan(SpawnPlanAnswerParams(sessionID: rig.parent.id, planID: plan.id, answer: .allow))
        let child = try #require(await rig.f.store.children(of: rig.parent.id).first)
        #expect(child.projectID == rig.relay.id)
    }

    // MARK: Cap

    @Test func crossProjectChildrenCountTowardTheCap() async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        try scriptTurns(rig)
        try setHost(rig, #"{"maxLiveChildren": 1, "planApproval": "allow"}"#)
        _ = try #require(created(try await rig.f.manager.spawnSession(params(rig, project: rig.relay.id))))
        await expectCode(.invalidRequest) { try await rig.f.manager.spawnSession(params(rig, project: nil, prompt: "own")) }
    }

    // MARK: List

    @Test func theListNamesEveryProjectEvenWithoutLiveSessions() async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        let digests = try await rig.f.manager.listSessions(for: rig.parent.id)
        #expect(Set(digests.projects ?? []) == [ProjectDigest(id: rig.project.id, name: rig.project.name), ProjectDigest(id: rig.relay.id, name: rig.relay.name)])
    }
}
