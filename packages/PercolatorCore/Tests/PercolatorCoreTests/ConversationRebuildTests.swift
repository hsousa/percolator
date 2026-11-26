import Foundation
import Synchronization
import Testing
import PercolatorProtocol
@testable import PercolatorCore
import UniformTypeIdentifiers

/// A conversation rebuilt from Claude's transcript shows the turn results recorded in the agent's `TurnLog` (Claude never
/// writes its `result` line to the transcript).
@Suite(.timeLimit(.minutes(1))) struct ConversationRebuildTests {
    static let conversationID = "00000000-0000-4000-8000-0000000000bb"
    static let t0 = ManagerFixture.now

    /// A daemon clock the test moves.
    final class StepClock: Sendable {
        private let value: Mutex<Date>
        init(_ date: Date) { value = Mutex(date) }
        func set(_ date: Date) { value.withLock { $0 = date } }
        var now: @Sendable () -> Date { { [self] in value.withLock { $0 } } }
    }

    // MARK: Synthetic transcript lines (the shapes `ClaudeAdapter` reads in transcript mode; not recorded fixtures)

    static func stamp(_ date: Date) -> String {
        date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    }

    static func user(_ text: String, at date: Date?, uuid: String = UUID().uuidString) -> String {
        let timestamp = date.map { #","timestamp":"\#(stamp($0))""# } ?? ""
        return #"{"type":"user","uuid":"\#(uuid)"\#(timestamp),"message":{"role":"user","content":"\#(text)"}}"#
    }

    static func assistant(_ text: String, id: String, at date: Date?) -> String {
        let timestamp = date.map { #","timestamp":"\#(stamp($0))""# } ?? ""
        return #"{"type":"assistant"\#(timestamp),"message":{"id":"\#(id)","role":"assistant","content":[{"type":"text","text":"\#(text)"}]}}"#
    }

    static func command(_ name: String, at date: Date) -> String {
        #"{"type":"user","uuid":"\#(UUID().uuidString)","timestamp":"\#(stamp(date))","message":{"role":"user","content":"<command-name>/\#(name)</command-name>\n<command-message>\#(name)</command-message>\n<command-args></command-args>"}}"#
    }

    static func transcript(_ lines: [String]) -> Data {
        Data(lines.map { $0 + "\n" }.joined().utf8)
    }

    static func result(_ text: String, isError: Bool = false, durationMs: Int? = 1200, cost: Double? = 0.01) -> TurnResult {
        TurnResult(isError: isError, subtype: "success", text: text, durationMs: durationMs, costUSD: cost)
    }

    static func log(for session: Session, in f: ManagerFixture) -> TurnLog {
        TurnLog(directory: f.paths.projectDirectory(session.projectID).appending(path: "turns", directoryHint: .isDirectory))
    }

    /// Points the session's agent at `transcript` as Claude session `id`.
    static func install(_ transcript: Data, as id: String = conversationID, for session: Session, in f: ManagerFixture) async throws {
        try await f.store.updateSession(session.id) { $0.agents[0].conversationID = id }
        let url = f.transcriptURL(for: id)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try transcript.write(to: url)
    }

    static func turnResults(_ conversation: Conversation) -> [Int: TurnResult] {
        var results: [Int: TurnResult] = [:]
        for (index, item) in conversation.items.enumerated() {
            if case .turnResult(let result) = item { results[index] = result }
        }
        return results
    }

    static func userTexts(_ conversation: Conversation) -> [String] {
        conversation.items.compactMap { if case let .user(message) = $0 { message.text } else { nil } }
    }

    // MARK: Provider-neutral records (`RebuiltHistory`)

    @Test func historyThatCarriesItsTurnResultsSkipsTheTurnLogMerge() {
        var history = ClaudeTranscripts.history(from: Self.transcript([Self.user("hi", at: Self.t0 + 1), Self.assistant("Hi", id: "msg_1", at: Self.t0 + 2)]))
        let turns = [TurnLog.Entry(at: Self.t0 + 3, result: Self.result("logged"))]
        #expect(Self.turnResults(AgentSupervisor.rebuildConversation(history, turns: turns)) == [2: Self.result("logged")])

        history.hasTurnResults = true
        // The provider's own result is the only one: the log's would be a duplicate.
        history.records.append(HistoryRecord(events: [.turnCompleted(Self.result("own"))], timestamp: Self.t0 + 3))
        #expect(Self.turnResults(AgentSupervisor.rebuildConversation(history, turns: turns)) == [2: Self.result("own")])
    }

    @Test func recordsWithoutTimestampsMergeSafely() throws {
        let user = ClaudeTranscripts.history(from: Self.transcript([Self.user("hi", at: nil)])).records
        let reply = ClaudeTranscripts.history(from: Self.transcript([Self.assistant("Hi", id: "msg_1", at: nil)])).records
        try #require(user.count == 1 && reply.count == 1)
        #expect(user[0].timestamp == nil)
        let turns = [TurnLog.Entry(at: Self.t0 + 3, result: Self.result("logged"))]

        // No timed record at all: nothing to place a result after, so none is merged.
        let untimed = RebuiltHistory(records: user + reply, info: nil, contextUsage: nil, hasTurnResults: false)
        #expect(Self.userTexts(AgentSupervisor.rebuildConversation(untimed, turns: turns)) == ["hi"])
        #expect(Self.turnResults(AgentSupervisor.rebuildConversation(untimed, turns: turns)).isEmpty)

        // An untimed record after a timed one counts as its time; one before every timed record is no anchor.
        let empty = HistoryRecord(events: [], timestamp: nil)
        let mixed = RebuiltHistory(
            records: [empty, HistoryRecord(events: user[0].events, timestamp: Self.t0 + 1), reply[0], empty], info: nil, contextUsage: nil,
            hasTurnResults: false
        )
        #expect(Self.turnResults(AgentSupervisor.rebuildConversation(mixed, turns: turns)) == [2: Self.result("logged")])
        #expect(AgentSupervisor.rebuildConversation(RebuiltHistory(records: [], info: nil, contextUsage: nil, hasTurnResults: false), turns: turns).items.isEmpty)
    }

    @Test func aTaskNotificationRebuildsAsANoticeBetweenTurnsNotAPrompt() {
        let xml = #"<task-notification>\n<task-id>b1</task-id>\n<tool-use-id>toolu_1</tool-use-id>\n<output-file>/tmp/tasks/b1.output</output-file>\n<status>completed</status>\n<summary>Tests finished</summary>\n</task-notification>"#
        let notification = #"{"type":"user","uuid":"n1","timestamp":"\#(Self.stamp(Self.t0 + 4))","origin":{"kind":"task-notification","producer":"session-task","runId":"r1"},"message":{"role":"user","content":"\#(xml)"}}"#
        let history = ClaudeTranscripts.history(from: Self.transcript([
            Self.user("run the tests in background", at: Self.t0 + 1),
            Self.assistant("Started", id: "msg_1", at: Self.t0 + 2),
            notification,
            Self.assistant("Tests passed", id: "msg_2", at: Self.t0 + 5),
        ]))
        let turns = [TurnLog.Entry(at: Self.t0 + 3, result: Self.result("first")), TurnLog.Entry(at: Self.t0 + 6, result: Self.result("second"))]
        let conversation = AgentSupervisor.rebuildConversation(history, turns: turns)
        #expect(Self.userTexts(conversation) == ["run the tests in background"])
        let kinds = conversation.items.map { item -> String in
            switch item {
            case let .user(message): "user:\(message.text)"
            case .assistant: "assistant"
            case let .notice(notice): "notice:\(notice.text)"
            case .turnResult: "result"
            default: "other"
            }
        }
        #expect(kinds == ["user:run the tests in background", "assistant", "result", "notice:Background task completed: Tests finished", "assistant", "result"])
    }

    /// Two FakeClaude turns (results at t0+3 and t0+6), then the transcript Claude would have written for them
    /// (prompts at t0+1 and t0+4, replies at t0+2 and t0+5). Returns the live conversation, taken before the agent stops.
    static func twoLiveTurns(in f: ManagerFixture, clock: StepClock) async throws -> (session: Session, agent: AgentID, live: Conversation) {
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        try f.fake.enqueue(FakeLine.textTurn(reply: "One") + ["#await", FakeLine.text("Two", messageID: "msg_2"), FakeLine.result("Two")])
        var events = f.hub.subscribe().makeAsyncIterator()
        clock.set(t0 + 3)
        try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "first"))
        _ = await events.statuses(of: session.id, from: .idle, until: .idle)
        clock.set(t0 + 6)
        try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "second"))
        _ = await events.statuses(of: session.id, from: .idle, until: .idle)
        let log = log(for: session, in: f)
        #expect(await TerminalProbe.eventually { log.read(agent).count == 2 })
        let live = await f.agents.conversation(of: agent)

        let id = try #require(await f.store.session(session.id)?.agents[0].conversationID)
        try await install(transcript([
            user("first", at: t0 + 1), assistant("One", id: "msg_1", at: t0 + 2),
            user("second", at: t0 + 4), assistant("Two", id: "msg_2", at: t0 + 5),
        ]), as: id, for: session, in: f)
        await f.agents.stop([agent])
        return (session, agent, live)
    }

    // MARK: Through the supervisor

    @Test(.timeLimit(.minutes(1)))
    func anEvictedConversationIsRebuiltWithTheSameTurnResults() async throws {
        let clock = StepClock(Self.t0)
        let f = try await ManagerFixture.make(recordTurns: true, agentNow: clock.now, conversationIdleTimeout: .zero)
        defer { f.temp.remove() }
        let (_, agent, live) = try await Self.twoLiveTurns(in: f, clock: clock)
        let liveResults = Self.turnResults(live)
        #expect(liveResults.keys.sorted() == [2, 5])

        #expect(await f.agents.evictIdleConversations() == [agent])
        let (snapshot, _) = try await f.agents.subscribe(agent)
        #expect(snapshot.firstIndex == 0)
        #expect(snapshot.conversation.items.count == live.items.count)
        #expect(Self.turnResults(snapshot.conversation) == liveResults)
    }

    @Test(.timeLimit(.minutes(1)))
    func aRestartedDaemonRebuildsTheTurnResults() async throws {
        let clock = StepClock(Self.t0)
        let f = try await ManagerFixture.make(recordTurns: true, agentNow: clock.now)
        defer { f.temp.remove() }
        let (_, agent, live) = try await Self.twoLiveTurns(in: f, clock: clock)

        let home = f.temp.url.path
        let fresh = AgentSupervisor(
            store: f.store, accounts: f.accounts, configs: ProjectConfigs(loader: ConfigLoader(paths: f.paths), worktrees: WorktreeService()),
            environment: { ["PATH": "/usr/bin:/bin", "HOME": home] }, paths: f.paths
        )
        let (snapshot, _) = try await fresh.subscribe(agent)
        #expect(Self.turnResults(snapshot.conversation) == Self.turnResults(live))
        #expect(Self.turnResults(snapshot.conversation).count == 2)
    }

    /// There is no session delete or project remove in the protocol, so archive is the only end of an agent: it keeps the log.
    @Test(.timeLimit(.minutes(1)))
    func anArchivedAgentKeepsItsLogAndRebuildsWithItsFooters() async throws {
        let clock = StepClock(Self.t0)
        let f = try await ManagerFixture.make(recordTurns: true, agentNow: clock.now)
        defer { f.temp.remove() }
        let (session, agent, live) = try await Self.twoLiveTurns(in: f, clock: clock)

        _ = try await f.manager.archiveSession(SessionArchiveParams(sessionID: session.id, removeWorktree: false, force: false))
        #expect(Self.log(for: session, in: f).read(agent).count == 2)

        let (snapshot, _) = try await f.agents.subscribe(agent)
        #expect(Self.turnResults(snapshot.conversation) == Self.turnResults(live))
        #expect(Self.turnResults(snapshot.conversation).count == 2)
    }

    @Test(.timeLimit(.minutes(1)))
    func aBlockedSlashCommandShowsItsErrorAfterTheCommand() async throws {
        let f = try await ManagerFixture.make(recordTurns: true)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        // Claude records the command line and nothing else; only the daemon saw the error result.
        try await Self.install(Self.transcript([Self.command("model", at: Self.t0 + 1)]), for: session, in: f)
        let blocked = Self.result("/model isn't available in this environment.", isError: true, durationMs: nil, cost: nil)
        try Self.log(for: session, in: f).append(blocked, at: Self.t0 + 2, for: agent)

        let (snapshot, _) = try await f.agents.subscribe(agent)
        #expect(Self.userTexts(snapshot.conversation) == ["/model"])
        #expect(snapshot.conversation.items.count == 2)
        #expect(snapshot.conversation.items.last == .turnResult(blocked))
    }

    /// Claude records an unavailable command (`/plugin`) only as two `system`/`local_command` lines, no `<command-name>` user line.
    static func unavailableCommand(_ name: String, at date: Date) -> [String] {
        [
            #"{"type":"system","subtype":"local_command","content":"\#(name)","uuid":"\#(UUID().uuidString)","timestamp":"\#(stamp(date))"}"#,
            #"{"type":"system","subtype":"local_command","content":"<local-command-stdout>\#(name) isn't available in this environment.</local-command-stdout>","commandOutcome":{"kind":"unavailable_headless"},"uuid":"\#(UUID().uuidString)","timestamp":"\#(stamp(date))"}"#,
        ]
    }

    @Test(.timeLimit(.minutes(1)))
    func anUnavailableSlashCommandShowsItsPromptBeforeItsFooter() async throws {
        let f = try await ManagerFixture.make(recordTurns: true)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        try await Self.install(Self.transcript(
            [Self.user("first", at: Self.t0 + 1), Self.assistant("One", id: "msg_1", at: Self.t0 + 2)]
                + Self.unavailableCommand("/plugin", at: Self.t0 + 10)
        ), for: session, in: f)
        let log = Self.log(for: session, in: f)
        let prior = Self.result("One")
        let blocked = Self.result("/plugin isn't available in this environment.", isError: true, durationMs: nil, cost: nil)
        try log.append(prior, at: Self.t0 + 3, for: agent)
        try log.append(blocked, at: Self.t0 + 10.5, for: agent)

        let (snapshot, _) = try await f.agents.subscribe(agent)
        #expect(Self.userTexts(snapshot.conversation) == ["first", "/plugin"])
        #expect(snapshot.conversation.items.count == 5)
        #expect(Self.turnResults(snapshot.conversation) == [2: prior, 4: blocked])
    }

    @Test(.timeLimit(.minutes(1)))
    func aModelCommandStillRebuildsFromItsCommandLine() async throws {
        let f = try await ManagerFixture.make(recordTurns: true)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        try await Self.install(Self.transcript([
            Self.user("first", at: Self.t0 + 1), Self.assistant("One", id: "msg_1", at: Self.t0 + 2), Self.command("model haiku", at: Self.t0 + 10),
            #"{"type":"user","isMeta":true,"uuid":"c1","timestamp":"\#(Self.stamp(Self.t0 + 10.03))","message":{"role":"user","content":"<local-command-caveat>Caveat.</local-command-caveat>"}}"#,
            #"{"type":"user","uuid":"o1","timestamp":"\#(Self.stamp(Self.t0 + 10.04))","message":{"role":"user","content":"<local-command-stdout>Set model to Haiku</local-command-stdout>"}}"#,
        ]), for: session, in: f)
        let log = Self.log(for: session, in: f)
        let prior = Self.result("One"), done = Self.result("Set model to Haiku", durationMs: nil, cost: nil)
        try log.append(prior, at: Self.t0 + 3, for: agent)
        try log.append(done, at: Self.t0 + 10.5, for: agent)

        let (snapshot, _) = try await f.agents.subscribe(agent)
        #expect(Self.userTexts(snapshot.conversation).count == 2)
        #expect(Self.turnResults(snapshot.conversation) == [2: prior, 4: done])
    }

    @Test(.timeLimit(.minutes(1)))
    func aRealisticTranscriptPlacesEachResultAfterItsTurn() async throws {
        let f = try await ManagerFixture.make(recordTurns: true)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        let queue = #"{"type":"queue-operation","operation":"enqueue","timestamp":"\#(Self.stamp(Self.t0 + 0.5))","content":"first"}"#
        let attachment = #"{"type":"attachment","timestamp":"\#(Self.stamp(Self.t0 + 1.2))","attachment":{"type":"hook_success"}}"#
        // The caveat is stamped ~30 ms after its command; the second reply is stamped earlier than the first (out of order).
        let caveat = #"{"type":"user","isMeta":true,"uuid":"c1","timestamp":"\#(Self.stamp(Self.t0 + 10.03))","message":{"role":"user","content":"<local-command-caveat>Caveat.</local-command-caveat>"}}"#
        try await Self.install(Self.transcript(
            [queue, Self.user("first", at: Self.t0 + 1), attachment, Self.assistant("One", id: "msg_1", at: Self.t0 + 2.4), Self.assistant("Two", id: "msg_2", at: Self.t0 + 2.2)]
                + [Self.command("model haiku", at: Self.t0 + 10), caveat]
                + Self.unavailableCommand("/plugin", at: Self.t0 + 20)
                + [Self.user("last", at: Self.t0 + 30), Self.assistant("Done", id: "msg_3", at: Self.t0 + 31)]
        ), for: session, in: f)
        let log = Self.log(for: session, in: f)
        let first = Self.result("first"), model = Self.result("model"), plugin = Self.result("plugin", isError: true), last = Self.result("last")
        try log.append(first, at: Self.t0 + 3, for: agent)
        try log.append(model, at: Self.t0 + 10.5, for: agent)
        try log.append(plugin, at: Self.t0 + 20.5, for: agent)
        try log.append(last, at: Self.t0 + 32, for: agent)

        let (snapshot, _) = try await f.agents.subscribe(agent)
        // first(0) One(1) Two(2) [first](3) /model(4) [model](5) /plugin(6) [plugin](7) last(8) Done(9) [last](10)
        #expect(Self.userTexts(snapshot.conversation) == ["first", "/model haiku", "/plugin", "last"])
        #expect(Self.turnResults(snapshot.conversation) == [3: first, 5: model, 7: plugin, 10: last])
        #expect(snapshot.conversation.items.count == 11)
    }

    /// A turn hanging in FakeClaude, with `partial` streamed (so the process is up and mid-turn).
    static func hangingTurn(in f: ManagerFixture) async throws -> (session: Session, agent: AgentID) {
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        try f.fake.enqueue(["#await", FakeLine.initialize(sessionID: conversationID), FakeLine.text("partial"), "#hang"])
        try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "go"))
        #expect(await TerminalProbe.eventually { await f.agents.conversation(of: agent).items.count >= 2 })
        return (session, agent)
    }

    @Test(.timeLimit(.minutes(1)))
    func aShutdownMidTurnDoesNotRecordAStoppedResult() async throws {
        let f = try await ManagerFixture.make(recordTurns: true)
        defer { f.temp.remove() }
        let (session, agent) = try await Self.hangingTurn(in: f)
        try await Self.install(Self.transcript([Self.user("go", at: Date.now - 60), Self.assistant("partial", id: "msg_1", at: Date.now - 59)]), for: session, in: f)

        await f.agents.shutdown()
        #expect(Self.log(for: session, in: f).read(agent).filter { $0.result.subtype == "stopped" }.isEmpty)

        let home = f.temp.url.path
        let fresh = AgentSupervisor(
            store: f.store, accounts: f.accounts, configs: ProjectConfigs(loader: ConfigLoader(paths: f.paths), worktrees: WorktreeService()),
            environment: { ["PATH": "/usr/bin:/bin", "HOME": home] }, paths: f.paths
        )
        let (snapshot, _) = try await fresh.subscribe(agent)
        #expect(Self.userTexts(snapshot.conversation) == ["go"])
        #expect(Self.turnResults(snapshot.conversation).isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func aUserStopMidTurnRecordsExactlyOneStoppedResult() async throws {
        let f = try await ManagerFixture.make(recordTurns: true)
        defer { f.temp.remove() }
        let (session, agent) = try await Self.hangingTurn(in: f)

        await f.agents.stop([agent])
        let entries = Self.log(for: session, in: f).read(agent)
        #expect(entries.map(\.result.subtype) == ["stopped"])
    }

    @Test(.timeLimit(.minutes(1)))
    func afterAClearTheOldSessionsResultsAreNotShown() async throws {
        let f = try await ManagerFixture.make(recordTurns: true)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        let log = Self.log(for: session, in: f)
        // Results of the conversation before `/clear`...
        try log.append(Self.result("old one"), at: Self.t0 + 2, for: agent)
        try log.append(Self.result("old two"), at: Self.t0 + 4, for: agent)
        // ...then the agent points at a new Claude session, whose transcript starts later.
        try await Self.install(Self.transcript([
            Self.user("fresh", at: Self.t0 + 100), Self.assistant("Fresh", id: "msg_9", at: Self.t0 + 101),
        ]), as: "00000000-0000-4000-8000-0000000000cc", for: session, in: f)
        let fresh = Self.result("fresh")
        try log.append(fresh, at: Self.t0 + 102, for: agent)

        let (snapshot, _) = try await f.agents.subscribe(agent)
        #expect(Self.userTexts(snapshot.conversation) == ["fresh"])
        #expect(Self.turnResults(snapshot.conversation) == [2: fresh])
    }

    @Test(.timeLimit(.minutes(1)))
    func aTranscriptWithoutALogRebuildsAsBefore() async throws {
        let f = try await ManagerFixture.make(recordTurns: true)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        try await Self.install(Self.transcript([
            Self.user("hi", at: Self.t0 + 1), Self.assistant("Hello", id: "msg_1", at: Self.t0 + 2),
        ]), for: session, in: f)

        let (snapshot, _) = try await f.agents.subscribe(session.agents[0].id)
        #expect(snapshot.conversation.items.count == 2)
        #expect(Self.turnResults(snapshot.conversation).isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func aLogWithoutATranscriptShowsNothing() async throws {
        let f = try await ManagerFixture.make(recordTurns: true)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        try Self.log(for: session, in: f).append(Self.result("orphan"), at: Self.t0, for: agent)
        // Pointing at a transcript that doesn't exist, and at none at all.
        try await f.store.updateSession(session.id) { $0.agents[0].conversationID = Self.conversationID }
        #expect(try await f.agents.subscribe(agent).snapshot.conversation.items.isEmpty)
        try await f.store.updateSession(session.id) { $0.agents[0].conversationID = nil }
        await f.agents.discardConversation(agent)
        #expect(try await f.agents.subscribe(agent).snapshot.conversation.items.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func aCorruptLogStillRebuildsTheTranscript() async throws {
        let f = try await ManagerFixture.make(recordTurns: true)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        try await Self.install(Self.transcript([
            Self.user("hi", at: Self.t0 + 1), Self.assistant("Hello", id: "msg_1", at: Self.t0 + 2),
        ]), for: session, in: f)
        let log = Self.log(for: session, in: f)
        let url = try #require(log.url(for: agent))
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not json\n{\"at\":\"yesterday\",\"result\":{}}\n\u{00}\u{01}garbage".utf8).write(to: url)
        let kept = Self.result("kept")
        try log.append(kept, at: Self.t0 + 3, for: agent)

        let (snapshot, _) = try await f.agents.subscribe(agent)
        #expect(Self.userTexts(snapshot.conversation) == ["hi"])
        #expect(Self.turnResults(snapshot.conversation) == [2: kept])
    }

    // MARK: The merge itself

    @Test func aTailCutTranscriptDropsResultsOlderThanItsFirstLine() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let early = [Self.user("early", at: Self.t0 + 1), Self.assistant("Early", id: "msg_1", at: Self.t0 + 2)]
        let late = [
            Self.user("late", at: Self.t0 + 4), Self.assistant("Late", id: "msg_2", at: Self.t0 + 5),
            Self.user("last", at: Self.t0 + 7), Self.assistant("Last", id: "msg_3", at: Self.t0 + 8),
        ]
        let url = temp.url.appending(path: "t.jsonl")
        try Self.transcript(early + late).write(to: url)
        let tail = ClaudeTranscripts.readTail(of: url, limit: Self.transcript(late).count)
        #expect(tail == Self.transcript(late))

        let entries = [
            TurnLog.Entry(at: Self.t0 + 3, result: Self.result("early")),
            TurnLog.Entry(at: Self.t0 + 6, result: Self.result("late")),
            TurnLog.Entry(at: Self.t0 + 9, result: Self.result("last")),
        ]
        let conversation = AgentSupervisor.rebuildConversation(claude: tail, turns: entries)
        #expect(Self.userTexts(conversation) == ["late", "last"])
        #expect(Self.turnResults(conversation) == [2: Self.result("late"), 5: Self.result("last")])
    }

    /// The date as the adapter parses it back from the line (whole milliseconds).
    static func parsed(_ date: Date) -> Date? { ClaudeAdapter.timestamp(stamp(date)) }

    @Test(arguments: [false, true])
    func rebuiltMessagesCarryTheirLinesTimestampWithOrWithoutTurnResults(_ timed: Bool) throws {
        let transcript = Self.transcript([
            Self.user("hi", at: Self.t0),
            Self.assistant("a", id: "m", at: Self.t0 + 2),
            Self.assistant("b", id: "m", at: Self.t0 + 3),
        ])
        let turns = timed ? [TurnLog.Entry(at: Self.t0 + 4, result: Self.result("done"))] : []
        let conversation = AgentSupervisor.rebuildConversation(claude: transcript, turns: turns)
        guard case let .user(user)? = conversation.items.first, case let .assistant(assistant)? = conversation.items.dropFirst().first else {
            Issue.record("unexpected items \(conversation.items)"); return
        }
        #expect(user.sentAt == Self.parsed(Self.t0))
        #expect(user.sentAt != nil)
        // A message streamed over several lines is stamped with the first line's time.
        #expect(assistant.sentAt == Self.parsed(Self.t0 + 2))
        #expect(assistant.blocks.count == 2)
    }

    @Test func rebuiltMessagesWithoutATimestampHaveNoSentAt() {
        let transcript = Self.transcript([Self.user("hi", at: nil), Self.assistant("a", id: "m", at: nil)])
        let conversation = AgentSupervisor.rebuildConversation(claude: transcript, turns: [])
        guard case let .user(user)? = conversation.items.first, case let .assistant(assistant)? = conversation.items.dropFirst().first else {
            Issue.record("unexpected items \(conversation.items)"); return
        }
        #expect(user.sentAt == nil && assistant.sentAt == nil)
    }

    @Test func resultsAtTheSamePositionKeepFileOrder() {
        let transcript = Self.transcript([Self.user("hi", at: Self.t0 + 1), Self.assistant("Hello", id: "msg_1", at: Self.t0 + 2)])
        let first = Self.result("first"), second = Self.result("second"), third = Self.result("third")
        let entries = [
            TurnLog.Entry(at: Self.t0 + 3, result: first),
            TurnLog.Entry(at: Self.t0 + 3, result: second),
            TurnLog.Entry(at: Self.t0 + 4, result: third),
        ]
        let conversation = AgentSupervisor.rebuildConversation(claude: transcript, turns: entries)
        #expect(conversation.items.count == 5)
        #expect(Array(conversation.items.suffix(3)) == [.turnResult(first), .turnResult(second), .turnResult(third)])
    }

    @Test func aResultAtALinesTimestampGoesAfterIt() {
        let transcript = Self.transcript([
            Self.user("one", at: Self.t0 + 1), Self.assistant("One", id: "msg_1", at: Self.t0 + 2), Self.user("two", at: Self.t0 + 3),
        ])
        let conversation = AgentSupervisor.rebuildConversation(claude: transcript, turns: [TurnLog.Entry(at: Self.t0 + 2, result: Self.result("one"))])
        #expect(Self.turnResults(conversation) == [2: Self.result("one")])
    }

    @Test func linesWithoutATimestampInheritThePreviousOne() {
        let transcript = Self.transcript([
            Self.user("one", at: nil), Self.user("two", at: Self.t0 + 1), Self.assistant("Two", id: "msg_1", at: nil), Self.user("three", at: Self.t0 + 5),
        ])
        let conversation = AgentSupervisor.rebuildConversation(claude: transcript, turns: [
            // Older than every timed line: dropped.
            TurnLog.Entry(at: Self.t0, result: Self.result("dropped")),
            // The untimed reply counts as t0+1, so this goes after it.
            TurnLog.Entry(at: Self.t0 + 2, result: Self.result("two")),
        ])
        #expect(Self.userTexts(conversation) == ["one", "two", "three"])
        #expect(Self.turnResults(conversation) == [3: Self.result("two")])
    }

    @Test func aLineWithAnOlderTimestampPullsEarlierResultsBackToTheLastLineNoNewerThanThem() {
        // Items: one(0) One(1) two(2) Late(3) three(4); the reply "Late" is stamped t0+3, older than the prompt before it.
        let transcript = Self.transcript([
            Self.user("one", at: Self.t0 + 1), Self.assistant("One", id: "msg_1", at: Self.t0 + 2), Self.user("two", at: Self.t0 + 10),
            Self.assistant("Late", id: "msg_2", at: Self.t0 + 3), Self.user("three", at: Self.t0 + 12),
        ])
        let early = Self.result("early"), middle = Self.result("middle"), later = Self.result("later")
        let conversation = AgentSupervisor.rebuildConversation(claude: transcript, turns: [
            // The last line stamped <= t0+2 is "One": position 2.
            TurnLog.Entry(at: Self.t0 + 2, result: early),
            // Plain stamps would stop before the t0+10 prompt (position 2); the last line stamped <= t0+5 is "Late": position 4.
            TurnLog.Entry(at: Self.t0 + 5, result: middle),
            // Still before "three" (t0+12); the last line stamped <= t0+11 is "Late" too.
            TurnLog.Entry(at: Self.t0 + 11, result: later),
        ])
        #expect(Self.turnResults(conversation) == [2: early, 5: middle, 6: later])
        #expect(Self.userTexts(conversation) == ["one", "two", "three"])
        #expect(conversation.items.count == 8)
    }

    @Test func sidechainMetaAndToolResultLinesAddNoItemsButTheirTimesCount() {
        let toolUse = #"{"type":"assistant","timestamp":"\#(Self.stamp(Self.t0 + 2))","message":{"id":"msg_1","role":"assistant","content":[{"type":"tool_use","id":"toolu_1","name":"Bash","input":{}}]}}"#
        let sidechain = #"{"type":"assistant","isSidechain":true,"timestamp":"\#(Self.stamp(Self.t0 + 3))","message":{"id":"msg_s","role":"assistant","content":[{"type":"text","text":"sub"}]}}"#
        let meta = #"{"type":"user","isMeta":true,"uuid":"m1","timestamp":"\#(Self.stamp(Self.t0 + 4))","message":{"role":"user","content":"injected"}}"#
        let toolResult = #"{"type":"user","uuid":"r1","timestamp":"\#(Self.stamp(Self.t0 + 5))","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_1","content":"ok"}]}}"#
        let transcript = Self.transcript([Self.user("one", at: Self.t0 + 1), toolUse, sidechain, meta, toolResult, Self.user("two", at: Self.t0 + 8)])
        let plain = AgentSupervisor.rebuildConversation(claude: transcript, turns: [])
        #expect(plain.items.count == 3)
        #expect(plain.toolResults["toolu_1"]?.content == "ok")
        #expect(Self.userTexts(plain) == ["one", "two"])

        let early = Self.result("early"), done = Self.result("done")
        let conversation = AgentSupervisor.rebuildConversation(claude: transcript, turns: [
            TurnLog.Entry(at: Self.t0 + 4, result: early),
            TurnLog.Entry(at: Self.t0 + 6, result: done),
        ])
        // Both follow the tool-use reply (item 1) and precede the next prompt, which is item 2 without them.
        #expect(Self.turnResults(conversation) == [2: early, 3: done])
        #expect(conversation.items.count == 5)
        #expect(Self.userTexts(conversation) == ["one", "two"])
        #expect(conversation.toolResults == plain.toolResults)
    }

    @Test func aRebuildWithoutTurnsEqualsThePlainFold() {
        let transcript = Self.transcript([
            Self.user("one", at: Self.t0 + 1), Self.assistant("One", id: "msg_1", at: nil), Self.user("two", at: Self.t0 + 3),
        ])
        var conversation = Conversation()
        var adapter = ClaudeAdapter(mode: .transcript)
        for line in transcript.split(separator: 0x0A) {
            for case let .event(event) in adapter.decode(Data(line)) { conversation.apply(event) }
        }
        #expect(AgentSupervisor.rebuildConversation(claude: transcript, turns: []) == conversation)
        #expect(conversation.items.count == 3)
    }

    @Test func anEmptyTranscriptShowsNoResults() {
        let conversation = AgentSupervisor.rebuildConversation(claude: Data(), turns: [TurnLog.Entry(at: Self.t0, result: Self.result("x"))])
        #expect(conversation.items.isEmpty)
    }

    // MARK: Session info (model, mode, effort) from the transcript (#128)

    /// A prompt line as Claude writes it: `permissionMode`, `cwd`, `sessionId` and `version` at the top level.
    static func prompt(_ text: String, mode: String?, at date: Date? = nil, sidechain: Bool = false) -> String {
        let timestamp = date.map { #","timestamp":"\#(stamp($0))""# } ?? ""
        let permission = mode.map { #","permissionMode":"\#($0)""# } ?? ""
        return #"{"type":"user","isSidechain":\#(sidechain),"uuid":"\#(UUID().uuidString)"\#(timestamp)\#(permission),"cwd":"/work","sessionId":"sess-1","version":"2.1.296","message":{"role":"user","content":"\#(text)"}}"#
    }

    /// A reply line as Claude writes it: `message.model` and a top-level `effort`.
    static func reply(_ text: String, id: String, model: String, effort: String?, at date: Date? = nil, sidechain: Bool = false) -> String {
        let timestamp = date.map { #","timestamp":"\#(stamp($0))""# } ?? ""
        let level = effort.map { #","effort":"\#($0)""# } ?? ""
        return #"{"type":"assistant","isSidechain":\#(sidechain)\#(timestamp)\#(level),"cwd":"/work","sessionId":"sess-1","version":"2.1.296","message":{"id":"\#(id)","model":"\#(model)","role":"assistant","content":[{"type":"text","text":"\#(text)"}]}}"#
    }

    @Test func aRebuiltConversationTakesItsInfoFromTheTranscript() throws {
        let data = try Data(contentsOf: ClaudeFixtures.url("transcript-interrupt-then-deny"))
        let conversation = AgentSupervisor.rebuildConversation(claude: data, turns: [])
        #expect(conversation.info == AgentSessionInfo(
            conversationID: "11111111-2222-4333-8444-555555555555", model: "claude-haiku-5-5", cwd: "/work/project",
            permissionMode: "auto", slashCommands: [], agentVersion: "2.1.296", effort: "medium"
        ))
    }

    @Test func aTranscriptWithoutPromptsOrRepliesHasNoInfo() {
        let queue = #"{"type":"queue-operation","operation":"enqueue","sessionId":"sess-1","timestamp":"\#(Self.stamp(Self.t0))","content":"x"}"#
        let local = Self.unavailableCommand("/plugin", at: Self.t0 + 1)
        #expect(AgentSupervisor.rebuildConversation(claude: Self.transcript([queue] + local), turns: []).info == nil)
        #expect(AgentSupervisor.rebuildConversation(claude: Data(), turns: []).info == nil)
    }

    @Test func linesWithoutAModelOrModeGiveNoInfo() {
        // The synthetic lines above carry neither, so the rebuild doesn't invent an info from a bare session id.
        let transcript = Self.transcript([Self.user("hi", at: Self.t0 + 1), Self.assistant("Hello", id: "msg_1", at: Self.t0 + 2)])
        #expect(AgentSupervisor.rebuildConversation(claude: transcript, turns: []).info == nil)
    }

    @Test func theLastModelModeAndEffortWin() {
        let transcript = Self.transcript([
            Self.prompt("one", mode: "default"), Self.reply("One", id: "msg_1", model: "claude-haiku-5-5", effort: "low"),
            // A tool-result style user line without a mode leaves the mode alone.
            Self.prompt("two", mode: nil), Self.reply("Two", id: "msg_2", model: "claude-opus-5-5", effort: "high"),
            Self.prompt("three", mode: "plan"),
        ])
        let info = AgentSupervisor.rebuildConversation(claude: transcript, turns: []).info
        #expect(info?.model == "claude-opus-5-5")
        #expect(info?.effort == "high")
        #expect(info?.permissionMode == "plan")
        #expect(info?.cwd == "/work")
        #expect(info?.conversationID == "sess-1")
        #expect(info?.agentVersion == "2.1.296")
        #expect(info?.slashCommands == [])
    }

    @Test func sidechainLinesDoNotChangeTheInfo() {
        let transcript = Self.transcript([
            Self.prompt("one", mode: "default"), Self.reply("One", id: "msg_1", model: "claude-haiku-5-5", effort: "low"),
            Self.prompt("sub", mode: "bypassPermissions", sidechain: true),
            Self.reply("Sub", id: "msg_s", model: "claude-opus-5-5", effort: "max", sidechain: true),
        ])
        let info = AgentSupervisor.rebuildConversation(claude: transcript, turns: [])
        #expect(info.info?.model == "claude-haiku-5-5")
        #expect(info.info?.effort == "low")
        #expect(info.info?.permissionMode == "default")
    }

    @Test func aSyntheticReplyIsNotAModel() {
        let transcript = Self.transcript([
            Self.reply("One", id: "msg_1", model: "claude-haiku-5-5", effort: "low"),
            Self.reply("API Error", id: "msg_2", model: "<synthetic>", effort: nil),
        ])
        #expect(AgentSupervisor.rebuildConversation(claude: transcript, turns: []).info?.model == "claude-haiku-5-5")
    }

    @Test func aModeAloneOrAModelAloneIsEnough() {
        let modeOnly = AgentSupervisor.rebuildConversation(claude: Self.transcript([Self.prompt("one", mode: "auto")]), turns: [])
        #expect(modeOnly.info?.permissionMode == "auto")
        #expect(modeOnly.info?.model == nil)
        let modelOnly = AgentSupervisor.rebuildConversation(
            claude: Self.transcript([Self.reply("One", id: "msg_1", model: "claude-haiku-5-5", effort: nil)]), turns: []
        )
        #expect(modelOnly.info?.model == "claude-haiku-5-5")
        #expect(modelOnly.info?.effort == nil)
    }

    @Test func aRebuildWithTurnsAlsoTakesTheInfo() {
        let transcript = Self.transcript([
            Self.prompt("one", mode: "auto", at: Self.t0 + 1), Self.reply("One", id: "msg_1", model: "claude-haiku-5-5", effort: "medium", at: Self.t0 + 2),
        ])
        let done = Self.result("one")
        let conversation = AgentSupervisor.rebuildConversation(claude: transcript, turns: [TurnLog.Entry(at: Self.t0 + 3, result: done)])
        #expect(Self.turnResults(conversation) == [2: done])
        #expect(conversation.info?.model == "claude-haiku-5-5")
        #expect(conversation.info?.permissionMode == "auto")
        #expect(conversation.info?.effort == "medium")
        // Same info as the untimed fold.
        #expect(conversation.info == AgentSupervisor.rebuildConversation(claude: transcript, turns: []).info)
    }

    @Test func aLiveStartAfterARebuildReplacesTheInfoButKeepsTheEffort() {
        let transcript = Self.transcript([Self.prompt("one", mode: "auto"), Self.reply("One", id: "msg_1", model: "claude-haiku-5-5", effort: "high")])
        var conversation = AgentSupervisor.rebuildConversation(claude: transcript, turns: [])
        var adapter = ClaudeAdapter()
        let initLine = #"{"type":"system","subtype":"init","session_id":"sess-2","model":"claude-opus-5-5","cwd":"/work","permissionMode":"default","slash_commands":["compact"],"claude_code_version":"2.1.297"}"#
        for case let .event(event) in adapter.decode(Data(initLine.utf8)) { conversation.apply(event) }
        #expect(conversation.info == AgentSessionInfo(
            conversationID: "sess-2", model: "claude-opus-5-5", cwd: "/work", permissionMode: "default", slashCommands: ["compact"],
            agentVersion: "2.1.297", effort: "high"
        ))
    }

    @Test func theSnapshotWindowCarriesTheRebuiltInfo() {
        let transcript = Self.transcript([Self.prompt("one", mode: "auto"), Self.reply("One", id: "msg_1", model: "claude-haiku-5-5", effort: "high")])
        let conversation = AgentSupervisor.rebuildConversation(claude: transcript, turns: [])
        let window = ConversationWindow.latest(of: conversation, budget: 1).conversation
        #expect(window.info?.effort == "high")
        #expect(window.info == conversation.info)
    }

    @Test func liveStreamOutputSetsNoInfoFromAssistantLines() {
        // Stream mode keeps taking info only from `system/init`.
        var adapter = ClaudeAdapter()
        var conversation = Conversation()
        for case let .event(event) in adapter.decode(Data(Self.reply("One", id: "msg_1", model: "claude-haiku-5-5", effort: "high").utf8)) {
            conversation.apply(event)
        }
        #expect(conversation.info == nil)
        #expect(adapter.transcriptSessionInfo == nil)
    }

    @Test func transcriptTimestampsParseWithAndWithoutFractionalSeconds() {
        let fractional = ClaudeAdapter.timestamp("2026-10-19T13:38:02.226Z")
        #expect(fractional.map { abs($0.timeIntervalSince1970 - 1_792_417_082.226) < 0.0005 } == true)
        #expect(ClaudeAdapter.timestamp("2026-10-19T13:38:02Z") == Date(timeIntervalSince1970: 1_792_417_082))
        #expect(ClaudeAdapter.timestamp("yesterday") == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func aRebuiltClaudeImageShowsItsStoredAttachmentWithItsNumber() async throws {
        let rig = try await AttachmentPromptTests.Rig.make()
        defer { rig.f.temp.remove() }
        let png = rig.f.temp.url.appending(path: "p.png")
        try ImageNormalizerTests.write(ImageNormalizerTests.image(width: 6, height: 6, alpha: false, noise: false), as: .png, to: png)
        let bytes = try Data(contentsOf: png)
        let upload = try rig.f.attachmentStore.makeUploadFile(in: rig.location)
        try bytes.write(to: upload)
        let imageInfo = try await rig.f.attachmentStore.commit(upload: upload, in: rig.location, id: AttachmentID(hashing: bytes), name: "p.png",
                                                               mimeType: "image/png", kind: .image, size: Int64(bytes.count))
        let fileInfo = try await rig.put("log")
        let filePath = try #require(await rig.f.attachmentStore.fileURL(fileInfo.id, in: rig.location)).path
        func image(_ data: Data) -> String {
            #"{"type":"image","source":{"type":"base64","media_type":"image/png","data":"\#(data.base64EncodedString())"}}"#
        }
        let known = #"{"type":"user","uuid":"k1","message":{"role":"user","content":[{"type":"text","text":"a [Image #2]"},\#(image(bytes)),{"type":"text","text":" b [File #3: \#(filePath)]"}]}}"#
        let unknown = #"{"type":"user","uuid":"k2","message":{"role":"user","content":[{"type":"text","text":"c [Image #1]"},\#(image(Data([7, 7, 7])))]}}"#
        try await Self.install(Self.transcript([known, unknown]), for: rig.session, in: rig.f)
        let (snapshot, _) = try await rig.f.agents.subscribe(rig.agent)
        let users = snapshot.conversation.items.compactMap { if case .user(let message) = $0 { message } else { nil } }
        try #require(users.count == 2)
        #expect(users[0].text == "a [Image #2] b [File #3]")
        #expect(users[0].attachments == [PromptAttachment(number: 2, id: imageInfo.id, info: imageInfo), PromptAttachment(number: 3, id: fileInfo.id, info: fileInfo)])
        #expect(users[1].attachments == nil)
    }
}

extension AgentSupervisor {
    /// Claude's history of `transcript` (`ClaudeTranscripts.history`) rebuilt with `turns`.
    static func rebuildConversation(claude transcript: Data, turns: [TurnLog.Entry]) -> Conversation {
        rebuildConversation(ClaudeTranscripts.history(from: transcript), turns: turns)
    }
}
