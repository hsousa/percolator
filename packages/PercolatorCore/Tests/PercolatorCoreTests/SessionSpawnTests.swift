import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// #699 (ADR 0012): `session.spawn` creates a child session from an agent, gated by a person approval or a budget.
@Suite(.timeLimit(.minutes(1))) struct SessionSpawnTests {
    private struct Rig {
        let f: ManagerFixture
        let clock: ManualClock
        let project: Project
        let parent: Session
    }

    private func rig() async throws -> Rig {
        let clock = ManualClock()
        let f = try await ManagerFixture.make(spawnClock: clock)
        let project = try await f.manager.addProject(path: f.repo.path)
        let parent = try await f.rootSession(in: project.id, named: "epic")
        return Rig(f: f, clock: clock, project: project, parent: parent)
    }

    private func params(_ rig: Rig, from session: SessionID? = nil, prompt: String = "fix the flaky test", provider: ProviderID? = nil, model: String? = nil, effort: String? = nil) -> SessionSpawnParams {
        SessionSpawnParams(sessionID: session ?? rig.parent.id, prompt: prompt, projectRoot: true, provider: provider, model: model, effort: effort)
    }

    /// Starts a spawn and waits until its approval is open.
    private func startSpawn(_ rig: Rig, _ params: SessionSpawnParams) async throws -> (Task<SessionCreated, any Error>, SpawnApprovalRequest) {
        let task = Task { try await rig.f.manager.spawnSession(params) }
        _ = await waitFor { await !rig.f.manager.pendingSpawnApprovals().isEmpty }
        guard let request = await rig.f.manager.pendingSpawnApprovals().last else {
            task.cancel()
            throw ProtocolError(code: .internalError, message: "no approval was raised")
        }
        return (task, request)
    }

    private func answer(_ rig: Rig, _ request: SpawnApprovalRequest, _ answer: SpawnApprovalAnswer) async throws {
        try await rig.f.manager.answerSpawnApproval(SpawnApprovalAnswerParams(requestID: request.id, answer: answer))
    }

    /// A spawn answered with `answer`, for tests that only need the child it makes.
    private func spawn(_ rig: Rig, answer given: SpawnApprovalAnswer = .allow, from session: SessionID? = nil) async throws -> Session {
        let (task, request) = try await startSpawn(rig, params(rig, from: session))
        try await answer(rig, request, given)
        return try await task.value.session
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

    // MARK: Ask path

    @Test func anAllowedSpawnMakesAChildOfTheParentInTheSameProject() async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        let (task, request) = try await startSpawn(rig, params(rig))
        #expect(request.sessionID == rig.parent.id)
        #expect(request.sessionName == "epic")
        #expect(request.promptExcerpt == "fix the flaky test")
        #expect(request.workspace == "the project root")
        try await answer(rig, request, .allow)
        let child = try await task.value.session
        #expect(child.parentID == rig.parent.id)
        #expect(child.projectID == rig.project.id)
        #expect(!child.name.isEmpty)
        #expect(child.agents.first?.provider == rig.parent.agents.first?.provider)
        #expect(await rig.f.store.session(rig.parent.id)?.spawnBudget == SpawnBudget(max: 5, spent: 1))
        #expect(await rig.f.manager.pendingSpawnApprovals().isEmpty)
    }

    @Test func theApprovalWordsTheWorkspaceFromTheBase() async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        let task = Task { try await rig.f.manager.spawnSession(SessionSpawnParams(sessionID: rig.parent.id, prompt: "x", base: "release/1.0")) }
        _ = await waitFor { await !rig.f.manager.pendingSpawnApprovals().isEmpty }
        let request = try #require(await rig.f.manager.pendingSpawnApprovals().first)
        #expect(request.workspace == "a new worktree off “release/1.0”")
        try await answer(rig, request, .deny)
        _ = try? await task.value
    }

    @Test func aDeniedSpawnCreatesNothing() async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        let (task, request) = try await startSpawn(rig, params(rig))
        try await answer(rig, request, .deny)
        await expectCode(.personDenied) { try await task.value }
        #expect(await rig.f.allSessions().map(\.id) == [rig.parent.id])
        #expect(await rig.f.store.session(rig.parent.id)?.spawnBudget == nil)
    }

    @Test func anUnansweredApprovalExpiresAndRefuses() async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        var events = rig.f.hub.subscribe().makeAsyncIterator()
        let (task, request) = try await startSpawn(rig, params(rig))
        await rig.clock.waitForSleepers()
        rig.clock.advance(by: SpawnApprovals.lifetime)
        await expectCode(.personDenied) { try await task.value }
        #expect(await rig.f.allSessions().count == 1)
        var sawRequested = false, sawResolved = false
        while let event = await events.next()?.event {
            if case .spawnApprovalRequested(let asked) = event, asked.id == request.id { sawRequested = true }
            if case .spawnApprovalResolved(let id) = event, id == request.id { sawResolved = true; break }
        }
        #expect(sawRequested && sawResolved)
        #expect(await rig.f.manager.pendingSpawnApprovals().isEmpty)
    }

    @Test func aLateAnswerIsNotFound() async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        let (task, request) = try await startSpawn(rig, params(rig))
        try await answer(rig, request, .deny)
        _ = try? await task.value
        await expectCode(.notFound) { try await answer(rig, request, .allow) }
    }

    @Test func aCancelledSpawnEndsItsApproval() async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        let (task, _) = try await startSpawn(rig, params(rig))
        task.cancel()
        await expectCode(.personDenied) { try await task.value }
        #expect(await waitFor { await rig.f.manager.pendingSpawnApprovals().isEmpty })
    }

    @Test func aParentArchivedWhileAskingGetsNoChild() async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        let (task, request) = try await startSpawn(rig, params(rig))
        _ = try await rig.f.manager.archiveSession(SessionArchiveParams(sessionID: rig.parent.id, removeWorktree: false, force: false))
        try await answer(rig, request, .allow)
        await expectCode(.invalidRequest) { try await task.value }
        #expect(await rig.f.allSessions().count == 1)
    }

    @Test func tooManyOpenApprovalsForOneSessionAreRefusedAtOnce() async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        var tasks: [Task<SessionCreated, any Error>] = []
        for _ in 0..<SpawnApprovals.maxPendingPerSession {
            tasks.append(Task { try await rig.f.manager.spawnSession(params(rig)) })
        }
        _ = await waitFor { await rig.f.manager.pendingSpawnApprovals().count == SpawnApprovals.maxPendingPerSession }
        await expectCode(.personDenied) { try await rig.f.manager.spawnSession(params(rig)) }
        for request in await rig.f.manager.pendingSpawnApprovals() { try await answer(rig, request, .deny) }
        for task in tasks { _ = try? await task.value }
    }

    // MARK: Completion callback (#943)

    @Test func aCompletionRequestReachesTheChildAsASessionReportInstruction() async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        try rig.f.fake.enqueue(FakeLine.textTurn(reply: "On it"))
        var spawn = params(rig)
        spawn.completion = "include the PR number"
        let (task, request) = try await startSpawn(rig, spawn)
        try await answer(rig, request, .allow)
        _ = try await task.value
        let line = try #require(try await rig.f.fake.waitForStdinLine(containing: "fix the flaky test"))
        #expect(line.contains("session_report"))
        #expect(line.contains("include the PR number"))
    }

    @Test func noCompletionRequestLeavesTheChildsPromptAsTyped() async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        try rig.f.fake.enqueue(FakeLine.textTurn(reply: "On it"))
        let (task, request) = try await startSpawn(rig, params(rig))
        try await answer(rig, request, .allow)
        _ = try await task.value
        let line = try #require(try await rig.f.fake.waitForStdinLine(containing: "fix the flaky test"))
        #expect(!line.contains("session_report"))
    }

    @Test func theCompletionRequestDoesNotChangeTheChildsName() async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        try rig.f.fake.enqueue(FakeLine.textTurn(reply: "On it"))
        var spawn = params(rig)
        spawn.completion = "include the PR number"
        let (task, request) = try await startSpawn(rig, spawn)
        try await answer(rig, request, .allow)
        let child = try await task.value.session
        #expect(child.name == "fix the flaky test")
    }

    @Test func anOverlongCompletionIsRefusedBeforeAsking() async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        var spawn = params(rig)
        spawn.completion = String(repeating: "a", count: SessionSpawnParams.maxCompletionBytes + 1)
        await expectCode(.invalidRequest) { try await rig.f.manager.spawnSession(spawn) }
        #expect(await rig.f.manager.pendingSpawnApprovals().isEmpty)
    }

    @Test func theExcerptIsOneLineWithoutHiddenCharactersAndCapped() async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        let prompt = "line one\n\u{202E}line\ttwo\u{200B}" + String(repeating: "x", count: 600)
        let (task, request) = try await startSpawn(rig, params(rig, prompt: prompt))
        #expect(!request.promptExcerpt.contains("\n") && !request.promptExcerpt.contains("\u{202E}") && !request.promptExcerpt.contains("\u{200B}"))
        #expect(request.promptExcerpt.hasPrefix("line one line two"))
        #expect(request.promptExcerpt.count == SpawnApprovalRequest.maxExcerptLength)
        try await answer(rig, request, .deny)
        _ = try? await task.value
    }

    @Test(arguments: ["", "  \n ", String(repeating: "a", count: SessionSpawnParams.maxPromptBytes + 1)])
    func anEmptyOrHugePromptIsRefusedBeforeAsking(prompt: String) async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        await expectCode(.invalidRequest) { try await rig.f.manager.spawnSession(params(rig, prompt: prompt)) }
        #expect(await rig.f.manager.pendingSpawnApprovals().isEmpty)
    }

    @Test func anUnknownParentIsNotFound() async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        let missing = SessionID(host: ManagerFixture.host, local: "nope")
        await expectCode(.notFound) { try await rig.f.manager.spawnSession(params(rig, from: missing)) }
    }

    // MARK: Budget path

    /// Sets the host's `sessions.spawnBudget` in the global config the rig loads.
    private func setHostBudget(_ rig: Rig, _ total: Int) throws {
        let text = try String(contentsOf: rig.f.paths.configFile, encoding: .utf8)
        try text.replacingOccurrences(of: "{", with: #"{"sessions": {"spawnBudget": \#(total)}, "#, options: [], range: text.range(of: "{"))
            .write(to: rig.f.paths.configFile, atomically: true, encoding: .utf8)
    }

    @Test func anAllowSpawnsThisChildAndLaterOnesAskNothing() async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        let first = try await spawn(rig)
        #expect(first.parentID == rig.parent.id)
        #expect(await rig.f.store.session(rig.parent.id)?.spawnBudget == SpawnBudget(max: 5, spent: 1))
        // No approval is raised from here: the call itself returns.
        let second = try await rig.f.manager.spawnSession(params(rig)).session
        #expect(second.parentID == rig.parent.id)
        #expect(await rig.f.store.session(rig.parent.id)?.spawnBudget?.spent == 2)
        #expect(await rig.f.manager.pendingSpawnApprovals().isEmpty)
    }

    @Test func theBudgetIsTheHostSetting() async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        try setHostBudget(rig, 2)
        _ = try await spawn(rig)
        #expect(await rig.f.store.session(rig.parent.id)?.spawnBudget == SpawnBudget(max: 2, spent: 1))
    }

    @Test(arguments: [(0, 1), (500, SpawnBudget.ceiling)])
    func aHostSettingOutOfRangeIsClamped(written: Int, stored: Int) async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        try setHostBudget(rig, written)
        _ = try await spawn(rig)
        #expect(await rig.f.store.session(rig.parent.id)?.spawnBudget?.max == stored)
    }

    @Test func everyChildMayRunAtOnceUnderOneBudget() async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        try setHostBudget(rig, 3)
        _ = try await spawn(rig)
        for _ in 0..<2 { _ = try await rig.f.manager.spawnSession(params(rig)) }
        #expect(await rig.f.store.children(of: rig.parent.id).count == 3)
        #expect(await rig.f.store.session(rig.parent.id)?.spawnBudget?.isExhausted == true)
        #expect(await rig.f.manager.pendingSpawnApprovals().isEmpty)
    }

    @Test func theSpawnPastTheBudgetAsksAgainAndAnAllowStartsAFreshOne() async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        try setHostBudget(rig, 1)
        _ = try await spawn(rig)
        let (task, request) = try await startSpawn(rig, params(rig))
        #expect(await rig.f.store.children(of: rig.parent.id).count == 1)
        try await answer(rig, request, .allow)
        let next = try await task.value.session
        #expect(next.parentID == rig.parent.id)
        #expect(await rig.f.store.session(rig.parent.id)?.spawnBudget == SpawnBudget(max: 1, spent: 1))
        #expect(await rig.f.store.children(of: rig.parent.id).count == 2)
    }

    @Test func aDeniedAskPastTheBudgetCreatesNothing() async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        try setHostBudget(rig, 1)
        _ = try await spawn(rig)
        let (task, request) = try await startSpawn(rig, params(rig))
        try await answer(rig, request, .deny)
        await expectCode(.personDenied) { try await task.value }
        #expect(await rig.f.store.children(of: rig.parent.id).count == 1)
    }

    @Test func aDetachedChildStillCountsAgainstTheBudget() async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        let child = try await spawn(rig)
        _ = try await rig.f.store.updateSession(child.id) { $0.parentID = nil }
        let next = try await rig.f.manager.spawnSession(params(rig)).session
        #expect(next.parentID == rig.parent.id)
        #expect(await rig.f.store.session(rig.parent.id)?.spawnBudget?.spent == 2)
    }

    @Test func aStoredBudgetWithMaxConcurrentStillEnforcesMax() async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        let old = try JSONDecoder().decode(SpawnBudget.self, from: Data(#"{"max":2,"maxConcurrent":1,"spent":0}"#.utf8))
        _ = try await rig.f.store.updateSession(rig.parent.id) { $0.spawnBudget = old }
        _ = try await rig.f.manager.spawnSession(params(rig))
        _ = try await rig.f.manager.spawnSession(params(rig))
        #expect(await rig.f.store.children(of: rig.parent.id).count == 2, "the old concurrency limit of 1 no longer applies")
        let (task, request) = try await startSpawn(rig, params(rig))
        try await answer(rig, request, .deny)
        await expectCode(.personDenied) { try await task.value }
    }

    @Test func twoApprovalsAnsweredTogetherStoreOneBudget() async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        let (first, firstRequest) = try await startSpawn(rig, params(rig))
        let second = Task { try await rig.f.manager.spawnSession(params(rig)) }
        _ = await waitFor { await rig.f.manager.pendingSpawnApprovals().count == 2 }
        let secondRequest = try #require(await rig.f.manager.pendingSpawnApprovals().last)
        try await answer(rig, firstRequest, .allow)
        try await answer(rig, secondRequest, .allow)
        _ = try await first.value
        _ = try await second.value
        #expect(await rig.f.store.session(rig.parent.id)?.spawnBudget == SpawnBudget(max: 5, spent: 2))
    }

    @Test func aFailedCreateDoesNotSpendTheBudget() async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        _ = try await spawn(rig)
        await expectCode(.providerUnavailable) {
            try await rig.f.manager.spawnSession(params(rig, provider: ProviderID(rawValue: "no-such-provider")))
        }
        #expect(await rig.f.store.session(rig.parent.id)?.spawnBudget?.spent == 1)
        #expect(await rig.f.store.children(of: rig.parent.id).count == 1)
    }

    // MARK: Model and effort (#938)

    @Test func aSpawnWithModelAndEffortStartsTheChildWithThem() async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        let (task, request) = try await startSpawn(rig, params(rig, model: "haiku", effort: "low"))
        #expect(request.workspace.contains("haiku") && request.workspace.contains("low"))
        try await answer(rig, request, .allow)
        let child = try await task.value.session
        #expect(child.agents.first?.settings == AgentSettings(model: "haiku", effort: "low"))
    }

    @Test func aSpawnWithoutModelOrEffortKeepsTheHostDefault() async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        let child = try await spawn(rig)
        #expect(child.agents.first?.settings == nil)
    }

    @Test func anUnknownEffortIsRefusedBeforeAnyApprovalOrChild() async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        await expectCode(.invalidRequest) { try await rig.f.manager.spawnSession(params(rig, effort: "turbo")) }
        #expect(await rig.f.manager.pendingSpawnApprovals().isEmpty)
        #expect(await rig.f.store.session(rig.parent.id)?.spawnBudget == nil)
        #expect(await rig.f.store.children(of: rig.parent.id).isEmpty)
    }

    @Test func aBlankModelIsRefusedWithoutSpendingTheBudget() async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        _ = try await spawn(rig)
        await expectCode(.invalidRequest) { try await rig.f.manager.spawnSession(params(rig, model: "  ")) }
        #expect(await rig.f.store.session(rig.parent.id)?.spawnBudget?.spent == 1)
        #expect(await rig.f.store.children(of: rig.parent.id).count == 1)
    }

    @Test func theSessionListShowsTheChildsModelAndEffort() async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        let (task, request) = try await startSpawn(rig, params(rig, model: "haiku", effort: "low"))
        try await answer(rig, request, .allow)
        let child = try await task.value.session
        let digests = try await rig.f.manager.listSessions(for: rig.parent.id).sessions
        let digest = try #require(digests.first { $0.id == child.id })
        #expect(digest.model == "haiku" && digest.effort == "low")
        #expect(try #require(digests.first { $0.id == rig.parent.id }).model == nil)
    }

    // MARK: Revoke

    @Test func aRevokedBudgetAsksAgain() async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        _ = try await spawn(rig)
        let revoked = try await rig.f.manager.revokeSpawnBudget(rig.parent.id)
        #expect(revoked.spawnBudget == nil)
        #expect(await rig.f.store.session(rig.parent.id)?.spawnBudget == nil)
        let (task, request) = try await startSpawn(rig, params(rig))
        try await answer(rig, request, .deny)
        await expectCode(.personDenied) { try await task.value }
        #expect(await rig.f.store.children(of: rig.parent.id).count == 1)
    }

    @Test func revokingAnUnknownSessionIsNotFound() async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        await expectCode(.notFound) { try await rig.f.manager.revokeSpawnBudget(SessionID(host: ManagerFixture.host, local: "nope")) }
    }

    // MARK: Review fixes

    @Test func twoConcurrentSpawnsNeverSpendMoreThanTheBudget() async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        try setHostBudget(rig, 2)
        _ = try await spawn(rig)
        // A spawn counted before the other checks the budget makes the other ask the person (#1051): refuse it.
        let refuser = Task {
            _ = await waitFor {
                for request in await rig.f.manager.pendingSpawnApprovals() { try? await answer(rig, request, .deny) }
                return false
            }
        }
        defer { refuser.cancel() }
        let results = await withTaskGroup(of: Bool.self) { group in
            for _ in 0..<2 { group.addTask { (try? await rig.f.manager.spawnSession(params(rig))) != nil } }
            var made = 0
            for await ok in group where ok { made += 1 }
            return made
        }
        #expect(results == 1)
        #expect(await rig.f.store.session(rig.parent.id)?.spawnBudget?.spent == 2)
        #expect(await rig.f.store.children(of: rig.parent.id).count == 2)
    }

    @Test func aToolConnectionThatEndsRefusesItsOpenApproval() async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        let connection = UUID()
        let params = params(rig)
        let task = Task { try await rig.f.manager.spawnSession(params, asker: connection) }
        _ = await waitFor { await !rig.f.manager.pendingSpawnApprovals().isEmpty }
        await rig.f.manager.spawnAskerGone(connection)
        await expectCode(.personDenied) { try await task.value }
        #expect(await rig.f.manager.pendingSpawnApprovals().isEmpty)
        #expect(await rig.f.allSessions().count == 1)
    }

    @Test func revokingABudgetIsPersonOnly() {
        #expect(PersonOnly.candidate(.sessionRevokeSpawnBudget(SessionTarget(sessionID: SessionID(host: ManagerFixture.host, local: "a")))) != nil)
    }

    // MARK: Depth 1

    @Test func aChildCannotSpawnEvenWithABudgetOfItsOwn() async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        let child = try await spawn(rig)
        _ = try await rig.f.store.updateSession(child.id) { $0.spawnBudget = SpawnBudget(max: 5) }
        await expectCode(.permissionDenied) { try await rig.f.manager.spawnSession(params(rig, from: child.id)) }
        #expect(await rig.f.manager.pendingSpawnApprovals().isEmpty)
        #expect(await rig.f.store.children(of: child.id).isEmpty)
    }

    // MARK: Person-only and replay

    @Test func answeringASpawnApprovalIsPersonOnly() {
        let answer = Request.spawnApprovalAnswer(SpawnApprovalAnswerParams(requestID: "r", answer: .allow))
        #expect(PersonOnly.candidate(answer) == .answer)
    }

    @Test func aClientSayingHelloLaterIsToldWhatIsStillOpen() async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        let (task, request) = try await startSpawn(rig, params(rig))
        #expect(await rig.f.manager.pendingSpawnApprovals() == [request])
        try await answer(rig, request, .deny)
        _ = try? await task.value
        #expect(await rig.f.manager.pendingSpawnApprovals().isEmpty)
    }

    // MARK: Routing and edges

    private func handler(_ rig: Rig) -> RequestHandler {
        RequestHandler(manager: rig.f.manager, store: rig.f.store, agents: rig.f.agents, terminals: rig.f.terminals, hostID: ManagerFixture.host, gate: .test)
    }

    @Test func theHandlerAnswersAnApprovalAndRevokesABudget() async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        let handler = handler(rig)
        let (task, request) = try await startSpawn(rig, params(rig))
        let answered = await handler.handle(.spawnApprovalAnswer(SpawnApprovalAnswerParams(requestID: request.id, answer: .allow)))
        #expect(answered == .accepted)
        _ = try await task.value
        #expect(await rig.f.store.session(rig.parent.id)?.spawnBudget != nil)
        guard case .session(let revoked) = await handler.handle(.sessionRevokeSpawnBudget(SessionTarget(sessionID: rig.parent.id))) else {
            Issue.record("expected a session"); return
        }
        #expect(revoked.spawnBudget == nil)
        guard case .failure(let error) = await handler.handle(.spawnApprovalAnswer(SpawnApprovalAnswerParams(requestID: request.id, answer: .deny))) else {
            Issue.record("expected a failure"); return
        }
        #expect(error.code == .notFound)
    }

    @Test func onlyAToolSpawns() async throws {
        let rig = try await rig()
        defer { Task { await stop(rig) } }
        guard case .failure(let error) = await handler(rig).handle(.sessionSpawn(params(rig))) else { Issue.record("expected a failure"); return }
        #expect(error.code == .permissionDenied)
        #expect(await rig.f.manager.pendingSpawnApprovals().isEmpty)
    }

    @Test func anAskFromAnAlreadyCancelledTaskEndsAtOnceWithoutAnEvent() async {
        let events = EventLog()
        let approvals = SpawnApprovals(publish: { await events.add($0) }, clock: ManualClock(), now: { ManagerFixture.now })
        let task = Task { () -> SpawnApprovals.Outcome in
            try? await Task.sleep(for: .seconds(600))  // throws at once: the task is cancelled before it runs on
            return await approvals.ask(session: SessionID(host: ManagerFixture.host, local: "s"), sessionName: "n", promptExcerpt: "p", workspace: "w")
        }
        task.cancel()
        #expect(await task.value == .askerGone)
        #expect(await approvals.pendingRequests().isEmpty)
        #expect(await events.events.isEmpty)
    }

    private actor EventLog {
        private(set) var events: [Event] = []
        func add(_ event: Event) { events.append(event) }
    }
}
