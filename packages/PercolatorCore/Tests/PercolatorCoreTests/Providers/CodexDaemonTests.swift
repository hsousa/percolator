import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// Codex sessions end to end in a daemon (`SessionManager` + `AgentSupervisor` + `AgentRunner` + `CodexConnection`)
/// against `FakeCodex` replaying the recorded app-server runs, beside the fake `claude` of `ManagerFixture`.
@Suite(.timeLimit(.minutes(1))) struct CodexDaemonTests {
    struct Fixture {
        let base: ManagerFixture
        let codex: FakeCodex

        var manager: SessionManager { base.manager }
        var store: StateStore { base.store }
        var agents: AgentSupervisor { base.agents }

        /// The daemon's providers with `codex` (its mirror polling at the supervisor's own interval by default).
        static func make(
            version: String? = nil, allowUntested: Bool = false, appServer: Bool = true, conversationIdleTimeout: Duration = .seconds(600),
            hostCache: any HostCaching = NoHostCache(),
            codex provider: CodexProvider = { var provider = CodexProvider.patient; provider.mirrorMinimumInterval = .zero; return provider }()
        ) async throws -> Fixture {
            let base = try await ManagerFixture.make(
                conversationIdleTimeout: conversationIdleTimeout, hostCache: hostCache, providers: AgentProviders([ClaudeProvider(), provider])
            )
            let codex = try FakeCodex.make(in: base.temp.url)
            if let version { try codex.version(version) }
            if !appServer { try codex.withoutAppServer() }
            let fixture = Fixture(base: base, codex: codex)
            try fixture.writeConfig(allowUntested: allowUntested)
            return fixture
        }

        /// The fixture's global config with `codex.binaryPath` pointing at the fake, its directory in `env`.
        func writeConfig(allowUntested: Bool = false) throws {
            let json = #"""
            {"claude": {"binaryPath": "\#(base.fake.executable.path)"},
             "codex": {"binaryPath": "\#(codex.executable.path)", "allowUntestedVersion": \#(allowUntested)},
             "env": {"FAKE_CLAUDE_DIR": "\#(base.fake.directory.path)", "CLAUDE_CONFIG_DIR": "\#(base.claudeHome.path)",
                     "FAKE_CODEX_DIR": "\#(codex.directory.path)"}}
            """#
            try json.write(to: base.paths.configFile, atomically: true, encoding: .utf8)
        }

        func project() async throws -> Project {
            if let project = await store.projects.first { return project }
            return try await manager.addProject(path: base.repo.path)
        }

        /// A root Codex session in the fixture's repository.
        func codexSession(name: String = "codex", accountID: AccountID? = nil) async throws -> Session {
            let project = try await project()
            return try await manager.createSession(SessionCreateParams(
                projectID: project.id, name: name, workspace: .root, accountID: accountID, provider: .codex
            )).session
        }

        func prompt(_ session: Session, _ text: String) async throws {
            try await manager.prompt(AgentPromptParams(agentID: session.agents[0].id, text: text))
        }

        func agent(_ session: Session) async -> Agent? {
            await store.session(session.id)?.agents.first
        }

        func conversation(_ session: Session) async -> Conversation {
            await agents.conversation(of: session.agents[0].id)
        }

        /// Bounded by the test's time limit only (`waitFor`): a 30 s wall-clock deadline failed under load (#496).
        func eventually(_ condition: @Sendable () async -> Bool) async -> Bool {
            await waitFor(condition)
        }

        /// Waits until the session's agent has no turn running (its turn ended, or its process went).
        func waitUntilSettled(_ session: Session) async -> Bool {
            await eventually {
                guard await !agents.isInTurn(session.agents[0].id) else { return false }
                return await agent(session)?.turn == nil
            }
        }

        /// The params of each `turn/start` the fake was sent, in order.
        func turnStarts() -> [JSONValue] {
            codex.stdinMessages().filter { $0["method"] == .string("turn/start") }.compactMap { $0["params"] }
        }

        /// The prompt text of each `turn/start`, in order.
        func turnTexts() -> [String] {
            turnStarts().compactMap { $0["input"]?.arrayValue?.first?["text"]?.stringValue }
        }
    }

    // MARK: Recorded values

    static let turnThread = "01a193b7-73e8-7571-9618-9f7a629b8716"

    /// The id of the first `item/started` of `type` in `steps`.
    static func startedItemID(_ type: String, in steps: [String]) throws -> String {
        let line = try #require(steps.first { $0.contains(#""method":"item/started""#) && $0.contains(#""type":"\#(type)""#) })
        let message = try JSONDecoder().decode(JSONValue.self, from: Data(line.utf8))
        return try #require(message["params"]?["item"]?["id"]?.stringValue)
    }

    /// The recorded turn up to (and including) its first command's `item/started`, then `tail`.
    static func turnCutAtTheCommand(then tail: [String]) throws -> (steps: [String], commandID: String) {
        let steps = try FakeCodex.scenario("turn")
        let started = try #require(steps.firstIndex { $0.contains(#""method":"item/started""#) && $0.contains(#""type":"commandExecution""#) })
        return (Array(steps[...started]) + tail, try startedItemID("commandExecution", in: steps))
    }

    static func results(_ conversation: Conversation) -> [TurnResult] {
        conversation.items.compactMap { if case .turnResult(let result) = $0 { result } else { nil } }
    }

    static func hasToolUse(_ id: String, in conversation: Conversation) -> Bool {
        conversation.items.contains { item in
            guard case .assistant(let message) = item else { return false }
            return message.blocks.contains { if case .toolUse(let use) = $0 { use.id == id } else { false } }
        }
    }

    static func resolved(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().path
    }

    // MARK: A turn

    @Test(.timeLimit(.minutes(1)))
    func aCodexTurnWithToolsRunsEndToEndAndStoresTheThread() async throws {
        let f = try await Fixture.make()
        defer { f.base.temp.remove() }
        let session = try await f.codexSession()
        #expect(session.agents[0].provider == .codex)
        try f.codex.enqueue(fixture: "turn")
        let commandID = try Self.startedItemID("commandExecution", in: try FakeCodex.scenario("turn"))
        var events = f.base.hub.subscribe().makeAsyncIterator()

        try await f.prompt(session, "Run `ls -la`")
        #expect(await events.statuses(of: session.id, from: .idle, until: .idle) == [.running, .idle])

        // The app-server, in the workspace, under the default account's own login.
        #expect(f.codex.launches() == [["app-server", "--listen", "stdio://"]])
        #expect(f.codex.launchDirectories().map(Self.resolved) == [Self.resolved(f.base.repo.path)])
        #expect(f.codex.launchCodexHomes() == [nil])
        #expect(f.codex.sentMethods() == ["initialize", "initialized", "thread/start", "turn/start"])
        let start = try #require(f.codex.stdinMessages().first { $0["method"] == .string("thread/start") })
        #expect(start["params"]?["sandbox"] == .string("workspace-write"))
        #expect(start["params"]?["approvalPolicy"] == .string("on-request"))

        // Codex named the thread; the daemon minted nothing and stored that.
        let agent = try #require(await f.agent(session))
        #expect(agent.conversationID == Self.turnThread)
        #expect(agent.previousConversationIDs.isEmpty)
        #expect(agent.lastExit == nil)
        #expect(agent.effective?.permissionMode == "auto")
        let conversation = await f.conversation(session)
        #expect(Self.hasToolUse(commandID, in: conversation))
        #expect(conversation.toolResults[commandID]?.isError == false)
        #expect(Self.results(conversation).map(\.subtype) == ["success"])
        #expect(!conversation.items.contains { if case .unrecognized = $0 { true } else { false } })

        // The thread started, so the pin is locked (its own pin is a no-op, another account is refused).
        let other = try await f.base.accounts.create(label: "Codex work", provider: .codex)
        let error = await #expect(throws: ProtocolError.self) {
            try await f.manager.setSessionAccount(SetAccountParams(sessionID: session.id, accountID: other.id))
        }
        #expect(error?.code == .accountLocked)
        await f.agents.stop([session.agents[0].id])
    }

    @Test(.timeLimit(.minutes(1)))
    func aThreadThatFailsToStartLeavesThePinUnlocked() async throws {
        let f = try await Fixture.make()
        defer { f.base.temp.remove() }
        let session = try await f.codexSession()
        try f.codex.enqueue(Array(try FakeCodex.scenario("turn").prefix(3)) + [
            "#request thread/start", #"{"id":@ID:thread/start@,"error":{"code":-32600,"message":"no cwd"}}"#, "#hang",
        ])
        let error = await #expect(throws: ProtocolError.self) { try await f.prompt(session, "hi") }
        #expect(error == ProtocolError(code: .launchFailed, message: "Couldn't start Codex: no cwd"))
        let agent = try #require(await f.agent(session))
        #expect(agent.conversationID == nil)
        #expect(agent.lastExit?.reason == .launchFailed)
        #expect(!f.codex.sentMethods().contains("turn/start"))
        _ = try await f.manager.setSessionAccount(SetAccountParams(sessionID: session.id, accountID: Account.defaultID))
    }

    // MARK: Approvals

    @Test(.timeLimit(.minutes(1)), arguments: [true, false])
    func anApprovalIsAnsweredThroughTheDaemon(_ allow: Bool) async throws {
        let decision: PermissionDecision = allow ? .allow : .deny(message: nil)
        let (fixture, answer) = allow ? ("approval-accept", "accept") : ("approval-decline", "decline")
        let f = try await Fixture.make()
        defer { f.base.temp.remove() }
        let session = try await f.codexSession()
        _ = try await f.manager.setAgentSettings(SetAgentSettingsParams(agentID: session.agents[0].id, settings: AgentSettings(permissionMode: "read-only")))
        try f.codex.enqueue(fixture: fixture)
        var events = f.base.hub.subscribe().makeAsyncIterator()

        try await f.prompt(session, "touch approved.txt")
        #expect(await events.statuses(of: session.id, from: .idle, until: .waiting) == [.running, .waiting])
        let pending = await f.conversation(session).pendingRequests
        #expect(pending.map(\.id) == ["codex-0"])
        try await f.agents.respond(to: "codex-0", from: session.agents[0].id, with: decision)
        #expect(await events.statuses(of: session.id, from: .waiting, until: .idle).last == .idle)

        #expect(f.codex.stdinLines().contains(#"{"id":0,"result":{"decision":"\#(answer)"}}"#))
        let start = try #require(f.codex.stdinMessages().first { $0["method"] == .string("thread/start") })
        #expect(start["params"]?["sandbox"] == .string("read-only"))
        #expect(f.turnStarts().first?["sandboxPolicy"]?["type"] == .string("readOnly"))
        // The approval came to the person, as asked, whatever their Codex config's `approvals_reviewer` (the recording's
        // `thread/start` answer says `auto_review`).
        #expect(start["params"]?["approvalsReviewer"] == .string("user"))
        #expect(f.turnStarts().first?["approvalsReviewer"] == .string("user"))
        let conversation = await f.conversation(session)
        #expect(conversation.pendingRequests.isEmpty)
        #expect(Self.results(conversation).count == 1)
        #expect(Self.results(conversation).first?.isError == false)
        await f.agents.stop([session.agents[0].id])
    }

    // MARK: Interrupts

    @Test(.timeLimit(.minutes(1)))
    func anInterruptMidTurnStopsTheTurnAndClosesItsOpenCommand() async throws {
        let f = try await Fixture.make()
        defer { f.base.temp.remove() }
        let session = try await f.codexSession()
        try f.codex.enqueue(fixture: "interrupt")
        let commandID = try Self.startedItemID("commandExecution", in: try FakeCodex.scenario("interrupt"))

        try await f.prompt(session, "sleep")
        #expect(await f.eventually { Self.hasToolUse(commandID, in: await f.conversation(session)) })
        try await f.agents.interrupt(session.agents[0].id)
        #expect(await f.waitUntilSettled(session))

        let line = try #require(try await f.codex.waitForStdinLine(containing: "turn/interrupt"))
        let interrupt = try JSONDecoder().decode(JSONValue.self, from: Data(line.utf8))
        #expect(interrupt["params"]?["threadId"]?.stringValue != nil)
        #expect(interrupt["params"]?["turnId"]?.stringValue != nil)
        let conversation = await f.conversation(session)
        #expect(Self.results(conversation).map(\.subtype) == ["interrupted"])
        #expect(conversation.toolResults[commandID] == ToolResult(toolUseID: commandID, content: "Interrupted", isError: true, truncated: false))
        // An interrupt is not a crash: the process stays for the next turn.
        #expect(await f.agent(session)?.lastExit == nil)
        #expect(f.codex.launches().count == 1)
        await f.agents.stop([session.agents[0].id])
    }

    @Test(.timeLimit(.minutes(1)))
    func anInterruptDuringTheHandshakeSendsNoPromptAndKeepsTheProcess() async throws {
        let f = try await Fixture.make()
        defer { f.base.temp.remove() }
        let session = try await f.codexSession()
        // The recorded turn, with Codex answering `thread/start` only once the test has interrupted.
        var steps = try FakeCodex.scenario("turn")
        let start = try #require(steps.firstIndex(of: "#request thread/start"))
        steps.insert("#waitfile thread-start", at: start + 1)
        try f.codex.enqueue(steps)

        let prompt = Task { try await f.prompt(session, "first") }
        #expect(try await f.codex.waitForStdinLine(containing: #""thread/start""#) != nil)
        try await f.agents.interrupt(session.agents[0].id)
        try f.codex.touch("thread-start")
        let error = await #expect(throws: ProtocolError.self) { try await prompt.value }
        #expect(error == ProtocolError(code: .launchFailed, message: "Interrupted before Codex got the prompt"))
        #expect(!f.codex.sentMethods().contains("turn/start"))
        #expect(await f.agent(session)?.turn == nil)

        // The process started fine and stays: the next prompt is the recorded turn, on the same process.
        var events = f.base.hub.subscribe().makeAsyncIterator()
        try await f.prompt(session, "second")
        #expect(await events.statuses(of: session.id, from: .idle, until: .idle) == [.running, .idle])
        #expect(f.codex.launches().count == 1)
        #expect(f.turnTexts() == ["second"])
        #expect(await f.agent(session)?.conversationID == Self.turnThread)
        await f.agents.stop([session.agents[0].id])
    }

    // MARK: Resume and settings

    @Test(.timeLimit(.minutes(1)))
    func aHEICPromptReachesCodexAsAConvertedLocalImage() async throws {
        let f = try await Fixture.make()
        defer { f.base.temp.remove() }
        let session = try await f.codexSession()
        let agent = session.agents[0].id
        let source = f.base.temp.url.appending(path: "photo.heic")
        try ImageNormalizerTests.write(ImageNormalizerTests.image(width: 12, height: 8, alpha: false, noise: false), as: .heic, to: source)
        let data = try Data(contentsOf: source)
        let location = try f.base.attachmentStore.location(project: session.projectID, agent: agent)
        let upload = try f.base.attachmentStore.makeUploadFile(in: location)
        try data.write(to: upload)
        let info = try await f.base.attachmentStore.commit(
            upload: upload, in: location, id: AttachmentID(hashing: data), name: "photo.heic", mimeType: "image/heic", kind: .image, size: Int64(data.count)
        )
        try f.codex.enqueue(fixture: "resume", launch: 0)
        try f.codex.enqueue(fixture: "resume", launch: 1, dropping: ["thread/items/list", "thread/turns/list"])
        var events = f.base.hub.subscribe().makeAsyncIterator()
        let params = AgentPromptParams(agentID: agent, text: "[Image #1]", attachments: [PromptAttachment(number: 1, id: info.id)])

        try await f.manager.prompt(params)
        #expect(await events.statuses(of: session.id, from: .idle, until: .idle) == [.running, .idle])
        let stored = try #require(await f.base.attachmentStore.fileURL(info.id, in: location))
        let sibling = stored.deletingLastPathComponent().appending(path: ImageNormalizer.convertedName)
        let first = try #require(f.turnStarts().last?["input"]?.arrayValue)
        #expect(first == [
            .object(["type": .string("text"), "text": .string("[Image #1]")]),
            .object(["type": .string("localImage"), "path": .string(sibling.path)]),
        ])
        #expect(FileManager.default.fileExists(atPath: sibling.path))

        // A second prompt with the same attachment reuses the converted file: same path, not rewritten.
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1)], ofItemAtPath: sibling.path)
        await f.agents.stop([agent])
        #expect(await f.eventually { await !f.agents.isBusy([agent]) })
        try await f.manager.prompt(params)
        #expect(await events.statuses(of: session.id, from: .idle, until: .idle) == [.running, .idle])
        #expect(f.turnStarts().count == 2)
        #expect(f.turnStarts().last?["input"]?.arrayValue == first)
        #expect((try FileManager.default.attributesOfItem(atPath: sibling.path)[.modificationDate] as? Date) == Date(timeIntervalSince1970: 1))

        // Codex's history of that prompt (the `input` it got as the user message's content) rebuilds, through the daemon's
        // own directory and resolver, to the stored attachment with its number: the path it received passes containment.
        let directory = try #require(await f.agents.attachmentDirectory(of: agent, in: session))
        #expect(directory == location.directory)
        let item = CodexRecorded.with(try CodexRecorded.item("userMessage"), ["id": .string("u9"), "content": .array(first)])
        let (rebuilt, _) = CodexHistory.events(for: .object(["item": item, "startedAtMs": .number(1)]), turnStatus: "completed", attachmentDirectory: directory)
        let resolver = try #require(await f.agents.attachmentResolver(for: agent, in: session))
        guard case .userMessage(let message)? = rebuilt.first.map(resolver.resolve) else { Issue.record("no user message"); return }
        #expect(message.text == "[Image #1]")
        #expect(message.attachments == [PromptAttachment(number: 1, id: info.id, info: info)])
        await f.agents.stop([agent])
    }

    @Test(.timeLimit(.minutes(1)))
    func theNextLaunchResumesTheStoredThread() async throws {
        let f = try await Fixture.make()
        defer { f.base.temp.remove() }
        let session = try await f.codexSession()
        try f.codex.enqueue(fixture: "resume", launch: 0)
        // Launch 0 started the thread in this daemon run, so the relaunch resumes it with no check (no short-lived server).
        try f.codex.enqueue(fixture: "resume", launch: 1, dropping: ["thread/items/list", "thread/turns/list"])
        var events = f.base.hub.subscribe().makeAsyncIterator()

        try await f.prompt(session, "remember 42")
        #expect(await events.statuses(of: session.id, from: .idle, until: .idle) == [.running, .idle])
        let thread = try #require(await f.agent(session)?.conversationID)
        await f.agents.stop([session.agents[0].id])
        #expect(await f.eventually { await !f.agents.isBusy([session.agents[0].id]) })

        try await f.prompt(session, "what was it?")
        #expect(await events.statuses(of: session.id, from: .idle, until: .idle) == [.running, .idle])
        #expect(f.codex.launches().count == 2)
        #expect(f.codex.sentMethods() == [
            "initialize", "initialized", "thread/start", "turn/start",
            "initialize", "initialized", "thread/resume", "turn/start",
        ])
        let resumes = f.codex.stdinMessages().filter { $0["method"] == .string("thread/resume") }
        #expect(resumes.count == 1)
        let resume = try #require(resumes.last)
        #expect(resume["params"] == .object(["threadId": .string(thread), "excludeTurns": .bool(true), "approvalsReviewer": .string("user")]))
        #expect(f.turnStarts().last?["threadId"] == .string(thread))
        let agent = try #require(await f.agent(session))
        #expect(agent.conversationID == thread)
        #expect(agent.previousConversationIDs.isEmpty)
        await f.agents.stop([session.agents[0].id])
    }

    /// The recorded turn with its `thread/start` answered as a `thread/resume` of the same thread (the recorded id).
    static func turnResumingItsThread() throws -> [String] {
        try FakeCodex.scenario("turn").map { step in
            step == "#request thread/start" ? "#request thread/resume" : step.replacingOccurrences(of: "@ID:thread/start@", with: "@ID:thread/resume@")
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func aStoredThreadCodexCantResumeIsReplacedByANewOne() async throws {
        let f = try await Fixture.make()
        defer { f.base.temp.remove() }
        let session = try await f.codexSession()
        let agentID = session.agents[0].id
        // Launch 0 names a thread (live in this run: no check), but launch 1 refuses to resume it (it went in between) and
        // starts the recorded turn's thread instead; launch 2 resumes that one (live too: no check).
        try f.codex.enqueue(fixture: "resume", launch: 0)
        var refused = try FakeCodex.scenario("turn")
        let start = try #require(refused.firstIndex(of: "#request thread/start"))
        refused.insert(contentsOf: [
            "#request thread/resume", #"{"id":@ID:thread/resume@,"error":{"code":-32600,"message":"no rollout found for thread"}}"#,
        ], at: start)
        try f.codex.enqueue(refused)
        try f.codex.enqueue(try Self.turnResumingItsThread())
        var events = f.base.hub.subscribe().makeAsyncIterator()

        try await f.prompt(session, "remember 42")
        #expect(await events.statuses(of: session.id, from: .idle, until: .idle) == [.running, .idle])
        let old = try #require(await f.agent(session)?.conversationID)
        #expect(old != Self.turnThread)
        await f.agents.stop([agentID])
        #expect(await f.eventually { await !f.agents.isBusy([agentID]) })

        try await f.prompt(session, "what was it?")
        #expect(await events.statuses(of: session.id, from: .idle, until: .idle) == [.running, .idle])
        #expect(f.codex.sentMethods().suffix(5) == ["initialize", "initialized", "thread/resume", "thread/start", "turn/start"])
        let resume = try #require(f.codex.stdinMessages().last { $0["method"] == .string("thread/resume") })
        #expect(resume["params"]?["threadId"] == .string(old))
        #expect(f.turnStarts().last?["threadId"] == .string(Self.turnThread))
        #expect(Self.results(await f.conversation(session)).last?.subtype == "success")
        let agent = try #require(await f.agent(session))
        #expect(agent.conversationID == Self.turnThread)
        #expect(agent.previousConversationIDs == [old])
        #expect(agent.lastExit == nil)
        await f.agents.stop([agentID])
        #expect(await f.eventually { await !f.agents.isBusy([agentID]) })

        // The next launch resumes the new thread, not the one Codex couldn't continue.
        try await f.prompt(session, "and now?")
        #expect(await events.statuses(of: session.id, from: .idle, until: .idle) == [.running, .idle])
        #expect(f.codex.launches().count == 3)
        #expect(f.codex.sentMethods().suffix(4) == ["initialize", "initialized", "thread/resume", "turn/start"])
        let next = try #require(f.codex.stdinMessages().last { $0["method"] == .string("thread/resume") })
        #expect(next["params"]?["threadId"] == .string(Self.turnThread))
        let after = try #require(await f.agent(session))
        #expect(after.conversationID == Self.turnThread)
        #expect(after.previousConversationIDs == [old])
        await f.agents.stop([agentID])
    }

    /// A Codex session whose agent has `thread` stored, as an earlier daemon run left it (not live in this one); the
    /// first prompt loads its conversation first, from a short-lived reader finding the thread empty (queued here).
    func sessionWithStoredThread(_ f: Fixture, _ thread: String = CodexRecorded.thread) async throws -> Session {
        let created = try await f.codexSession()
        try f.codex.enqueue(try CodexRecorded.preamble() + CodexRecorded.read() + [
            "#request thread/items/list", CodexRecorded.answer("thread/items/list", CodexRecorded.page([])),
            "#request thread/turns/list", CodexRecorded.answer("thread/turns/list", CodexRecorded.page([])),
        ])
        return try await f.store.updateSession(created.id) { $0.agents[0].conversationID = thread }
    }

    @Test(.timeLimit(.minutes(1)))
    func aStoredThreadThatIsGoneStartsANewOneWithoutTryingToResumeIt() async throws {
        let f = try await Fixture.make()
        defer { f.base.temp.remove() }
        let session = try await sessionWithStoredThread(f)
        let agentID = session.agents[0].id
        // The check: Codex can't read it (its rollout was deleted, say).
        try f.codex.enqueue(try CodexRecorded.preamble() + [
            "#request thread/read", CodexRecorded.refusal("thread/read", "thread not loaded: \(CodexRecorded.thread)"),
        ])
        try f.codex.enqueue(fixture: "turn")
        var events = f.base.hub.subscribe().makeAsyncIterator()

        try await f.prompt(session, "start over")
        #expect(await events.statuses(of: session.id, from: .idle, until: .idle) == [.running, .idle])
        #expect(f.codex.sentMethods().suffix(7) == ["initialize", "initialized", "thread/read", "initialize", "initialized", "thread/start", "turn/start"])
        let agent = try #require(await f.agent(session))
        #expect(agent.conversationID == Self.turnThread)
        #expect(agent.previousConversationIDs == [CodexRecorded.thread])
        #expect(agent.lastExit == nil)
        await f.agents.stop([agentID])
    }

    @Test(.timeLimit(.minutes(1)))
    func aCodexThatExitsDuringTheCheckStartsANewThread() async throws {
        let f = try await Fixture.make()
        defer { f.base.temp.remove() }
        let session = try await sessionWithStoredThread(f)
        try f.codex.enqueue(try CodexRecorded.preamble() + ["#request thread/read", "#exit 1"])
        try f.codex.enqueue(fixture: "turn")
        var events = f.base.hub.subscribe().makeAsyncIterator()

        try await f.prompt(session, "start over")
        #expect(await events.statuses(of: session.id, from: .idle, until: .idle) == [.running, .idle])
        #expect(f.codex.sentMethods().suffix(3) == ["initialized", "thread/start", "turn/start"])
        let agent = try #require(await f.agent(session))
        #expect(agent.conversationID == Self.turnThread)
        #expect(agent.previousConversationIDs == [CodexRecorded.thread])
        await f.agents.stop([session.agents[0].id])
    }

    @Test(.timeLimit(.minutes(1)))
    func aSlowCheckResumesTheThreadRatherThanSplittingTheConversation() async throws {
        // The check's request times out on a manual clock, advanced only once the check's server has the request: with a
        // real 300 ms timeout a slowly started check was given up before it took its script, and the agent's server took
        // the check's script instead (#496).
        let clock = ManualClock()
        var codex = CodexProvider.patient
        codex.historyTimeout = .milliseconds(300)
        codex.historyClock = clock
        codex.mirrorMinimumInterval = .zero
        let f = try await Fixture.make(codex: codex)
        defer { f.base.temp.remove() }
        let session = try await sessionWithStoredThread(f)
        // The check gets no answer in time; the launch resumes the thread all the same.
        try f.codex.enqueue(try CodexRecorded.preamble() + ["#request thread/read", "#hang"])
        try f.codex.enqueue(fixture: "resume", launch: 1, dropping: ["thread/items/list", "thread/turns/list"])
        var events = f.base.hub.subscribe().makeAsyncIterator()

        // Two short-lived servers read the thread on the same clock: the rebuild (`sessionWithStoredThread`'s script), then
        // the check. Advance only once the rebuild's server is gone and the check's has the `thread/read`.
        let launched = f.codex.launches().count
        let reads = f.codex.sentMethods().filter { $0 == "thread/read" }.count
        let prompting = Task { try await f.prompt(session, "what was it?") }
        #expect(await f.eventually {
            f.codex.launches().count >= launched + 2 && f.codex.launchHasExited(launched)
                && f.codex.sentMethods().filter { $0 == "thread/read" }.count >= reads + 2
        })
        // The check's overall deadline and its pending `thread/read`.
        await clock.waitForSleepers(2)
        clock.advance(by: .milliseconds(300))
        try #require(try await untilCancelled(prompting) != nil)
        #expect(await events.statuses(of: session.id, from: .idle, until: .idle) == [.running, .idle])
        #expect(f.codex.sentMethods().suffix(7) == ["initialize", "initialized", "thread/read", "initialize", "initialized", "thread/resume", "turn/start"])
        #expect(f.codex.launchHasExited(launched + 1), "the check's server is gone")
        let agent = try #require(await f.agent(session))
        #expect(agent.conversationID == CodexRecorded.thread)
        #expect(agent.previousConversationIDs.isEmpty)
        await f.agents.stop([session.agents[0].id])
    }

    @Test(.timeLimit(.minutes(1)))
    func aThreadAnotherProcessWritesFailsTheLaunchRatherThanForkingTheConversation() async throws {
        let f = try await Fixture.make()
        defer { f.base.temp.remove() }
        let session = try await sessionWithStoredThread(f)
        let agentID = session.agents[0].id
        // The check reads the thread (a metadata read works while a `codex resume` TUI holds it), but the launch's resume
        // is refused as 0.165.0 refuses a second writer.
        try f.codex.enqueue(try CodexRecorded.preamble() + CodexRecorded.read())
        let conflict = "thread \(CodexRecorded.thread) already has an active writer"
        try f.codex.enqueue(Array(try FakeCodex.scenario("turn").prefix(3)) + [
            "#request thread/resume", CodexRecorded.refusal("thread/resume", conflict), "#hang",
        ])

        let error = await #expect(throws: ProtocolError.self) { try await f.prompt(session, "still there?") }
        #expect(error == ProtocolError(code: .launchFailed, message: "Couldn't start Codex: \(conflict)"))
        #expect(!f.codex.sentMethods().contains("thread/start"), "no new thread: that would fork the conversation")
        #expect(!f.codex.sentMethods().contains("turn/start"))
        let agent = try #require(await f.agent(session))
        #expect(agent.conversationID == CodexRecorded.thread)
        #expect(agent.previousConversationIDs.isEmpty)
        #expect(agent.lastExit?.reason == .launchFailed)
        #expect(await f.eventually { f.codex.launchHasExited(2) }, "the refused launch's process is gone")

        // Once the other writer is gone the next prompt checks again and resumes the same thread.
        try f.codex.enqueue(try CodexRecorded.preamble() + CodexRecorded.read())
        try f.codex.enqueue(fixture: "resume", launch: 1, dropping: ["thread/items/list", "thread/turns/list"])
        let failed = try #require(await f.store.session(session.id)?.status)
        var events = f.base.hub.subscribe().makeAsyncIterator()
        try await f.prompt(session, "what was it?")
        #expect(await events.statuses(of: session.id, from: failed, until: .idle).last == .idle)
        #expect(f.turnTexts() == ["what was it?"])
        #expect(!f.codex.sentMethods().contains("thread/start"))
        let resumed = try #require(await f.agent(session))
        #expect(resumed.conversationID == CodexRecorded.thread)
        #expect(resumed.previousConversationIDs.isEmpty)
        await f.agents.stop([agentID])
    }

    // MARK: History and hand-off

    @Test(.timeLimit(.minutes(1)))
    func anEvictedConversationIsRebuiltFromCodexsPagedHistory() async throws {
        let f = try await Fixture.make(conversationIdleTimeout: .zero)
        defer { f.base.temp.remove() }
        let session = try await f.codexSession()
        let agentID = session.agents[0].id
        try f.codex.enqueue(fixture: "resume", launch: 0)
        var events = f.base.hub.subscribe().makeAsyncIterator()
        try await f.prompt(session, "Remember the secret word pineapple. Reply with just ok.")
        #expect(await events.statuses(of: session.id, from: .idle, until: .idle) == [.running, .idle])
        #expect(await f.agent(session)?.conversationID == CodexRecorded.thread)
        await f.agents.stop([agentID])
        let context = await f.agent(session)?.context
        #expect(await f.agents.evictIdleConversations() == [agentID])

        // The recorded reader: a metadata read, two pages of items, the turns.
        try f.codex.enqueue(try CodexRecorded.rebuild())
        let (snapshot, _) = try await f.agents.subscribe(agentID)
        let conversation = snapshot.conversation
        #expect(f.codex.sentMethods().suffix(6) == ["initialize", "initialized", "thread/read", "thread/items/list", "thread/items/list", "thread/turns/list"])
        #expect(CodexHistoryTests.userTexts(conversation) == [
            "Remember the secret word pineapple. Reply with just ok.", "Run `echo second` in the shell, then reply with just ok.",
        ])
        #expect(Self.results(conversation).map(\.subtype) == ["success", "success"])
        #expect(CodexHistoryTests.assistantTexts(conversation).last == "ok")
        #expect(f.codex.launchHasExited(1), "the reader is gone")
        let agent = try #require(await f.agent(session))
        #expect(agent.conversationID == CodexRecorded.thread)
        // A metadata read reports no token usage: the context the live turn left stays.
        #expect(agent.context == context)
    }

    @Test(.timeLimit(.minutes(1)))
    func aHandoffMirrorsWhatTheTuiAddsAndEndsCleanly() async throws {
        let f = try await Fixture.make()
        defer { f.base.temp.remove() }
        let session = try await f.codexSession()
        let agentID = session.agents[0].id
        try f.codex.enqueue(fixture: "resume", launch: 0)
        var events = f.base.hub.subscribe().makeAsyncIterator()
        try await f.prompt(session, "remember 42")
        #expect(await events.statuses(of: session.id, from: .idle, until: .idle) == [.running, .idle])
        let thread = try #require(await f.agent(session)?.conversationID)
        let before = await f.conversation(session)

        // The mirror's server (it reads the thread's newest page, then pages forward) and the TUI (no scenario: the fake
        // TUI only logs), started in either order.
        let newest = try CodexRecorded.entries()
        try f.codex.enqueue(try CodexHistoryTests.mirrorScript(newest: newest, backwards: "anchor"))
        try f.codex.answer("page", with: CodexRecorded.served(CodexRecorded.page([newest[0]])))
        let info = try await f.manager.openAgentInTerminal(OpenInTerminalParams(agentID: agentID, interrupt: false, cols: 100, rows: 30))
        #expect(info.agentID == agentID)
        #expect(await f.eventually { f.codex.launches().count == 3 })
        let started = Array(f.codex.launches().dropFirst())
        let tui = try #require(started.first { $0.first == "resume" })
        #expect(Array(tui.suffix(2)) == ["--", thread])
        #expect(started.contains(["app-server", "--listen", "stdio://"]))
        #expect(await f.store.session(session.id)?.agents[0].mode == .terminal)

        // A turn in the TUI reaches the rendered view.
        let prompt = try CodexRecorded.entry("userMessage", id: "user-tui", turn: "t-tui", text: "asked in the TUI")
        let reply = try CodexRecorded.entry("agentMessage", id: "msg-tui", turn: "t-tui", text: "answered in the TUI")
        try f.codex.answer("page", with: CodexRecorded.served(CodexRecorded.page([newest[0], prompt, reply])))
        #expect(await f.eventually { CodexHistoryTests.assistantTexts(await f.conversation(session)).last == "answered in the TUI" })
        #expect(await f.conversation(session).items.count == before.items.count + 2, "history the conversation had isn't repeated")

        // The return: the TUI goes, the mirror reads once more and goes, no newer thread is adopted.
        let last = try CodexRecorded.entry("agentMessage", id: "msg-tui-2", turn: "t-tui", text: "just before the return")
        try f.codex.answer("page", with: CodexRecorded.served(CodexRecorded.page([newest[0], prompt, reply, last])))
        try f.codex.enqueue(try CodexRecorded.preamble() + ["#request thread/list", CodexRecorded.answer("thread/list", CodexRecorded.page([]))])
        let returned = try await f.manager.returnAgentToRendered(AgentTarget(agentID: agentID))
        #expect(returned.agents[0].mode == .rendered)
        #expect(returned.agents[0].conversationID == thread)
        #expect(returned.agents[0].previousConversationIDs.isEmpty)
        #expect(returned.terminals.isEmpty)
        #expect(CodexHistoryTests.assistantTexts(await f.conversation(session)).suffix(2) == ["answered in the TUI", "just before the return"])
        let tuiLaunch = try #require(f.codex.launches().firstIndex { $0.first == "resume" })
        #expect(f.codex.launchHasExited(3 - tuiLaunch), "the mirror's server is gone")
        #expect(await f.eventually { f.codex.launchHasExited(tuiLaunch) }, "the TUI is gone")
        #expect(await f.eventually { f.codex.launchHasExited(3) }, "the adoption lookup is gone")
        let lookup = try #require(f.codex.stdinMessages().last { $0["method"] == .string("thread/list") })
        #expect(lookup["params"]?["cwd"]?.arrayValue?.isEmpty == false)
        // The mirror's server is gone and its polling ended with the return: nothing can read the thread any more.
        let settled = await f.conversation(session).items.count
        let reads = f.codex.sentMethods().filter { $0 == "thread/items/list" }.count
        try f.codex.answer("page", with: CodexRecorded.served(CodexRecorded.page([newest[0], prompt, reply, last, try CodexRecorded.entry(
            "agentMessage", id: "msg-late", turn: "t-tui", text: "late"
        )])))
        #expect(f.codex.sentMethods().filter { $0 == "thread/items/list" }.count == reads)
        #expect(await f.conversation(session).items.count == settled)
    }

    @Test(.timeLimit(.minutes(1)))
    func aThreadTheTuiStartedBecomesTheAgentsThread() async throws {
        let f = try await Fixture.make()
        defer { f.base.temp.remove() }
        let session = try await f.codexSession()
        let agentID = session.agents[0].id
        try f.codex.enqueue(fixture: "resume", launch: 0)
        var events = f.base.hub.subscribe().makeAsyncIterator()
        try await f.prompt(session, "remember 42")
        #expect(await events.statuses(of: session.id, from: .idle, until: .idle) == [.running, .idle])
        let thread = try #require(await f.agent(session)?.conversationID)

        try f.codex.enqueue(try CodexHistoryTests.mirrorScript(newest: [], backwards: nil))
        try f.codex.answer("page", with: CodexRecorded.served(CodexRecorded.page([])))
        _ = try await f.manager.openAgentInTerminal(OpenInTerminalParams(agentID: agentID, interrupt: false, cols: 100, rows: 30))
        #expect(await f.eventually { f.codex.launches().count == 3 })

        // `/clear` in the TUI started a thread there; the lookup reports it (and the agent's own thread is excluded).
        let created = try #require(await f.store.session(session.id)?.terminals.first?.createdAt)
        let fresh = try CodexHistoryTests.listedThread("01a19999-0000-7000-8000-000000000001", createdAt: created.addingTimeInterval(1))
        let own = try CodexHistoryTests.listedThread(thread, createdAt: created.addingTimeInterval(1))
        try f.codex.enqueue(try CodexRecorded.preamble() + ["#request thread/list", CodexRecorded.answer("thread/list", CodexRecorded.page([fresh, own]))])
        // The adopted thread is rebuilt: empty.
        try f.codex.enqueue(try CodexRecorded.preamble() + CodexRecorded.read() + [
            "#request thread/items/list", CodexRecorded.answer("thread/items/list", CodexRecorded.page([])),
            "#request thread/turns/list", CodexRecorded.answer("thread/turns/list", CodexRecorded.page([])),
        ])
        let returned = try await f.manager.returnAgentToRendered(AgentTarget(agentID: agentID))
        #expect(returned.agents[0].conversationID == "01a19999-0000-7000-8000-000000000001")
        #expect(returned.agents[0].previousConversationIDs == [thread])
        #expect(await f.eventually { await f.conversation(session).items.isEmpty })
    }

    // MARK: Accounts

    @Test(.timeLimit(.minutes(1)))
    func theHandoffOfACodexAgentPinnedToACodexAccountRunsUnderItsCodexHome() async throws {
        let f = try await Fixture.make()
        defer { f.base.temp.remove() }
        let shared = f.base.temp.url.appending(path: "codex-home", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: shared, withIntermediateDirectories: true)
        try Data("model = \"x\"".utf8).write(to: shared.appending(path: "config.toml"))
        try Data("login".utf8).write(to: shared.appending(path: "auth.json"))
        let account = try await f.base.accounts.create(label: "Codex work", provider: .codex)
        let created = try await f.codexSession(accountID: account.id)
        let session = try await f.store.updateSession(created.id) { $0.agents[0].conversationID = Self.turnThread }
        let project = try await f.project()

        let program = try await f.agents.terminalCommand(for: session.agents[0], in: session, project: project)
        let directory = await f.base.accounts.credentialDirectory(account.id)
        #expect(program.accountOverlay == ["CODEX_HOME": directory.path])
        // Seeded from the shared ~/.codex: the config is linked, the login never is.
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: directory.appending(path: "config.toml").path) == shared.appending(path: "config.toml").path)
        #expect(!FileManager.default.fileExists(atPath: directory.appending(path: "auth.json").path))
        #expect(program.executable.path == f.codex.executable.path)
        #expect(program.arguments.first == "resume")
        #expect(program.arguments.last == Self.turnThread)
    }

    @Test(.timeLimit(.minutes(1)))
    func aLaunchRecreatesADeletedCodexAccountDirectoryAndRunsUnderIt() async throws {
        let f = try await Fixture.make()
        defer { f.base.temp.remove() }
        let account = try await f.base.accounts.create(label: "Codex work", provider: .codex)
        let session = try await f.codexSession(accountID: account.id)
        let directory = await f.base.accounts.credentialDirectory(account.id)
        try FileManager.default.removeItem(at: directory)
        try f.codex.enqueue(try Self.withAccountCheck(FakeCodex.scenario("turn"), answer: Self.signedIn))
        var events = f.base.hub.subscribe().makeAsyncIterator()

        try await f.prompt(session, "Run `ls -la`")
        #expect(await events.statuses(of: session.id, from: .idle, until: .idle) == [.running, .idle])
        #expect(f.codex.launchCodexHomes() == [directory.path])
        #expect(FileManager.default.fileExists(atPath: directory.path))
        await f.agents.stop([session.agents[0].id])
    }

    @Test(.timeLimit(.minutes(1)))
    func aClaudeAgentPinnedToAClaudeAccountKeepsTheClaudeOverlayBesideACodexAgent() async throws {
        let f = try await Fixture.make()
        defer { f.base.temp.remove() }
        let project = try await f.project()
        let claudeAccount = try await f.base.accounts.create(label: "Claude work")
        let codexAccount = try await f.base.accounts.create(label: "Codex work", provider: .codex)
        let claude = try await f.manager.createSession(SessionCreateParams(
            projectID: project.id, name: "claude", workspace: .root, accountID: claudeAccount.id
        )).session
        let codex = try await f.codexSession(accountID: codexAccount.id)
        try f.base.fake.enqueue(FakeLine.textTurn(reply: "Hi from Claude"))
        try f.codex.enqueue(try Self.withAccountCheck(FakeCodex.scenario("turn"), answer: Self.signedIn))
        var events = f.base.hub.subscribe().makeAsyncIterator()

        try await f.prompt(codex, "Run `ls -la`")
        #expect(await events.statuses(of: codex.id, from: .idle, until: .idle) == [.running, .idle])
        try await f.prompt(claude, "hello")
        #expect(await events.statuses(of: claude.id, from: .idle, until: .idle) == [.running, .idle])

        let claudeEnvironment = try #require(f.base.fake.launchEnvironments().first)
        let claudeDirectory = await f.base.accounts.credentialDirectory(claudeAccount.id)
        // The fixture's config `env` names its own `CLAUDE_CONFIG_DIR` (it wins over the overlay); the credential one is the account's.
        #expect(claudeEnvironment[AccountEnvironment.credentialVariable] == claudeDirectory.path)
        #expect(claudeEnvironment["CODEX_HOME"] == nil)
        #expect(f.codex.launchCodexHomes() == [await f.base.accounts.credentialDirectory(codexAccount.id).path])
        await f.agents.stop([claude.agents[0].id, codex.agents[0].id])
    }

    @Test(.timeLimit(.minutes(1)))
    func aSettingsPickBetweenTurnsRidesOnTheNextTurnWithoutARelaunch() async throws {
        let f = try await Fixture.make()
        defer { f.base.temp.remove() }
        let session = try await f.codexSession()
        // One process, two turns.
        try f.codex.enqueue(fixture: "resume", launch: 0)
        var events = f.base.hub.subscribe().makeAsyncIterator()

        try await f.prompt(session, "remember 42")
        #expect(await events.statuses(of: session.id, from: .idle, until: .idle) == [.running, .idle])
        let picked = AgentSettings(model: "gpt-5.1-codex-mini", effort: "low", permissionMode: "full-access")
        _ = try await f.manager.setAgentSettings(SetAgentSettingsParams(agentID: session.agents[0].id, settings: picked))
        try await f.prompt(session, "what was it?")
        #expect(await events.statuses(of: session.id, from: .idle, until: .idle) == [.running, .idle])

        #expect(f.codex.launches().count == 1)
        let turns = f.turnStarts()
        try #require(turns.count == 2)
        #expect(turns[0]["model"] == nil)
        #expect(turns[0]["approvalPolicy"] == .string("on-request"))
        #expect(turns[1]["model"] == .string("gpt-5.1-codex-mini"))
        #expect(turns[1]["effort"] == .string("low"))
        #expect(turns[1]["approvalPolicy"] == .string("never"))
        #expect(turns[1]["sandboxPolicy"]?["type"] == .string("dangerFullAccess"))
        let agent = try #require(await f.agent(session))
        #expect(agent.settings == picked)
        #expect(agent.effective?.permissionMode == "full-access")
        await f.agents.stop([session.agents[0].id])
    }

    /// The status bar shows what turns run with: the effort and model each `turn/start` sent win over the thread's
    /// defaults (the recording's `thread/start` answers `reasoningEffort: medium`, the person's Codex config); with nothing
    /// picked the thread's default stands.
    @Test(.timeLimit(.minutes(1)))
    func theEffectiveEffortIsTheOneTheTurnSent() async throws {
        let f = try await Fixture.make()
        defer { f.base.temp.remove() }
        let session = try await f.codexSession()
        try f.codex.enqueue(fixture: "resume", launch: 0)
        var events = f.base.hub.subscribe().makeAsyncIterator()

        try await f.prompt(session, "remember 42")
        #expect(await events.statuses(of: session.id, from: .idle, until: .idle) == [.running, .idle])
        #expect(await f.agent(session)?.effective?.effort == "medium")

        _ = try await f.manager.setAgentSettings(SetAgentSettingsParams(agentID: session.agents[0].id, settings: AgentSettings(effort: "low")))
        try await f.prompt(session, "what was it?")
        #expect(await events.statuses(of: session.id, from: .idle, until: .idle) == [.running, .idle])
        #expect(f.turnStarts().last?["effort"] == .string("low"))
        #expect(f.codex.launches().count == 1)
        #expect(await f.agent(session)?.effective?.effort == "low")
        await f.agents.stop([session.agents[0].id])
    }

    @Test(.timeLimit(.minutes(1)))
    func anEffortPickedBeforeTheFirstTurnIsTheEffectiveOneAfterIt() async throws {
        let f = try await Fixture.make()
        defer { f.base.temp.remove() }
        let session = try await f.codexSession()
        _ = try await f.manager.setAgentSettings(SetAgentSettingsParams(agentID: session.agents[0].id, settings: AgentSettings(effort: "low")))
        try f.codex.enqueue(fixture: "turn")
        var events = f.base.hub.subscribe().makeAsyncIterator()
        try await f.prompt(session, "hi")
        #expect(await events.statuses(of: session.id, from: .idle, until: .idle) == [.running, .idle])
        #expect(f.turnStarts().first?["effort"] == .string("low"))
        // The spawn's `thread/start` answer said medium; the turn ran low.
        #expect(await f.agent(session)?.effective?.effort == "low")
        await f.agents.stop([session.agents[0].id])
    }

    // MARK: Availability

    @Test(.timeLimit(.minutes(1)))
    func aCodexWithoutTheAppServerIsRefusedWithItsReason() async throws {
        let f = try await Fixture.make(appServer: false)
        defer { f.base.temp.remove() }
        let error = await #expect(throws: ProtocolError.self) { try await f.codexSession() }
        #expect(error?.code == .providerUnavailable)
        #expect(error?.message.contains("codex 0.165.0 has no app-server") == true)
        #expect(f.codex.launches().isEmpty)
    }

    /// The version number never decides: an untested one runs, with or without the deprecated override.
    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func anUntestedVersionRuns(_ allowUntested: Bool) async throws {
        let f = try await Fixture.make(version: "codex-cli 0.200.0", allowUntested: allowUntested)
        defer { f.base.temp.remove() }
        let session = try await f.codexSession()
        try f.codex.enqueue(fixture: "turn")
        var events = f.base.hub.subscribe().makeAsyncIterator()
        try await f.prompt(session, "hi")
        #expect(await events.statuses(of: session.id, from: .idle, until: .idle) == [.running, .idle])
        #expect(await f.agent(session)?.conversationID == Self.turnThread)
        await f.agents.stop([session.agents[0].id])
    }

    @Test(.timeLimit(.minutes(1)))
    func aMissingBinaryFailsTheLaunchWithItsMessage() async throws {
        let f = try await Fixture.make()
        defer { f.base.temp.remove() }
        let session = try await f.codexSession()
        try FileManager.default.removeItem(at: f.codex.executable)
        let error = await #expect(throws: ProtocolError.self) { try await f.prompt(session, "hi") }
        #expect(error == ProtocolError(code: .launchFailed, message: CodexProvider().missingBinaryMessage))
        let agent = try #require(await f.agent(session))
        #expect(agent.lastExit?.reason == .launchFailed)
        #expect(agent.lastExit?.message == CodexProvider().missingBinaryMessage)
        #expect(agent.conversationID == nil)
    }

    // MARK: Failures

    @Test(.timeLimit(.minutes(1)))
    func anUnknownServerRequestIsRefusedAndTheTurnGoesOn() async throws {
        let f = try await Fixture.make()
        defer { f.base.temp.remove() }
        let session = try await f.codexSession()
        try f.codex.enqueue(fixture: "user-input")
        var events = f.base.hub.subscribe().makeAsyncIterator()
        try await f.prompt(session, "ask me")
        #expect(await events.statuses(of: session.id, from: .idle, until: .idle) == [.running, .idle])

        let refusal = try #require(f.codex.stdinMessages().first { $0["error"] != nil })
        #expect(refusal["id"] == .number(0))
        #expect(refusal["error"]?["code"] == .number(-32601))
        let conversation = await f.conversation(session)
        #expect(Self.results(conversation).map(\.subtype) == ["success"])
        #expect(conversation.pendingRequests.isEmpty)
        await f.agents.stop([session.agents[0].id])
    }

    @Test(.timeLimit(.minutes(1)))
    func anAuthFailureFailsTheTurnOnceAndFlagsTheAccount() async throws {
        let f = try await Fixture.make()
        defer { f.base.temp.remove() }
        let account = try await f.base.accounts.create(label: "Codex work", provider: .codex)
        let session = try await f.codexSession(accountID: account.id)
        #expect(session.accountID == account.id)
        // The pre-turn check finds the account signed in (the recording's own read, before its thread, said null);
        // the turn then fails on Codex's 401.
        try f.codex.enqueue(try Self.withAccountCheck(FakeCodex.scenario("auth-failure", dropping: ["account/read"]), answer: Self.signedIn))
        var events = f.base.hub.subscribe().makeAsyncIterator()

        try await f.prompt(session, "hi")
        #expect(await events.statuses(of: session.id, from: .idle, until: .idle) == [.running, .idle])
        #expect(await f.eventually { await f.base.accounts.account(account.id)?.needsReauth == true })
        // Under the account's own CODEX_HOME.
        let directory = await f.base.accounts.credentialDirectory(account.id)
        #expect(f.codex.launchCodexHomes() == [directory.path])
        // The retry notices show nothing; one failed result, saying why.
        let conversation = await f.conversation(session)
        let results = Self.results(conversation)
        #expect(results.count == 1)
        #expect(results.first?.isError == true)
        #expect(results.first?.subtype == "failed")
        #expect(!conversation.items.contains { if case .unrecognized = $0 { true } else { false } })
        #expect(await f.agent(session)?.lastExit == nil)
        await f.agents.stop([session.agents[0].id])
    }

    // MARK: Pre-turn account check

    static let signedIn = #"{"account":{"type":"chatgpt","email":"w@example.com","planType":"plus"},"requiresOpenaiAuth":true}"#
    static let signedOut = #"{"account":null,"requiresOpenaiAuth":true}"#

    /// `steps` with an `account/read` answered `answer` right before the first `turn/start`; with `stop`, nothing after
    /// the read but idling (the turn is never sent).
    static func withAccountCheck(_ steps: [String], answer: String, stop: Bool = false) throws -> [String] {
        let turn = try #require(steps.firstIndex(of: "#request \(CodexWire.turnStart)"))
        let check = ["#request \(CodexWire.accountRead)", CodexRecorded.answer(CodexWire.accountRead, try CodexAccountClientTests.object(answer))]
        return Array(steps[..<turn]) + check + (stop ? ["#hang"] : Array(steps[turn...]))
    }

    @Test(.timeLimit(.minutes(1)))
    func aSignedOutPinnedAccountFailsTheTurnOnceEndsItsAppServerAndTheNextTurnRelaunches() async throws {
        let f = try await Fixture.make()
        defer { f.base.temp.remove() }
        let account = try await f.base.accounts.create(label: "Codex work", provider: .codex)
        let session = try await f.codexSession(accountID: account.id)
        try f.codex.enqueue(try Self.withAccountCheck(FakeCodex.scenario("resume", launch: 0), answer: Self.signedOut, stop: true))
        var events = f.base.hub.subscribe().makeAsyncIterator()

        try await f.prompt(session, "hi")
        #expect(await events.statuses(of: session.id, from: .idle, until: .idle) == [.running, .idle])
        #expect(await f.eventually { await f.base.accounts.account(account.id)?.needsReauth == true })
        #expect(f.turnStarts().isEmpty, "no turn is sent on a signed-out account")
        #expect(f.codex.sentMethods().filter { $0 == CodexWire.accountRead }.count == 1)
        let conversation = await f.conversation(session)
        let results = Self.results(conversation)
        #expect(results.count == 1)
        #expect(results.first?.isError == true)
        #expect(results.first?.text?.contains("sign") == true, "\(results.first?.text ?? "")")
        #expect(await f.agent(session)?.lastExit == nil)
        // The app-server holding the stale login is ended, so the next turn reads the credentials again.
        #expect(await f.eventually { f.codex.launchHasExited(0) })
        #expect(await f.eventually { await !f.agents.isProcessRunning(session.agents[0].id) })

        // Signed in again (by hand, say): the next prompt relaunches and runs.
        // The thread the first launch started is resumed.
        try f.codex.enqueue(try Self.withAccountCheck(
            FakeCodex.scenario("resume", launch: 1, dropping: ["thread/items/list", "thread/turns/list"]), answer: Self.signedIn
        ))
        try await f.prompt(session, "again")
        #expect(await events.statuses(of: session.id, from: .idle, until: .idle) == [.running, .idle])
        #expect(f.codex.launchPIDs().count == 2)
        #expect(f.turnTexts() == ["again"])
        #expect(Self.results(await f.conversation(session)).map(\.isError) == [true, false])
        await f.agents.stop([session.agents[0].id])
    }

    /// A restart account switch (#140) on a Codex session with a thread: the thread is retired, and the next prompt starts a
    /// new one (never resumes the old login's) under the new account's `CODEX_HOME`.
    @Test(.timeLimit(.minutes(1)))
    func aRestartAccountSwitchStartsANewThreadUnderTheNewCodexHome() async throws {
        let f = try await Fixture.make()
        defer { f.base.temp.remove() }
        let work = try await f.base.accounts.create(label: "Codex work", provider: .codex)
        let home = try await f.base.accounts.create(label: "Codex home", provider: .codex)
        let session = try await f.codexSession(accountID: work.id)
        let agentID = session.agents[0].id
        try f.codex.enqueue(try Self.withAccountCheck(FakeCodex.scenario("resume", launch: 0), answer: Self.signedIn))
        try f.codex.enqueue(try Self.withAccountCheck(FakeCodex.scenario("turn"), answer: Self.signedIn))
        var events = f.base.hub.subscribe().makeAsyncIterator()

        try await f.prompt(session, "remember 42")
        #expect(await events.statuses(of: session.id, from: .idle, until: .idle) == [.running, .idle])
        let old = try #require(await f.agent(session)?.conversationID)
        #expect(old != Self.turnThread)

        let switched = try await f.manager.setSessionAccount(SetAccountParams(sessionID: session.id, accountID: home.id, restart: true))
        #expect(switched.accountID == home.id)
        #expect(switched.agents[0].conversationID == nil)
        #expect(switched.agents[0].previousConversationIDs == [old])
        #expect(await f.eventually { await !f.agents.isProcessRunning(agentID) })

        try await f.prompt(session, "what was it?")
        #expect(await events.statuses(of: session.id, from: .idle, until: .idle) == [.running, .idle])
        let workHome = await f.base.accounts.credentialDirectory(work.id)
        let homeHome = await f.base.accounts.credentialDirectory(home.id)
        #expect(f.codex.launchCodexHomes() == [workHome.path, homeHome.path])
        #expect(f.codex.sentMethods().filter { $0 == "thread/start" }.count == 2)
        #expect(!f.codex.sentMethods().contains("thread/resume"))
        #expect(f.turnStarts().last?["threadId"] == .string(Self.turnThread))
        let agent = try #require(await f.agent(session))
        #expect(agent.conversationID == Self.turnThread)
        #expect(agent.previousConversationIDs == [old])
        await f.agents.stop([agentID])
    }

    @Test(.timeLimit(.minutes(1)))
    func aSecondTurnAsksOnTheOpenAppServerAndASignedInAnswerRunsIt() async throws {
        let f = try await Fixture.make()
        defer { f.base.temp.remove() }
        let account = try await f.base.accounts.create(label: "Codex work", provider: .codex)
        let session = try await f.codexSession(accountID: account.id)
        let turn = try FakeCodex.scenario("turn")
        // One launch: the first turn after a signed-in check, then a second check (signed out) on the same process.
        let first = try Self.withAccountCheck(turn, answer: Self.signedIn)
        let second = ["#request \(CodexWire.accountRead)", CodexRecorded.answer(CodexWire.accountRead, try CodexAccountClientTests.object(Self.signedOut)), "#hang"]
        try f.codex.enqueue(first + second)
        var events = f.base.hub.subscribe().makeAsyncIterator()

        try await f.prompt(session, "one")
        #expect(await events.statuses(of: session.id, from: .idle, until: .idle) == [.running, .idle])
        #expect(f.turnTexts() == ["one"])
        #expect(await f.base.accounts.account(account.id)?.needsReauth == false)
        try await f.prompt(session, "two")
        #expect(await events.statuses(of: session.id, from: .idle, until: .idle) == [.running, .idle])
        #expect(f.codex.launchPIDs().count == 1, "the check rides the agent's own app-server")
        #expect(f.turnTexts() == ["one"], "the second turn is never sent")
        #expect(f.codex.sentMethods().filter { $0 == CodexWire.accountRead }.count == 2)
        #expect(await f.eventually { await f.base.accounts.account(account.id)?.needsReauth == true })
        #expect(Self.results(await f.conversation(session)).map(\.isError) == [false, true])
        #expect(await f.eventually { f.codex.launchHasExited(0) }, "the signed-out app-server is ended")
        await f.agents.stop([session.agents[0].id])
    }

    @Test(.timeLimit(.minutes(1)))
    func theDefaultAccountAndAnUnreadableCheckNeverBlockATurn() async throws {
        let f = try await Fixture.make()
        defer { f.base.temp.remove() }
        // The default account: no check at all (the recording, unchanged).
        let system = try await f.codexSession(name: "system")
        try f.codex.enqueue(fixture: "turn")
        var events = f.base.hub.subscribe().makeAsyncIterator()
        try await f.prompt(system, "hi")
        #expect(await events.statuses(of: system.id, from: .idle, until: .idle) == [.running, .idle])
        #expect(!f.codex.sentMethods().contains(CodexWire.accountRead))
        await f.agents.stop([system.agents[0].id])

        // An answer that can't be read leaves the account alone and runs the turn.
        let account = try await f.base.accounts.create(label: "Codex work", provider: .codex)
        let pinned = try await f.codexSession(name: "pinned", accountID: account.id)
        try f.codex.enqueue(try Self.withAccountCheck(FakeCodex.scenario("turn"), answer: #"{"account":{"type":7}}"#))
        try await f.prompt(pinned, "hi")
        #expect(await events.statuses(of: pinned.id, from: .idle, until: .idle) == [.running, .idle])
        #expect(f.turnStarts().count == 2)
        #expect(await f.base.accounts.account(account.id)?.needsReauth == false)
        #expect(Self.results(await f.conversation(pinned)).map(\.isError) == [false])
        await f.agents.stop([pinned.agents[0].id])
    }

    // MARK: Usage keying

    @Test(.timeLimit(.minutes(1)))
    func liveRateLimitsOfTheDefaultAccountGoUnderCodexsSystemID() async throws {
        let cache = RecordingHostCache()
        let f = try await Fixture.make(hostCache: cache)
        defer { f.base.temp.remove() }
        let session = try await f.codexSession()
        try f.codex.enqueue(fixture: "turn")
        var events = f.base.hub.subscribe().makeAsyncIterator()
        try await f.prompt(session, "hi")
        #expect(await events.statuses(of: session.id, from: .idle, until: .idle) == [.running, .idle])
        let usage = await cache.usage
        #expect(!usage.isEmpty)
        #expect(usage.allSatisfy { $0.account == Account.systemID(for: .codex) }, "\(usage.map(\.account))")
        // The recording's updates (2 %, then 3 % of the five-hour window), by length.
        #expect(usage.first?.fiveHour == UsageWindow(utilization: 0.02, resetsAt: Date(timeIntervalSince1970: 1_793_497_394), durationMinutes: 300))
        #expect(usage.first?.sevenDay?.durationMinutes == 10_080)
        await f.agents.stop([session.agents[0].id])
    }

    @Test(.timeLimit(.minutes(1)))
    func aCodexThatExitsMidTurnFailsTheTurnAndClosesItsOpenCommand() async throws {
        let f = try await Fixture.make()
        defer { f.base.temp.remove() }
        let session = try await f.codexSession()
        let (steps, commandID) = try Self.turnCutAtTheCommand(then: ["#stderr boom", "#exit 3"])
        try f.codex.enqueue(steps)
        var events = f.base.hub.subscribe().makeAsyncIterator()

        try await f.prompt(session, "Run `ls -la`")
        #expect(await events.statuses(of: session.id, from: .idle, until: .stopped) == [.running, .stopped])
        let agent = try #require(await f.agent(session))
        #expect(agent.lastExit?.reason == .crashed)
        #expect(agent.lastExit?.message == "Codex exited with status 3: boom")
        let conversation = await f.conversation(session)
        #expect(conversation.toolResults[commandID] == ToolResult(
            toolUseID: commandID, content: "Codex exited before this finished", isError: true, truncated: false
        ))
        // The row closes before the exit shows.
        let exitIndex = try #require(conversation.items.firstIndex { if case .processExit = $0 { true } else { false } })
        #expect(exitIndex == conversation.items.count - 1)
        #expect(Self.results(conversation).isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func aStopMidTurnClosesTheOpenCommandAsStopped() async throws {
        let f = try await Fixture.make()
        defer { f.base.temp.remove() }
        let session = try await f.codexSession()
        let (steps, commandID) = try Self.turnCutAtTheCommand(then: ["#hang"])
        try f.codex.enqueue(steps)

        try await f.prompt(session, "Run `ls -la`")
        #expect(await f.eventually { Self.hasToolUse(commandID, in: await f.conversation(session)) })
        await f.agents.stop([session.agents[0].id])
        let conversation = await f.conversation(session)
        #expect(conversation.toolResults[commandID] == ToolResult(toolUseID: commandID, content: "Stopped", isError: true, truncated: false))
        #expect(Self.results(conversation).map(\.subtype) == ["stopped"])
    }

    // MARK: Beside Claude, and the queue

    @Test(.timeLimit(.minutes(1)))
    func aClaudeAgentInTheSameDaemonIsUnaffected() async throws {
        let f = try await Fixture.make()
        defer { f.base.temp.remove() }
        let project = try await f.project()
        let claude = try await f.manager.createSession(SessionCreateParams(projectID: project.id, name: "claude", workspace: .root)).session
        let codex = try await f.codexSession()
        try f.base.fake.enqueue(FakeLine.textTurn(reply: "Hi from Claude"))
        try f.codex.enqueue(fixture: "turn")
        var events = f.base.hub.subscribe().makeAsyncIterator()

        try await f.prompt(codex, "Run `ls -la`")
        #expect(await events.statuses(of: codex.id, from: .idle, until: .idle) == [.running, .idle])
        try await f.prompt(claude, "hello")
        #expect(await events.statuses(of: claude.id, from: .idle, until: .idle) == [.running, .idle])

        let claudeAgent = try #require(await f.agent(claude))
        #expect(claudeAgent.resolvedProvider == .claude)
        let claudeID = try #require(claudeAgent.conversationID)
        #expect(UUID(uuidString: claudeID) != nil, "the daemon still mints Claude's session id")
        let argv = try #require(f.base.fake.launches().first)
        #expect(argv.contains("--session-id"))
        #expect(f.base.fake.launchEnvironments().first?["CODEX_HOME"] == nil)
        #expect(f.codex.launches().count == 1)
        #expect(await f.agent(codex)?.conversationID == Self.turnThread)
        await f.agents.stop([claude.agents[0].id, codex.agents[0].id])
    }

    @Test(.timeLimit(.minutes(1)))
    func aPromptWhileCodexIsBusyIsQueuedAndSentAfterTheTurn() async throws {
        let f = try await Fixture.make()
        defer { f.base.temp.remove() }
        let session = try await f.codexSession()
        // One process, two turns; the first one held open until the second prompt is queued behind it.
        var steps = try FakeCodex.scenario("resume", launch: 0)
        let started = try #require(steps.firstIndex { $0.contains(#""method":"turn/started""#) })
        steps.insert("#waitfile first-turn", at: started + 1)
        try f.codex.enqueue(steps)

        try await f.prompt(session, "remember 42")
        #expect(await f.agents.isInTurn(session.agents[0].id))
        try await f.prompt(session, "what was it?")
        #expect(await f.eventually { await f.conversation(session).queue?.items.count == 1 })
        // The first turn is still held: only its prompt reached Codex.
        #expect(await f.eventually { f.turnTexts() == ["remember 42"] })
        try f.codex.touch("first-turn")
        #expect(await f.eventually { Self.results(await f.conversation(session)).count == 2 })
        #expect(await f.waitUntilSettled(session))

        #expect(f.codex.launches().count == 1)
        #expect(f.turnTexts() == ["remember 42", "what was it?"])
        #expect(Self.results(await f.conversation(session)).map(\.subtype) == ["success", "success"])
        #expect(await f.conversation(session).queue?.items.isEmpty ?? true)
        await f.agents.stop([session.agents[0].id])
    }
}
