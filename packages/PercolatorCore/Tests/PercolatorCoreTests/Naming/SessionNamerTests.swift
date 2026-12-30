import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// A name generator under the test's control: answers `reply` at once, or (`gated`) waits until `release` and gives up
/// with nil when cancelled.
actor StubGenerator: NameGenerating {
    struct Call: Equatable {
        var task: String
        var instructions: String?
        var model: String
        var account: AccountID?
        var provider: ProviderID = .claude
    }

    private let gated: Bool
    private var reply: GeneratedName?
    private(set) var calls: [Call] = []
    private(set) var cancelled = false
    private var waiter: CheckedContinuation<Void, Never>?
    private var released = false

    init(reply: GeneratedName?, gated: Bool = false) {
        self.reply = reply
        self.gated = gated
    }

    func generate(task: String, instructions: String?, model: String, provider: ProviderID, account: AccountID?) async -> GeneratedName? {
        calls.append(Call(task: task, instructions: instructions, model: model, account: account, provider: provider))
        if gated {
            await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    if released || Task.isCancelled { continuation.resume() } else { waiter = continuation }
                }
            } onCancel: {
                Task { await self.cancel() }
            }
        }
        return Task.isCancelled ? nil : reply
    }

    /// What the next ungated calls answer.
    func answer(_ reply: GeneratedName?) { self.reply = reply }

    func release(with reply: GeneratedName? = nil) {
        if let reply { self.reply = reply }
        released = true
        waiter?.resume()
        waiter = nil
    }

    private func cancel() {
        cancelled = true
        waiter?.resume()
        waiter = nil
    }

    /// Waits until `generate` has been called `count` times (the test's time limit bounds it).
    func waitForCalls(_ count: Int = 1) async {
        while calls.count < count { do { try await Task.sleep(for: .milliseconds(10)) } catch { return } }
    }
}

/// A resolver that answers `title` and records what it was asked.
actor StubResolver: ReferenceResolving {
    struct Call: Equatable {
        var argv: [String]
        var id: String
        var directory: URL
    }

    private let title: String?
    private let issue: ResolvedIssue?
    private(set) var calls: [Call] = []
    /// Every built-in `#N` lookup (`resolveIssue`): the number and where it ran.
    private(set) var issueCalls: [Call] = []

    init(title: String?, issue: ResolvedIssue? = nil) {
        self.title = title
        self.issue = issue
    }

    func resolve(_ argv: [String], id: String, in directory: URL) async -> String? {
        calls.append(Call(argv: argv, id: id, directory: directory))
        return title
    }

    func resolveIssue(_ number: String, in directory: URL) async -> ResolvedIssue? {
        issueCalls.append(Call(argv: [], id: number, directory: directory))
        return issue
    }
}

/// Every rename the namer tried, in order.
actor AttemptLog {
    private(set) var params: [SessionRenameParams] = []
    func record(_ attempt: SessionRenameParams) { params.append(attempt) }
}

