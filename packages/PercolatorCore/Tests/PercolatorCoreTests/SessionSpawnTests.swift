import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// #699 (ADR 0012), consent #1069 (ADR 0032): `session.spawn` creates a child session from an agent; a declared plan the
/// person (or the `allow` policy) approved covers it, else it waits in the session's pending plan. Never blocks.
@Suite(.timeLimit(.minutes(1))) struct SessionSpawnTests {
    private struct Rig {
        let f: ManagerFixture
        let project: Project
        let parent: Session
    }

    private func rig() async throws -> Rig {
        let f = try await ManagerFixture.make()
        let project = try await f.manager.addProject(path: f.repo.path)
        let parent = try await f.rootSession(in: project.id, named: "epic")
        return Rig(f: f, project: project, parent: parent)
    }

    private func params(
        _ rig: Rig, from session: SessionID? = nil, prompt: String = "fix the flaky test", root: Bool = true, provider: ProviderID? = nil,
        model: String? = nil, effort: String? = nil
    ) -> SessionSpawnParams {
        SessionSpawnParams(sessionID: session ?? rig.parent.id, prompt: prompt, projectRoot: root, provider: provider, model: model, effort: effort)
    }

    private func draft(_ title: String = "part", root: Bool = true, provider: ProviderID? = nil, model: String? = nil) -> SpawnPlanDraftItem {
        SpawnPlanDraftItem(title: title, purpose: "do \(title)", provider: provider, model: model, projectRoot: root)
    }

    private func declare(_ rig: Rig, _ items: [SpawnPlanDraftItem], summary: String = "work the epic", from session: SessionID? = nil) async throws -> SpawnPlan {
        try await rig.f.manager.planSessions(SessionPlanParams(sessionID: session ?? rig.parent.id, summary: summary, mode: .sequential, items: items))
    }

    private func answer(_ rig: Rig, _ plan: SpawnPlan, _ answer: SpawnApprovalAnswer, session: SessionID? = nil) async throws {
        try await rig.f.manager.answerPlan(SpawnPlanAnswerParams(sessionID: session ?? rig.parent.id, planID: plan.id, answer: answer))
    }

    private func storedPlan(_ rig: Rig) async -> SpawnPlan? { await rig.f.store.session(rig.parent.id)?.plan }

    /// Scripts for every agent turn the test may start (parent notices and children), so no process exits early.
    /// `turns` each (a launch replays one scenario): the parent's notices may arrive as one turn or several.
    private func scriptTurns(_ rig: Rig, _ count: Int = 4, turns: Int = 1) throws {
        for index in 0..<count {
            try rig.f.fake.enqueue((0..<turns).flatMap { FakeLine.textTurn(reply: "ok \(index).\($0)") })
        }
    }

    private func pending(_ outcome: SpawnOutcome) -> SpawnPending? {
        if case .pending(let pending) = outcome { return pending }
        return nil
    }

    private func created(_ outcome: SpawnOutcome) -> Session? {
        if case .created(let created) = outcome { return created.session }
        return nil
    }

    /// Writes the global config's `sessions` table.
    private func setHost(_ rig: Rig, _ sessions: String) throws {
        let text = try String(contentsOf: rig.f.paths.configFile, encoding: .utf8)
        try text.replacingOccurrences(of: "{", with: #"{"sessions": \#(sessions), "#, options: [], range: text.range(of: "{"))
            .write(to: rig.f.paths.configFile, atomically: true, encoding: .utf8)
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

    // MARK: A spawn nothing covers

    @Test func aPlanLessSpawnWaitsAsAnImplicitItemAndStartsNothing() async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        let waiting = try #require(pending(try await rig.f.manager.spawnSession(params(rig))))
        let plan = try #require(await storedPlan(rig))
        #expect(plan.id == waiting.planID && plan.isPending && plan.summary.isEmpty)
        let item = try #require(plan.items.first)
        #expect(item.id == waiting.itemID && item.isImplicit && !item.isSpent && item.workspace == .root)
        #expect(item.promptExcerpt == "fix the flaky test" && item.title == "fix the flaky test")
        #expect(await rig.f.store.children(of: rig.parent.id).isEmpty)
    }

    @Test func anAllowStartsTheImplicitItemAndTellsTheAgent() async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        try scriptTurns(rig)
        _ = try await rig.f.manager.spawnSession(params(rig))
        let plan = try #require(await storedPlan(rig))
        try await answer(rig, plan, .allow)
        let child = try #require(await rig.f.store.children(of: rig.parent.id).first)
        #expect(child.projectID == rig.project.id && child.agents.first?.provider == rig.parent.agents.first?.provider)
        #expect(await storedPlan(rig) == nil, "a spent plan ends")
        let line = try #require(try await rig.f.fake.waitForStdinLine(containing: "Started child"))
        #expect(line.contains(child.id.description) && line.contains(ChildEvent.marker))
        await expectCode(.notFound) { try await answer(rig, plan, .deny) }
    }

    @Test func aDenyEndsThePlanStartsNothingAndTellsTheAgent() async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        try scriptTurns(rig)
        _ = try await rig.f.manager.spawnSession(params(rig))
        let plan = try #require(await storedPlan(rig))
        try await answer(rig, plan, .deny)
        #expect(await storedPlan(rig) == nil)
        #expect(await rig.f.store.children(of: rig.parent.id).isEmpty)
        _ = try #require(try await rig.f.fake.waitForStdinLine(containing: "The person denied your plan"))
    }

    @Test func aSecondSpawnJoinsThePendingPlanAndAnAllowStartsBoth() async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        try scriptTurns(rig, 6)
        let first = try #require(pending(try await rig.f.manager.spawnSession(params(rig, prompt: "one"))))
        let second = try #require(pending(try await rig.f.manager.spawnSession(params(rig, prompt: "two"))))
        #expect(first.planID == second.planID && first.itemID != second.itemID)
        let plan = try #require(await storedPlan(rig))
        #expect(plan.items.map(\.promptExcerpt) == ["one", "two"])
        try await answer(rig, plan, .allow)
        #expect(await rig.f.store.children(of: rig.parent.id).count == 2)
    }

    @Test func anAllowOfAPlanThatChangedSinceItWasShownIsRefused() async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        _ = try await rig.f.manager.spawnSession(params(rig, prompt: "one"))
        let shown = try #require(await storedPlan(rig))
        _ = try await rig.f.manager.spawnSession(params(rig, prompt: "two"))
        await expectCode(.invalidRequest) {
            try await rig.f.manager.answerPlan(SpawnPlanAnswerParams(
                sessionID: rig.parent.id, planID: shown.id, answer: .allow, itemIDs: shown.items.map(\.id)
            ))
        }
        #expect(await storedPlan(rig)?.items.count == 2)
        #expect(await rig.f.store.children(of: rig.parent.id).isEmpty)
    }

    @Test func aSpawnCannotGrowAFullPendingPlan() async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        let plan = try await declare(rig, (0..<SpawnPlan.maxItems).map { draft("part \($0)") })
        await expectCode(.personDenied) { try await rig.f.manager.spawnSession(params(rig)) }
        let stored = try #require(await storedPlan(rig))
        #expect(stored.id == plan.id && stored.items.count == SpawnPlan.maxItems && stored.isPending)
    }

    @Test func theCardsTextIsOneLineWithoutHiddenCharactersAndCapped() async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        let prompt = "\u{202E}line one\u{200B}\nline\ttwo" + String(repeating: "x", count: 600)
        _ = try await rig.f.manager.spawnSession(params(rig, prompt: prompt))
        let excerpt = try #require(await storedPlan(rig)?.items.first?.promptExcerpt)
        #expect(!excerpt.contains("\n") && !excerpt.contains("\u{202E}") && !excerpt.contains("\u{200B}"))
        #expect(excerpt.hasPrefix("line one line two") && excerpt.count == SpawnPlanItem.maxPurposeLength)
        let title = try #require(await storedPlan(rig)?.items.first?.title)
        #expect(title == "line one", "the card's bold title (the prompt's first line) is agent text too")
    }

    /// Seeds an approved plan holding one implicit item `answerPlan` hasn't started yet.
    private func seedApprovedImplicit(_ rig: Rig) async throws -> (SpawnPlan, SpawnPlanItem) {
        _ = try await rig.f.manager.spawnSession(params(rig))
        _ = try await rig.f.store.updateSession(rig.parent.id, durable: true) { session in
            session.plan?.state = .approved
            session.plan?.approvedBy = .person
        }
        let plan = try #require(await storedPlan(rig))
        return (plan, try #require(plan.items.first))
    }

    @Test func aSpawnNeverClaimsAnImplicitItemTheDaemonIsStarting() async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        let (_, item) = try await seedApprovedImplicit(rig)
        await expectCode(.invalidRequest) { try await rig.f.manager.spawnSession(params(rig)) }
        #expect(await storedPlan(rig)?.items.first?.childID == nil, "the item stays the daemon's to start")
        #expect(await rig.f.store.children(of: rig.parent.id).isEmpty && item.isImplicit)
    }

    @Test func anImplicitItemOfAnEndedPlanNeverStarts() async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        let (plan, item) = try await seedApprovedImplicit(rig)
        _ = try await rig.f.manager.revokePlan(rig.parent.id)
        await rig.f.manager.startImplicit(item, planID: plan.id, of: rig.parent.id)
        #expect(await rig.f.store.children(of: rig.parent.id).isEmpty)
    }

    @Test func concurrentSpawnsNeverPassTheLiveChildrenCap() async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        try setHost(rig, #"{"maxLiveChildren": 1, "planApproval": "allow"}"#)
        try scriptTurns(rig, 6)
        let manager = rig.f.manager
        async let one = Result { try await manager.spawnSession(params(rig, prompt: "one")) }
        async let two = Result { try await manager.spawnSession(params(rig, prompt: "two")) }
        let results = await [one, two]
        #expect(results.filter { (try? $0.get()) != nil }.count == 1)
        #expect(await rig.f.store.children(of: rig.parent.id).count == 1)
    }

    @Test func theLastSpentItemEndsThePlanOnDisk() async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        try scriptTurns(rig)
        let plan = try await declare(rig, [draft("a")])
        try await answer(rig, plan, .allow)
        _ = try #require(created(try await rig.f.manager.spawnSession(params(rig))))
        let reloaded = StateStore(paths: rig.f.paths, hub: EventHub())
        _ = try await reloaded.load()
        #expect(await reloaded.session(rig.parent.id)?.plan == nil, "read without a flush: the clear is durable")
    }

    @Test func thePendingRequestKeepsItsFullPromptOnDiskAndSurvivesAReload() async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        let prompt = String(repeating: "y", count: 2000)
        var spawn = params(rig, prompt: prompt)
        spawn.completion = "the PR number"
        _ = try await rig.f.manager.spawnSession(spawn)
        await rig.f.store.flush()
        let reloaded = StateStore(paths: rig.f.paths, hub: EventHub())
        _ = try await reloaded.load()
        let item = try #require(await reloaded.session(rig.parent.id)?.plan?.items.first)
        #expect(item.request?.prompt == prompt && item.request?.completion == "the PR number")
    }

    @Test func aCompletionRequestReachesTheChildOnAllow() async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        try scriptTurns(rig)
        var spawn = params(rig)
        spawn.completion = "include the PR number"
        _ = try await rig.f.manager.spawnSession(spawn)
        try await answer(rig, try #require(await storedPlan(rig)), .allow)
        let line = try #require(try await rig.f.fake.waitForStdinLine(containing: "include the PR number"))
        #expect(line.contains("session_report") && line.contains("fix the flaky test"))
        #expect(try #require(await rig.f.store.children(of: rig.parent.id).first).name == "fix the flaky test")
    }

    // MARK: Declared plans

    @Test func aDeclaredPlanIsStoredPendingWithCleanedItems() async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        let plan = try await declare(rig, [draft("  #1\nwire ", root: false), draft("#2")], summary: "the\u{202E} epic")
        #expect(plan.isPending && plan.summary == "the  epic".split(separator: " ").joined(separator: " "))
        #expect(plan.items.map(\.title) == ["#1 wire", "#2"])
        #expect(plan.items.map(\.workspace) == [.worktree, .root])
        #expect(await storedPlan(rig) == plan)
    }

    @Test func anApprovedPlanStartsAMatchingSpawnAtOnceAndEndsWhenSpent() async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        try scriptTurns(rig, 6)
        let plan = try await declare(rig, [draft("a"), draft("b", model: "haiku")])
        try await answer(rig, plan, .allow)
        _ = try #require(try await rig.f.fake.waitForStdinLine(containing: "The person approved your plan"))
        let first = try #require(created(try await rig.f.manager.spawnSession(params(rig, model: "haiku"))))
        let afterFirst = try #require(await storedPlan(rig))
        #expect(afterFirst.items[1].childID == first.id && !afterFirst.items[0].isSpent)
        _ = try #require(created(try await rig.f.manager.spawnSession(params(rig))))
        #expect(await storedPlan(rig) == nil)
        #expect(await rig.f.store.children(of: rig.parent.id).count == 2)
    }

    @Test func aSpawnTheApprovedPlanDoesNotCoverIsRefusedNamingWhatIsLeft() async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        try scriptTurns(rig)
        let plan = try await declare(rig, [draft("only in the root", root: true)])
        try await answer(rig, plan, .allow)
        do {
            _ = try await rig.f.manager.spawnSession(params(rig, root: true, model: "haiku"))
            Issue.record("a spawn the plan doesn't cover was started")
        } catch let error as ProtocolError {
            #expect(error.code == .invalidRequest && error.message.contains("only in the root") && error.message.contains("session_plan"))
        }
        #expect(await rig.f.store.children(of: rig.parent.id).isEmpty)
        #expect(await storedPlan(rig)?.unspentItems.count == 1)
    }

    @Test func aSpawnWhileADeclaredPlanIsPendingJoinsItAsImplicit() async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        let plan = try await declare(rig, [draft("a")])
        let waiting = try #require(pending(try await rig.f.manager.spawnSession(params(rig))))
        #expect(waiting.planID == plan.id)
        #expect(await storedPlan(rig)?.items.map(\.isImplicit) == [false, true])
    }

    @Test func aNewPlanReplacesAPendingOneAndTellsTheAgentWhatWontStart() async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        try scriptTurns(rig)
        _ = try await rig.f.manager.spawnSession(params(rig))
        let next = try await declare(rig, [draft("a")])
        #expect(await storedPlan(rig) == next)
        _ = try #require(try await rig.f.fake.waitForStdinLine(containing: "replaced the pending one: the 1 session waiting"))
    }

    @Test(arguments: [0, SpawnPlan.maxItems + 1])
    func aPlanOutsideItsSizeIsRefused(count: Int) async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        await expectCode(.invalidRequest) { try await declare(rig, Array(repeating: draft(), count: count)) }
        #expect(await storedPlan(rig) == nil)
    }

    @Test func aBlankTitleOrUnknownModelRefusesThePlan() async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        await expectCode(.invalidRequest) { try await declare(rig, [draft(" \u{200B} ")]) }
        await expectCode(.invalidRequest) { try await declare(rig, [draft("a", model: "   ")]) }
        #expect(await storedPlan(rig) == nil)
    }

    // MARK: Policy

    @Test func theAllowPolicyApprovesPlansAndStartsPlanLessSpawnsAtOnce() async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        try setHost(rig, #"{"planApproval": "allow"}"#)
        let plan = try await declare(rig, [draft("a")])
        #expect(plan.state == .approved && plan.approvedBy == .policy)
        _ = try #require(created(try await rig.f.manager.spawnSession(params(rig, model: "haiku"))), "not in the plan, but the policy allows it")
        #expect(await storedPlan(rig)?.unspentItems.count == 1)
    }

    @Test func aProjectOverrideBeatsTheHostInEitherDirection() async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        _ = try await rig.f.manager.setProjectPlanApproval(ProjectPlanApprovalParams(projectID: rig.project.id, value: .allow))
        #expect(await rig.f.store.project(rig.project.id)?.planApproval == .allow)
        _ = try #require(created(try await rig.f.manager.spawnSession(params(rig))))
        try setHost(rig, #"{"planApproval": "allow"}"#)
        _ = try await rig.f.manager.setProjectPlanApproval(ProjectPlanApprovalParams(projectID: rig.project.id, value: .ask))
        _ = try #require(pending(try await rig.f.manager.spawnSession(params(rig))))
        _ = try await rig.f.manager.setProjectPlanApproval(ProjectPlanApprovalParams(projectID: rig.project.id, value: nil))
        #expect(await rig.f.manager.planApproval(for: rig.parent) == .allow)
    }

    @Test func aSessionGrantBeatsTheProject() async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        _ = try await rig.f.manager.setProjectPlanApproval(ProjectPlanApprovalParams(projectID: rig.project.id, value: .ask))
        let granted = try await rig.f.store.updateSession(rig.parent.id) { $0.spawnGrant = .allow }
        #expect(await rig.f.manager.planApproval(for: granted) == .allow)
        _ = try #require(created(try await rig.f.manager.spawnSession(params(rig))))
    }

    @Test func settingAnUnknownProjectsOverrideIsNotFound() async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        await expectCode(.notFound) {
            try await rig.f.manager.setProjectPlanApproval(ProjectPlanApprovalParams(projectID: ProjectID(host: ManagerFixture.host, local: "nope"), value: .allow))
        }
    }

    // MARK: Live children cap

    @Test func aSpawnAtTheCapIsRefusedAndTheItemKept() async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        try setHost(rig, #"{"maxLiveChildren": 1, "planApproval": "allow"}"#)
        try scriptTurns(rig)
        _ = try await declare(rig, [draft("a"), draft("b")])
        let first = try #require(created(try await rig.f.manager.spawnSession(params(rig))))
        await expectCode(.invalidRequest) { try await rig.f.manager.spawnSession(params(rig)) }
        #expect(await storedPlan(rig)?.unspentItems.count == 1)
        _ = try await rig.f.manager.reportSession(SessionReportParams(sessionID: first.id, state: .done, summary: "done"))
        _ = try #require(created(try await rig.f.manager.spawnSession(params(rig))), "a finished child frees its slot")
    }

    @Test func liveChildrenCountAttachedUnfinishedOnes() async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        var children: [Session] = []
        for name in ["a", "b", "c", "d", "e"] {
            let child = try await rig.f.rootSession(in: rig.project.id, named: name)
            children.append(try await rig.f.store.updateSession(child.id) { $0.parentID = rig.parent.id })
        }
        _ = try await rig.f.store.updateSession(children[0].id) { $0.agents[0].outcome = SessionOutcome(state: .done, summary: "x", at: ManagerFixture.now) }
        _ = try await rig.f.store.updateSession(children[1].id) { $0.agents[0].outcome = SessionOutcome(state: .failed, summary: "x", at: ManagerFixture.now) }
        _ = try await rig.f.store.updateSession(children[2].id) { $0.agents[0].outcome = SessionOutcome(state: .blocked, summary: "x", at: ManagerFixture.now) }
        _ = try await rig.f.store.updateSession(children[3].id) { $0.agents[0].outcome = SessionOutcome(state: .handoff, summary: "x", at: ManagerFixture.now) }
        #expect(await rig.f.manager.liveChildren(of: rig.parent.id) == 2, "blocked and unreported count; a hand-off finished its part")
    }

    @Test func anImplicitItemPastTheCapAtAllowIsDroppedAndTheAgentTold() async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        try setHost(rig, #"{"maxLiveChildren": 1}"#)
        try scriptTurns(rig, 2, turns: 3)
        _ = try await rig.f.manager.spawnSession(params(rig, prompt: "one"))
        _ = try await rig.f.manager.spawnSession(params(rig, prompt: "two"))
        try await answer(rig, try #require(await storedPlan(rig)), .allow)
        #expect(await rig.f.store.children(of: rig.parent.id).count == 1)
        #expect(await storedPlan(rig) == nil)
        _ = try #require(try await rig.f.fake.waitForStdinLine(containing: "Couldn"))
    }

    @Test func aFailedCreateGivesThePlanItemBack() async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        try setHost(rig, #"{"planApproval": "allow"}"#)
        let bad = ProviderID(rawValue: "no-such-provider")
        _ = try await declare(rig, [draft("a", provider: bad)])
        await expectCode(.providerUnavailable) { try await rig.f.manager.spawnSession(params(rig, provider: bad)) }
        #expect(await storedPlan(rig)?.unspentItems.count == 1)
        #expect(await rig.f.store.children(of: rig.parent.id).isEmpty)
    }

    // MARK: Limits and refusals

    @Test func tooManySessionsWaitingRefusesANewPendingPlan() async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        for index in 0..<SessionManager.maxPendingPlans {
            let other = try await rig.f.rootSession(in: rig.project.id, named: "s\(index)")
            _ = try await declare(rig, [draft()], from: other.id)
        }
        await expectCode(.personDenied) { try await rig.f.manager.spawnSession(params(rig)) }
        await expectCode(.personDenied) { try await declare(rig, [draft()]) }
    }

    @Test(arguments: ["", "  \n ", String(repeating: "a", count: SessionSpawnParams.maxPromptBytes + 1)])
    func anEmptyOrHugePromptIsRefusedBeforeAnything(prompt: String) async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        await expectCode(.invalidRequest) { try await rig.f.manager.spawnSession(params(rig, prompt: prompt)) }
        #expect(await storedPlan(rig) == nil)
    }

    @Test func anOverlongCompletionOrUnknownEffortIsRefusedBeforeAnything() async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        var spawn = params(rig)
        spawn.completion = String(repeating: "a", count: SessionSpawnParams.maxCompletionBytes + 1)
        await expectCode(.invalidRequest) { try await rig.f.manager.spawnSession(spawn) }
        await expectCode(.invalidRequest) { try await rig.f.manager.spawnSession(params(rig, effort: "turbo")) }
        #expect(await storedPlan(rig) == nil)
    }

    @Test func aSpawnWithModelAndEffortStartsTheChildWithThem() async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        try setHost(rig, #"{"planApproval": "allow"}"#)
        let child = try #require(created(try await rig.f.manager.spawnSession(params(rig, model: "haiku", effort: "low"))))
        #expect(child.agents.first?.settings == AgentSettings(model: "haiku", effort: "low"))
        let digests = try await rig.f.manager.listSessions(for: rig.parent.id).sessions
        #expect(digests.first { $0.id == child.id }?.model == "haiku")
    }

    @Test func anUnknownParentIsNotFound() async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        let missing = SessionID(host: ManagerFixture.host, local: "nope")
        await expectCode(.notFound) { try await rig.f.manager.spawnSession(params(rig, from: missing)) }
        await expectCode(.notFound) { try await declare(rig, [draft()], from: missing) }
    }

    @Test func aChildCannotSpawnOrPlan() async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        let child = try await rig.f.rootSession(in: rig.project.id, named: "child")
        _ = try await rig.f.store.updateSession(child.id) { $0.parentID = rig.parent.id; $0.spawnGrant = .allow }
        await expectCode(.permissionDenied) { try await rig.f.manager.spawnSession(params(rig, from: child.id)) }
        await expectCode(.permissionDenied) { try await declare(rig, [draft()], from: child.id) }
    }

    // MARK: Answers and revoke

    @Test func anAnswerForAnotherPlanOrAnArchivedSessionIsNotFound() async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        let plan = try await declare(rig, [draft()])
        var other = plan
        other.id = "someone-else"
        await expectCode(.notFound) { try await answer(rig, other, .allow) }
        _ = try await rig.f.manager.archiveSession(SessionArchiveParams(sessionID: rig.parent.id, removeWorktree: false, force: true))
        await expectCode(.notFound) { try await answer(rig, plan, .allow) }
    }

    @Test func aRevokedPlanEndsAndTheAgentIsTold() async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        try scriptTurns(rig)
        let plan = try await declare(rig, [draft()])
        try await answer(rig, plan, .allow)
        let revoked = try await rig.f.manager.revokePlan(rig.parent.id)
        #expect(revoked.plan == nil)
        #expect(await storedPlan(rig) == nil)
        _ = try #require(try await rig.f.fake.waitForStdinLine(containing: "The person ended your plan"))
        await expectCode(.notFound) { try await rig.f.manager.revokePlan(SessionID(host: ManagerFixture.host, local: "nope")) }
    }

    // MARK: Person-only and routing

    @Test func answeringEndingAndSettingPolicyArePersonOnly() {
        let session = SessionID(host: ManagerFixture.host, local: "a")
        #expect(PersonOnly.candidate(.sessionPlanAnswer(SpawnPlanAnswerParams(sessionID: session, planID: "p", answer: .allow))) == .answer)
        #expect(PersonOnly.candidate(.sessionRevokePlan(SessionTarget(sessionID: session))) == .answer)
        #expect(PersonOnly.candidate(.projectSetPlanApproval(ProjectPlanApprovalParams(projectID: ProjectID(host: ManagerFixture.host, local: "p"), value: .allow))) == .answer)
    }

    private func handler(_ rig: Rig) -> RequestHandler {
        RequestHandler(manager: rig.f.manager, store: rig.f.store, agents: rig.f.agents, terminals: rig.f.terminals, hostID: ManagerFixture.host, gate: .test)
    }

    @Test func theHandlerAnswersRevokesAndSetsTheOverride() async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        try scriptTurns(rig)
        let handler = handler(rig)
        let plan = try await declare(rig, [draft()])
        #expect(await handler.handle(.sessionPlanAnswer(SpawnPlanAnswerParams(sessionID: rig.parent.id, planID: plan.id, answer: .allow))) == .accepted)
        guard case .session(let revoked) = await handler.handle(.sessionRevokePlan(SessionTarget(sessionID: rig.parent.id))) else {
            Issue.record("expected a session"); return
        }
        #expect(revoked.plan == nil)
        guard case .project(let project) = await handler.handle(.projectSetPlanApproval(ProjectPlanApprovalParams(projectID: rig.project.id, value: .allow))) else {
            Issue.record("expected a project"); return
        }
        #expect(project.planApproval == .allow)
        guard case .failure(let error) = await handler.handle(.sessionPlanAnswer(SpawnPlanAnswerParams(sessionID: rig.parent.id, planID: plan.id, answer: .deny))) else {
            Issue.record("expected a failure"); return
        }
        #expect(error.code == .notFound)
    }

    @Test func onlyAToolSpawnsOrPlans() async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        guard case .failure(let spawnError) = await handler(rig).handle(.sessionSpawn(params(rig))) else { Issue.record("expected a failure"); return }
        #expect(spawnError.code == .permissionDenied)
        let plan = SessionPlanParams(sessionID: rig.parent.id, summary: "s", mode: .parallel, items: [draft()])
        guard case .failure(let planError) = await handler(rig).handle(.sessionPlan(plan)) else { Issue.record("expected a failure"); return }
        #expect(planError.code == .permissionDenied)
        #expect(await storedPlan(rig) == nil)
    }

    @Test func theNoticeLinesWordEveryPlanEvent() {
        let child = SessionID(host: ManagerFixture.host, local: "c")
        #expect(ChildEvent.planLine(.approved(summary: "s", declared: 2)).contains("start its 2 planned sessions with session_create"))
        #expect(ChildEvent.planLine(.approved(summary: "", declared: 0)) == "The person approved your plan")
        #expect(ChildEvent.planLine(.denied(summary: "s", implicit: 1)).contains("the 1 session you asked for won't start"))
        #expect(ChildEvent.planLine(.revoked(summary: "s")).contains("session_plan"))
        #expect(ChildEvent.planLine(.started(title: "t", child: child, name: "n<x>")).contains("n‹x›"))
        #expect(ChildEvent.planLine(.startFailed(title: "t", reason: "r")) == "Couldn't start “t”: r")
        #expect(SessionManager.approvedByPolicyNotice(SpawnPlan(
            id: "p", summary: "epic", mode: .parallel, items: [SpawnPlanItem(id: "i", title: "a", purpose: "b")], requestedAt: ManagerFixture.now
        )) == "Plan approved by your settings: epic (1 session, parallel)\n- a: b")
    }
}