@Suite(.timeLimit(.minutes(1))) struct SessionNamerTests {
    static let fixIt = GeneratedName(title: "Fix It", branch: "fix-it")
    private static let commandIssueReference = ##"{"pattern": "(?:^/\\S+\\s+|#)(?<id>\\d+)\\b", "label": "#{id}", "resolve": ["gh", "issue", "view", "{id}"]}"##
    private static let issueReference = ##"{"pattern": "#(?<id>\\d+)\\b", "label": "#{id}", "resolve": ["gh", "issue", "view", "{id}"]}"##

    struct Rig {
        let f: ManagerFixture
        let project: Project
        let generator: StubGenerator
        let resolver: StubResolver
        let namer: SessionNamer

        let attempts = AttemptLog()

        init(
            reply: GeneratedName? = SessionNamerTests.fixIt, gated: Bool = false, resolved: String? = nil, issue: ResolvedIssue? = nil,
            localConfig: String? = nil, busyRetries: Int = SessionNamer.defaultBusyRetries, onDevice: (any NameGenerating)? = nil,
            upsertWindow: Duration = StateStore.defaultUpsertWindow
        ) async throws {
            f = try await ManagerFixture.make(upsertWindow: upsertWindow)
            if let localConfig {
                try localConfig.write(to: f.repo.appending(path: ".percolator.local.json"), atomically: true, encoding: .utf8)
            }
            let added = try await f.manager.addProject(path: f.repo.path)
            // A local file's `resolve` argv runs only once approved (#517): the person trusted it.
            let trust = try await f.manager.projectTrust(ProjectTrustTarget(projectID: added.id))
            project = if trust.hash != nil {
                try await f.manager.setProjectTrust(SetTrustParams(projectID: added.id, hash: trust.hash))
            } else {
                added
            }
            generator = StubGenerator(reply: reply, gated: gated)
            resolver = StubResolver(title: resolved, issue: issue)
            let attempts = attempts
            // With `onDevice`, routed as the daemon does: `apple` there, every other model to `generator`.
            let stub = generator
            let routed: any NameGenerating = onDevice.map { NameGeneratorRouter(onDevice: $0, fallback: stub) } ?? stub
            namer = SessionNamer(
                manager: f.manager, generator: routed, resolver: resolver, busyRetries: busyRetries, busyRetryDelay: .milliseconds(20),
                onAttempt: { await attempts.record($0) }
            )
            await f.manager.setNamer(namer)
        }

        /// A worktree session named `placeholder` (branch `placeholder`), marked as waiting for its name.
        func pendingSession(workspace: WorkspaceRequest = .newWorktree(branch: nil, baseRef: nil)) async throws -> Session {
            let session = try await f.manager.createSession(SessionCreateParams(projectID: project.id, name: "placeholder", workspace: workspace)).session
            return try await f.store.updateSession(session.id) { $0.namePending = true }
        }

        func stored(_ id: SessionID) async throws -> Session {
            try #require(await f.store.session(id))
        }

        func branchExists(_ branch: String) async throws -> Bool {
            try await WorktreeService().branchExists(repository: f.repo, branch: branch)
        }
    }

    private static func branchOf(_ session: Session) -> String? {
        guard case let .worktree(_, branch, _, _) = session.workspace else { return nil }
        return branch
    }

    // MARK: Agents (#1621)

    private static func agent(titled title: String?, in r: Rig) async throws -> (SessionID, AgentID) {
        let session = try await r.f.manager.createSession(SessionCreateParams(projectID: r.project.id, name: "typed", workspace: .root)).session
        try await r.f.store.updateSession(session.id) { $0.agents[0].title = title }
        return (session.id, session.agents[0].id)
    }

    @Test func anAgentsExcerptIsReplacedByAGeneratedTitleAndTheSessionKeepsItsName() async throws {
        let r = try await Rig()
        defer { r.f.temp.remove() }
        let prompt = "fix the flaky sync"
        let (session, agent) = try await Self.agent(titled: SessionManager.agentTitle(from: prompt), in: r)
        await r.namer.start(agent: agent, prompt: prompt)
        await r.namer.waitForIdle()
        let stored = try await r.stored(session)
        #expect(stored.agents[0].title == "Fix It" && stored.agents[0].name == nil && stored.name == "typed")
        #expect(await r.generator.calls.map(\.task) == [prompt])
    }

    @Test func aTitleThatChangedMeanwhileWins() async throws {
        let r = try await Rig(gated: true)
        defer { r.f.temp.remove() }
        let prompt = "fix the flaky sync"
        let (session, agent) = try await Self.agent(titled: SessionManager.agentTitle(from: prompt), in: r)
        await r.namer.start(agent: agent, prompt: prompt)
        await r.generator.waitForCalls()
        try await r.f.store.updateSession(session) { $0.agents[0].title = "Another" }
        await r.generator.release()
        await r.namer.waitForIdle()
        #expect(try await r.stored(session).agents[0].title == "Another")
    }

    @Test func noAnswerABareCommandOrNamingOffKeepsTheExcerpt() async throws {
        for (prompt, reply, config) in [
            ("fix the flaky sync", nil, nil), ("/ptr:issue 596", Self.fixIt, nil), ("implement #50", Self.fixIt, nil),
            ("fix the flaky sync", Self.fixIt, #"{"sessions": {"autoName": {"enabled": false}}}"#),
        ] as [(String, GeneratedName?, String?)] {
            let r = try await Rig(reply: reply, localConfig: config)
            let excerpt = SessionManager.agentTitle(from: prompt)
            let (session, agent) = try await Self.agent(titled: excerpt, in: r)
            await r.namer.start(agent: agent, prompt: prompt)
            await r.namer.waitForIdle()
            #expect(try await r.stored(session).agents[0].title == excerpt, "\(prompt)")
            #expect(await r.generator.calls.isEmpty == (reply != nil))
            r.f.temp.remove()
        }
    }

    /// The session's first agent is about the same prompt: one naming names both.
    @Test func aSessionsGeneratedNameNamesTheAgentStillCalledLikeIt() async throws {
        let r = try await Rig()
        defer { r.f.temp.remove() }
        let session = try await r.pendingSession()
        try await r.f.store.updateSession(session.id) { $0.agents[0].title = $0.name }
        await r.namer.start(session: session.id, prompt: "fix the flaky sync", match: nil, renameBranch: false)
        await r.namer.waitForIdle()
        #expect(try await r.stored(session.id).agents[0].title == "Fix It")
        #expect(await r.generator.calls.count == 1)
    }

    // MARK: Applying the name

    @Test(.timeLimit(.minutes(1)))
    func theGeneratedTitleAndBranchAreAppliedAndPendingCleared() async throws {
        let r = try await Rig()
        defer { r.f.temp.remove() }
        let session = try await r.pendingSession()
        var events = r.f.hub.subscribe().makeAsyncIterator()

        await r.namer.start(session: session.id, prompt: "fix the flaky sync", match: nil, renameBranch: true)
        await r.namer.waitForIdle()

        let stored = try await r.stored(session.id)
        #expect(stored.name == "Fix It")
        #expect(Self.branchOf(stored) == "fix-it")
        #expect(stored.namePending == nil)
        #expect(try await r.branchExists("fix-it"))
        #expect(try await !r.branchExists("placeholder"))
        #expect(await r.generator.calls == [StubGenerator.Call(task: "fix the flaky sync", instructions: nil, model: "apple", account: nil)])
        // One upsert carries the name, the branch and the cleared flag together.
        guard case let .sessionUpserted(published) = try #require(await events.next()).event else { Issue.record("expected session.upserted"); return }
        #expect(published == stored)
    }

    @Test(.timeLimit(.minutes(1)))
    func theConfiguredModelInstructionsAndAccountReachTheGenerator() async throws {
        let r = try await Rig()
        defer { r.f.temp.remove() }
        // Instructions are global-only: written to the global config next to the fixture's claude settings.
        let global = try String(contentsOf: r.f.paths.configFile, encoding: .utf8)
        let withNaming = global.replacingOccurrences(
            of: #"{"claude":"#, with: #"{"sessions": {"autoName": {"model": "sonnet", "instructions": "Short."}}, "claude":"#
        )
        try withNaming.write(to: r.f.paths.configFile, atomically: true, encoding: .utf8)
        let account = try await r.f.accounts.create(label: "Work")
        let created = try await r.f.manager.createSession(
            SessionCreateParams(projectID: r.project.id, name: "placeholder", workspace: .root, accountID: account.id)
        ).session
        _ = try await r.f.store.updateSession(created.id) { $0.namePending = true }

        await r.namer.start(session: created.id, prompt: "fix it", match: nil, renameBranch: false)
        await r.namer.waitForIdle()
        #expect(await r.generator.calls == [StubGenerator.Call(task: "fix it", instructions: "Short.", model: "sonnet", account: account.id)])
        #expect(try await r.stored(created.id).name == "Fix It")
    }

    /// The session's first agent's provider reaches the generator.
    @Test(.timeLimit(.minutes(1)))
    func theSessionsProviderReachesTheGenerator() async throws {
        let r = try await Rig()
        defer { r.f.temp.remove() }
        let session = try await r.pendingSession()
        _ = try await r.f.store.updateSession(session.id) { $0.agents[0].provider = .codex }
        await r.namer.start(session: session.id, prompt: "fix it", match: nil, renameBranch: false)
        await r.namer.waitForIdle()
        #expect(await r.generator.calls.map(\.provider) == [.codex])
    }

    /// An agent stored without a provider (older state) is Claude's, whatever the project's default says now.
    @Test(.timeLimit(.minutes(1)))
    func anAgentWithoutAProviderReachesTheGeneratorAsClaude() async throws {
        let r = try await Rig()
        defer { r.f.temp.remove() }
        let session = try await r.pendingSession()
        _ = try await r.f.store.updateSession(session.id) { $0.agents[0].provider = nil }
        _ = try await r.f.store.updateProject(r.project.id) { $0.defaultProvider = .codex }
        #expect(await r.f.store.session(session.id)?.agents[0].provider == nil)
        await r.namer.start(session: session.id, prompt: "fix it", match: nil, renameBranch: false)
        await r.namer.waitForIdle()
        #expect(await r.generator.calls.map(\.provider) == [.claude])
    }

    @Test(.timeLimit(.minutes(1)))
    func noAnswerKeepsThePlaceholderAndClearsPending() async throws {
        let r = try await Rig(reply: nil)
        defer { r.f.temp.remove() }
        let session = try await r.pendingSession()
        await r.namer.start(session: session.id, prompt: "fix the flaky sync", match: nil, renameBranch: true)
        await r.namer.waitForIdle()
        let stored = try await r.stored(session.id)
        #expect(stored.name == "placeholder")
        #expect(Self.branchOf(stored) == "placeholder")
        #expect(stored.namePending == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func withoutRenameBranchOnlyTheTitleChanges() async throws {
        let r = try await Rig()
        defer { r.f.temp.remove() }
        let session = try await r.pendingSession()
        await r.namer.start(session: session.id, prompt: "fix", match: nil, renameBranch: false)
        await r.namer.waitForIdle()
        let stored = try await r.stored(session.id)
        #expect(stored.name == "Fix It")
        #expect(Self.branchOf(stored) == "placeholder")
        #expect(try await r.branchExists("placeholder"))
        #expect(try await !r.branchExists("fix-it"))
    }

    @Test(.timeLimit(.minutes(1)))
    func aGeneratedBranchGetsThePrefixAndASuffixWhenTaken() async throws {
        let r = try await Rig(localConfig: #"{"worktrees": {"branchPrefix": "hs/"}}"#)
        defer { r.f.temp.remove() }
        _ = try await GitFixture.git(["branch", "hs/fix-it"], in: r.f.repo)
        let session = try await r.pendingSession()
        await r.namer.start(session: session.id, prompt: "fix", match: nil, renameBranch: true)
        await r.namer.waitForIdle()
        #expect(Self.branchOf(try await r.stored(session.id)) == "hs/fix-it-2")
    }

    @Test(.timeLimit(.minutes(1)))
    func aRefusedBranchStillAppliesTheTitle() async throws {
        let r = try await Rig()
        defer { r.f.temp.remove() }
        await r.f.manager.setMaxBranchSuffixForTesting(1)
        _ = try await GitFixture.git(["branch", "fix-it"], in: r.f.repo)
        let session = try await r.pendingSession()
        await r.namer.start(session: session.id, prompt: "fix", match: nil, renameBranch: true)
        await r.namer.waitForIdle()
        let stored = try await r.stored(session.id)
        #expect(stored.name == "Fix It")
        #expect(Self.branchOf(stored) == "placeholder")
        #expect(stored.namePending == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func aBranchRaceBetweenTheCheckAndTheRenameStillAppliesTheTitle() async throws {
        let r = try await Rig()
        defer { r.f.temp.remove() }
        await r.f.manager.setMaxBranchSuffixForTesting(1)
        let repo = r.f.repo
        // Someone creates the branch right before git renames to it.
        await r.f.manager.setBeforeBranchRenameForTesting { name in _ = try? await GitFixture.git(["branch", name], in: repo) }
        let session = try await r.pendingSession()
        await r.namer.start(session: session.id, prompt: "fix", match: nil, renameBranch: true)
        await r.namer.waitForIdle()
        let stored = try await r.stored(session.id)
        #expect(stored.name == "Fix It")
        #expect(Self.branchOf(stored) == "placeholder")
    }

    @Test(.timeLimit(.minutes(1)))
    func aGeneratedTitleIsNeverRefusedForLength() async throws {
        let long = GeneratedName(title: String(repeating: "Word ", count: 12).trimmingCharacters(in: .whitespaces), branch: "long")
        let r = try await Rig(reply: long)
        defer { r.f.temp.remove() }
        let session = try await r.pendingSession(workspace: .root)
        await r.namer.start(session: session.id, prompt: "x", match: nil, renameBranch: false)
        await r.namer.waitForIdle()
        #expect(try await r.stored(session.id).name == long.title)
    }

    // MARK: References

    @Test(.timeLimit(.minutes(1)))
    func aResolvedReferenceIsTheTaskAndTheLabelAndIDAreKept() async throws {
        let config = #"{"sessions": {"autoName": {"references": [\#(Self.issueReference)]}}}"#
        let r = try await Rig(resolved: "Sync drops edits on reconnect", localConfig: config)
        defer { r.f.temp.remove() }
        let session = try await r.pendingSession()
        let references = await r.f.manager.configs.config(for: r.project).autoName.references
        let match = try #require(ReferenceMatcher.match("look at #209 please", references: references))

        await r.namer.start(session: session.id, prompt: "look at #209 please", match: match, renameBranch: true)
        await r.namer.waitForIdle()
        let worktree = try #require({ () -> String? in
            if case let .worktree(path, _, _, _) = session.workspace { return path }
            return nil
        }())
        #expect(await r.resolver.calls == [StubResolver.Call(
            argv: ["gh", "issue", "view", "{id}"], id: "209", directory: URL(fileURLWithPath: worktree, isDirectory: true)
        )])
        #expect(await r.generator.calls.map(\.task) == ["Sync drops edits on reconnect"])
        let stored = try await r.stored(session.id)
        #expect(stored.name == "Fix It (#209)")
        #expect(Self.branchOf(stored) == "209-fix-it")
    }

    @Test(.timeLimit(.minutes(1)))
    func aFailedResolverFallsBackToTheRemainder() async throws {
        let config = #"{"sessions": {"autoName": {"references": [\#(Self.issueReference)]}}}"#
        let r = try await Rig(resolved: nil, localConfig: config)
        defer { r.f.temp.remove() }
        let session = try await r.pendingSession()
        let references = await r.f.manager.configs.config(for: r.project).autoName.references
        let match = try #require(ReferenceMatcher.match("look at #209 please", references: references))
        await r.namer.start(session: session.id, prompt: "look at #209 please", match: match, renameBranch: true)
        await r.namer.waitForIdle()
        #expect(await r.resolver.calls.count == 1)
        #expect(await r.generator.calls.map(\.task) == ["look at please"])
    }

    @Test(.timeLimit(.minutes(1)))
    func aReferenceOnlyPromptWithAFailedResolverKeepsIssueLabel() async throws {
        let config = #"{"sessions": {"autoName": {"references": [\#(Self.commandIssueReference)]}}}"#
        let r = try await Rig(resolved: nil, localConfig: config)
        defer { r.f.temp.remove() }
        let references = await r.f.manager.configs.config(for: r.project).autoName.references
        for prompt in ["#209", "/ptr:issue 209", "/ptr:issue #209"] {
            let session = try await r.pendingSession(workspace: .root)
            let match = try #require(ReferenceMatcher.match(prompt, references: references), "\(prompt)")
            await r.namer.start(session: session.id, prompt: prompt, match: match, renameBranch: false)
            await r.namer.waitForIdle()
            // Nothing left to name once the reference (and the command) is gone: no one-shot, the placeholder stays.
            #expect(try await r.stored(session.id).name == "placeholder", "\(prompt)")
            #expect(try await r.stored(session.id).namePending == nil, "\(prompt)")
        }
        #expect(await r.resolver.calls.count == 3)
        #expect(await r.generator.calls.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func aCommandAndReferenceWithTextNameTheTextOnly() async throws {
        let config = #"{"sessions": {"autoName": {"references": [\#(Self.commandIssueReference)]}}}"#
        let r = try await Rig(resolved: nil, localConfig: config)
        defer { r.f.temp.remove() }
        let session = try await r.pendingSession(workspace: .root)
        let references = await r.f.manager.configs.config(for: r.project).autoName.references
        let prompt = "/ptr:issue 209 and fix the flaky sync"
        let match = try #require(ReferenceMatcher.match(prompt, references: references))
        await r.namer.start(session: session.id, prompt: prompt, match: match, renameBranch: false)
        await r.namer.waitForIdle()
        #expect(await r.generator.calls.map(\.task) == ["and fix the flaky sync"])
    }

    @Test(.timeLimit(.minutes(1)))
    func aLimitedAgentLaunchesNoOneShot() async throws {
        let r = try await Rig(localConfig: #"{"sessions": {"autoName": {"model": ["haiku", "cheapest"]}}}"#)
        defer { r.f.temp.remove() }
        let session = try await r.pendingSession()
        _ = try await r.f.store.updateSession(session.id) { session in
            session.agents[0].limit = AgentLimit(kind: .session, resetsAt: Date().addingTimeInterval(3600))
        }
        await r.namer.start(session: session.id, prompt: "fix the flaky sync", match: nil, renameBranch: true)
        await r.namer.waitForIdle()
        #expect(await r.generator.calls.isEmpty)
        #expect(try await r.stored(session.id).name == "placeholder")
        #expect(try await r.stored(session.id).namePending == nil)
    }

    /// Only `apple` entries are tried for a limited agent: with the default list the generator sees just that one.
    @Test(.timeLimit(.minutes(1)))
    func aLimitedAgentStillTriesOnlyApple() async throws {
        let r = try await Rig(reply: nil)
        defer { r.f.temp.remove() }
        let session = try await r.pendingSession()
        _ = try await r.f.store.updateSession(session.id) { session in
            session.agents[0].limit = AgentLimit(kind: .session, resetsAt: Date().addingTimeInterval(3600))
        }
        await r.namer.start(session: session.id, prompt: "fix the flaky sync", match: nil, renameBranch: true)
        await r.namer.waitForIdle()
        #expect(await r.generator.calls.map(\.model) == ["apple"])
    }

    @Test(.timeLimit(.minutes(1)))
    func aReferenceWithoutAResolverNeverRunsOne() async throws {
        let config = ##"{"sessions": {"autoName": {"references": [{"pattern": "#(?<id>\\d+)\\b", "label": "#{id}"}]}}}"##
        let r = try await Rig(resolved: "never", localConfig: config)
        defer { r.f.temp.remove() }
        let session = try await r.pendingSession()
        let references = await r.f.manager.configs.config(for: r.project).autoName.references
        let match = try #require(ReferenceMatcher.match("fix #12 now", references: references))
        await r.namer.start(session: session.id, prompt: "fix #12 now", match: match, renameBranch: false)
        await r.namer.waitForIdle()
        #expect(await r.resolver.calls.isEmpty)
        #expect(await r.generator.calls.map(\.task) == ["fix now"])
        #expect(try await r.stored(session.id).name == "Fix It (#12)")
    }

    /// A committed `.percolator.json` resolver is a command from the repo: untrusted, it is dropped from the config the
    /// namer reads, so it never runs (the pattern itself still matches).
    @Test(.timeLimit(.minutes(1)))
    func anUntrustedRepoResolverNeverRuns() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try #"{"sessions": {"autoName": {"references": [\#(Self.issueReference)]}}}"#
            .write(to: f.repo.appending(path: ".percolator.json"), atomically: true, encoding: .utf8)
        try await GitFixture.commitAll("config", in: f.repo)
        let project = try await f.manager.addProject(path: f.repo.path)
        let references = await f.manager.configs.config(for: project).autoName.references
        let match = try #require(ReferenceMatcher.match("fix #7", references: references))
        #expect(match.reference.resolve == nil)
        let resolver = StubResolver(title: "never")
        let namer = SessionNamer(manager: f.manager, generator: StubGenerator(reply: Self.fixIt), resolver: resolver)
        let session = try await f.manager.createSession(SessionCreateParams(projectID: project.id, name: "p", workspace: .root)).session
        _ = try await f.store.updateSession(session.id) { $0.namePending = true }
        await namer.start(session: session.id, prompt: "fix #7", match: match, renameBranch: false)
        await namer.waitForIdle()
        #expect(await resolver.calls.isEmpty)
    }

    // MARK: Races

    @Test(.timeLimit(.minutes(1)))
    func aManualRenameWhileWaitingWins() async throws {
        let r = try await Rig(gated: true)
        defer { r.f.temp.remove() }
        let session = try await r.pendingSession()
        await r.namer.start(session: session.id, prompt: "fix", match: nil, renameBranch: true)
        await r.generator.waitForCalls()
        _ = try await r.f.manager.renameSession(SessionRenameParams(sessionID: session.id, name: "Mine"))
        // The rename stops the generator (its answer would be dropped anyway).
        await r.namer.waitForIdle()
        #expect(await r.generator.cancelled)
        let stored = try await r.stored(session.id)
        #expect(stored.name == "Mine")
        #expect(Self.branchOf(stored) == "placeholder")
        #expect(stored.namePending == nil)
    }

    /// The answer arrives after the person's rename (nothing cancelled it): it is dropped, not applied over their name.
    @Test(.timeLimit(.minutes(1)))
    func aLateAnswerAfterAManualRenameIsDropped() async throws {
        let r = try await Rig(gated: true)
        defer { r.f.temp.remove() }
        let session = try await r.pendingSession()
        await r.namer.start(session: session.id, prompt: "fix", match: nil, renameBranch: true)
        await r.generator.waitForCalls()
        // The rename itself, without the request path's cancel.
        _ = try await r.f.manager.renameSession(SessionRenameParams(sessionID: session.id, name: "Mine"), origin: .request)
        await r.generator.release()
        await r.namer.waitForIdle()
        #expect(await !r.generator.cancelled)
        let stored = try await r.stored(session.id)
        #expect(stored.name == "Mine")
        #expect(Self.branchOf(stored) == "placeholder")
        #expect(try await !r.branchExists("fix-it"))
        #expect(stored.namePending == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func archivingWhileWaitingAppliesNothingAndResurrectsNothing() async throws {
        let r = try await Rig(gated: true)
        defer { r.f.temp.remove() }
        let session = try await r.pendingSession()
        await r.namer.start(session: session.id, prompt: "fix", match: nil, renameBranch: true)
        await r.generator.waitForCalls()
        _ = try await r.f.manager.archiveSession(SessionArchiveParams(sessionID: session.id, removeWorktree: true, force: true))
        await r.generator.release()
        await r.namer.waitForIdle()
        let stored = try await r.stored(session.id)
        #expect(stored.status == .archived)
        #expect(stored.name == "placeholder")
        #expect(try await !r.branchExists("fix-it"))
    }

    /// Archiving stops the real one-shot at once (its process group is killed), not after its 30 s timeout.
    @Test(.timeLimit(.minutes(1)))
    func archivingKillsTheOneShotInFlight() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let pidFile = f.temp.url.appending(path: "oneshot.pid")
        let childFile = f.temp.url.appending(path: "oneshot.child")
        let script = f.temp.url.appending(path: "slow-claude")
        try FakeExecutable.install("""
        #!/bin/sh
        echo $$ > "${0%/*}/oneshot.pid"
        sleep 60 & echo $! > "${0%/*}/oneshot.child.tmp" && mv "${0%/*}/oneshot.child.tmp" "${0%/*}/oneshot.child"; wait
        """, at: script) // rename: `oneshot.child` exists only once the pid is complete (#624)
        let config = ResolvedConfig(try JSONDecoder().decode(PercolatorConfig.self, from: Data(#"{"claude": {"binaryPath": "\#(script.path)"}}"#.utf8)))
        let home = f.temp.url.path
        let oneShot = ProviderNameGenerator(
            accounts: f.accounts, catalog: { _ in [] }, config: { config }, environment: { ["PATH": "/usr/bin:/bin", "HOME": home] }, home: f.paths.root,
            registry: f.registry
        )
        let namer = SessionNamer(manager: f.manager, generator: oneShot, resolver: StubResolver(title: nil))
        await f.manager.setNamer(namer)
        let project = try await f.manager.addProject(path: f.repo.path)
        let created = try await f.manager.createSession(SessionCreateParams(projectID: project.id, name: "placeholder", workspace: .root)).session
        _ = try await f.store.updateSession(created.id) { $0.namePending = true }

        await namer.start(session: created.id, prompt: "fix", match: nil, renameBranch: false)
        _ = await waitFor { FileManager.default.fileExists(atPath: childFile.path) }
        let pid = try #require(pid_t(try String(contentsOf: pidFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
        let child = try #require(pid_t(try String(contentsOf: childFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))

        let started = ContinuousClock.now
        let archived = try await f.manager.archiveSession(SessionArchiveParams(sessionID: created.id, removeWorktree: false, force: false))
        #expect(archived.status == .archived)
        await namer.waitForIdle()
        #expect(ContinuousClock.now - started < TestTiming.prompt)
        await ProviderNameGeneratorTests.expectGone(pid)
        await ProviderNameGeneratorTests.expectGone(child)
        #expect(f.registry.live.isEmpty)
        let stored = try #require(await f.store.session(created.id))
        #expect(stored.status == .archived)
        #expect(stored.name == "placeholder")
        #expect(stored.namePending == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func aSessionThatIsGoneIsSkipped() async throws {
        let r = try await Rig()
        defer { r.f.temp.remove() }
        await r.namer.start(session: SessionID(host: ManagerFixture.host), prompt: "fix", match: nil, renameBranch: true)
        await r.namer.waitForIdle()
        #expect(await r.generator.calls.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func aSessionNoLongerPendingIsSkipped() async throws {
        let r = try await Rig()
        defer { r.f.temp.remove() }
        let session = try await r.f.manager.createSession(SessionCreateParams(projectID: r.project.id, name: "kept", workspace: .root)).session
        await r.namer.start(session: session.id, prompt: "fix", match: nil, renameBranch: false)
        await r.namer.waitForIdle()
        #expect(await r.generator.calls.isEmpty)
        #expect(try await r.stored(session.id).name == "kept")
    }

    @Test(.timeLimit(.minutes(1)))
    func aBusySessionIsWaitedForThenRenamed() async throws {
        let r = try await Rig(gated: true)
        defer { r.f.temp.remove() }
        let session = try await r.pendingSession()
        await r.namer.start(session: session.id, prompt: "fix", match: nil, renameBranch: true)
        await r.generator.waitForCalls()
        // Another operation holds the session when the answer arrives.
        try await r.f.manager.beginOperation(on: session.id)
        await r.generator.release()
        try await Task.sleep(for: .milliseconds(200))
        #expect(try await r.stored(session.id).name == "placeholder")
        #expect(try await r.stored(session.id).namePending == true)
        await r.f.manager.endOperation(on: session.id)
        await r.namer.waitForIdle()
        let stored = try await r.stored(session.id)
        #expect(stored.name == "Fix It")
        #expect(Self.branchOf(stored) == "fix-it")
        #expect(stored.namePending == nil)
    }

    /// A session held past every retry: the branch round gives up, the name-only round gives up too, the placeholder
    /// stays and the session stops waiting for a name.
    @Test(.timeLimit(.minutes(1)))
    func aSessionBusyPastEveryRetryDropsTheNameAfterANameOnlyRound() async throws {
        let r = try await Rig(busyRetries: 3)
        defer { r.f.temp.remove() }
        let session = try await r.pendingSession()
        try await r.f.manager.beginOperation(on: session.id)
        await r.namer.start(session: session.id, prompt: "fix", match: nil, renameBranch: true)
        await r.namer.waitForIdle()
        let tried = await r.attempts.params
        #expect(tried.map(\.branch) == Array(repeating: "fix-it", count: 4) + Array(repeating: nil, count: 4))
        #expect(tried.allSatisfy { $0.name == "Fix It" })
        let stored = try await r.stored(session.id)
        #expect(stored.name == "placeholder")
        #expect(Self.branchOf(stored) == "placeholder")
        #expect(stored.namePending == nil)
        await r.f.manager.endOperation(on: session.id)
    }

    @Test(.timeLimit(.minutes(1)))
    func aSessionBusyPastEveryRetryWithoutABranchTriesOneRound() async throws {
        let r = try await Rig(busyRetries: 2)
        defer { r.f.temp.remove() }
        let session = try await r.pendingSession()
        try await r.f.manager.beginOperation(on: session.id)
        await r.namer.start(session: session.id, prompt: "fix", match: nil, renameBranch: false)
        await r.namer.waitForIdle()
        #expect(await r.attempts.params.map(\.branch) == [nil, nil, nil])
        let stored = try await r.stored(session.id)
        #expect(stored.name == "placeholder")
        #expect(stored.namePending == nil)
        await r.f.manager.endOperation(on: session.id)
    }

    @Test(.timeLimit(.minutes(1)))
    func aSecondStartReplacesTheFirst() async throws {
        let r = try await Rig(gated: true)
        defer { r.f.temp.remove() }
        let session = try await r.pendingSession()
        await r.namer.start(session: session.id, prompt: "first", match: nil, renameBranch: false)
        await r.generator.waitForCalls()
        await r.namer.start(session: session.id, prompt: "second", match: nil, renameBranch: false)
        await r.generator.waitForCalls(2)
        // The first was cancelled and must not have cleared what the second still waits for.
        #expect(try await r.stored(session.id).namePending == true)
        await r.generator.release()
        await r.namer.waitForIdle()
        #expect(await r.generator.calls.map(\.task) == ["first", "second"])
        #expect(try await r.stored(session.id).name == "Fix It")
    }

    // MARK: Lifecycle

    @Test(.timeLimit(.minutes(1)))
    func startReturnsBeforeTheNameArrives() async throws {
        let r = try await Rig(gated: true)
        defer { r.f.temp.remove() }
        try r.f.fake.enqueue(FakeLine.textTurn(reply: "On it"))
        let created = try await r.f.manager.createSession(
            SessionCreateParams(projectID: r.project.id, name: "", workspace: .newWorktree(branch: nil, baseRef: nil), prompt: "Fix the flaky sync")
        )
        // Create answered while the generator is still waiting.
        #expect(created.session.name == "Fix the flaky sync")
        #expect(created.session.namePending == true)
        await r.generator.waitForCalls()
        #expect(try await r.f.fake.waitForStdinLine(containing: "Fix the flaky sync") != nil)
        await r.generator.release()
        await r.namer.waitForIdle()
        let stored = try await r.stored(created.session.id)
        #expect(stored.name == "Fix It")
        #expect(Self.branchOf(stored) == "fix-it")
        await r.f.agents.stop(created.session.agents.map(\.id))
    }

    @Test(.timeLimit(.minutes(1)))
    func autoNamingOffInConfigNeverAsksTheGenerator() async throws {
        let r = try await Rig(localConfig: #"{"sessions": {"autoName": {"enabled": false}}}"#)
        defer { r.f.temp.remove() }
        try r.f.fake.enqueue(FakeLine.textTurn(reply: "On it"))
        let created = try await r.f.manager.createSession(
            SessionCreateParams(projectID: r.project.id, name: "", workspace: .root, prompt: "Fix the flaky sync")
        )
        #expect(try await r.f.fake.waitForStdinLine(containing: "Fix the flaky sync") != nil)
        await r.namer.waitForIdle()
        #expect(await r.generator.calls.isEmpty)
        #expect(try await r.stored(created.session.id).name == "Fix the flaky sync")
        await r.f.agents.stop(created.session.agents.map(\.id))
    }

    @Test(.timeLimit(.minutes(1)))
    func shutdownCancelsAWaitingNameAndAppliesNothing() async throws {
        let r = try await Rig(gated: true)
        defer { r.f.temp.remove() }
        let session = try await r.pendingSession()
        await r.namer.start(session: session.id, prompt: "fix", match: nil, renameBranch: true)
        await r.generator.waitForCalls()
        await r.namer.shutdown()
        #expect(await r.generator.cancelled)
        let stored = try await r.stored(session.id)
        #expect(stored.name == "placeholder")
        #expect(Self.branchOf(stored) == "placeholder")
        // Cleared on the way out (a crash instead leaves it for the next start's reconcile).
        #expect(stored.namePending == nil)
        // Nothing starts after shutdown.
        _ = try await r.f.store.updateSession(session.id) { $0.namePending = true }
        await r.namer.start(session: session.id, prompt: "again", match: nil, renameBranch: false)
        await r.namer.waitForIdle()
        #expect(await r.generator.calls.count == 1)
    }

    @Test func reconcileClearsALeftoverPendingName() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession(named: "Fix the flaky sync")
        _ = try await f.store.updateSession(session.id) { $0.namePending = true }
        // As a daemon that crashed mid-name left it: on disk with the flag set.
        await f.store.flush()
        let reloaded = StateStore(paths: f.paths, hub: EventHub())
        try await reloaded.load()
        #expect(await reloaded.session(session.id)?.namePending == true)

        try await f.manager.reconcile()
        let stored = try #require(await f.store.session(session.id))
        #expect(stored.namePending == nil)
        #expect(stored.name == "Fix the flaky sync")
    }

    @Test func reconcileClearsAPendingNameOnAnArchivedSessionToo() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession(named: "Old")
        _ = try await f.manager.archiveSession(SessionArchiveParams(sessionID: session.id, removeWorktree: false, force: false))
        // As a state file written before archive cleared it (or by an older build): archived with the flag set.
        _ = try await f.store.updateSession(session.id) { $0.namePending = true }

        try await f.manager.reconcile()
        let stored = try #require(await f.store.session(session.id))
        #expect(stored.namePending == nil)
        #expect(stored.status == .archived)
        #expect(stored.name == "Old")
    }
}
