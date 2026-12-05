import Foundation
@testable import PercolatorCore
import PercolatorProtocol
import PercolatorStore
import Synchronization
import Testing

/// The live write path (#868, ADR 0028): what the hub folds is what the rows rebuild; rows are written when complete and
/// rewritten while their turn runs; positions survive a restart; clear starts a new conversation; failures warn once.
@Suite(.timeLimit(.minutes(1))) struct ConversationLogTests {
    static let agent = AgentID(host: ConversationLogRig.host, local: "a1")
    static let other = AgentID(host: ConversationLogRig.host, local: "a2")
    static let stamp = Date(timeIntervalSince1970: 1_800_000_000.123_456)

    static func prompt(_ text: String, id: String = UUID().uuidString) -> AgentEvent {
        .userMessage(UserMessage(id: id, text: text, parentToolUseID: nil, sentAt: stamp))
    }

    static func turnEnd() -> AgentEvent {
        .turnCompleted(TurnResult(isError: false, subtype: "success", text: "done", durationMs: 5, costUSD: nil))
    }

    static func exit() -> AgentEvent {
        .processExited(ProcessExit(status: 1, signaled: false, message: "gone"))
    }

    static func texts(_ conversation: Conversation) -> [String] {
        conversation.items.map { item in
            switch item {
            case .user(let message): message.text
            case .assistant(let message): message.blocks.map { if case .text(let text) = $0 { text } else { "·" } }.joined()
            case .turnResult(let result): "result:\(result.text ?? "")"
            case .processExit: "exit"
            case .notice(let notice): "notice:\(notice.text)"
            case .unrecognized: "?"
            }
        }
    }

    @Test(arguments: [
        "text-turn", "thinking-and-tool", "tool-approval", "background-subagent", "ask-question", "compact-manual", "skill-tool",
        "monitor-wakes",
    ])
    func recordedRunsRebuildTheLiveConversation(fixture: String) async throws {
        let rig = try await ConversationLogRig()
        defer { rig.temp.remove() }
        rig.publish([Self.prompt("go")] + (try ConversationLogRig.events(fixture: fixture)), for: Self.agent)
        rig.log.recorder.finish(Self.agent)

        let stored = await rig.stored(Self.agent)
        let live = rig.hub.conversation(Self.agent)
        #expect(stored.count == 1)
        #expect(try ConversationLogRig.wire(stored.first?.items ?? []) == ConversationLogRig.wire(live.items))
        #expect(try ConversationLogRig.wire(stored.first?.toolResults ?? [:]) == ConversationLogRig.wire(live.toolResults))
        #expect(rig.warnings.all.isEmpty)
    }

    /// An item is written once the next starts; one changed afterwards (a subagent's message streaming beside the main
    /// thread's) is written again at the next item start, in place.
    @Test func itemsAreWrittenWhenCompleteAndRewrittenWhileTheTurnRuns() async throws {
        let rig = try await ConversationLogRig()
        defer { rig.temp.remove() }
        rig.publish([
            Self.prompt("go"),
            .messageStarted(MessageStart(messageID: "sub", parentToolUseID: "task-1")),
            .blockDelta(BlockDelta(messageID: "sub", index: 0, kind: .text, text: "a")),
        ], for: Self.agent)
        #expect(await rig.stored(Self.agent).map(Self.texts) == [["go"]])

        rig.publish([
            .messageStarted(MessageStart(messageID: "main", parentToolUseID: nil)),
            .blockDelta(BlockDelta(messageID: "sub", index: 0, kind: .text, text: "b")),
            .blockDelta(BlockDelta(messageID: "main", index: 0, kind: .text, text: "m")),
        ], for: Self.agent)
        // "sub" was written as "a" when "main" started; its later delta waits for the next item.
        #expect(await rig.stored(Self.agent).map(Self.texts) == [["go", "a"]])

        rig.publish([.notice(AgentNotice(level: .info, text: "n"))], for: Self.agent)
        #expect(await rig.stored(Self.agent).map(Self.texts) == [["go", "ab", "m"]])

        rig.publish([Self.turnEnd()], for: Self.agent)
        #expect(await rig.stored(Self.agent).map(Self.texts) == [["go", "ab", "m", "notice:n", "result:done"]])
        let rows = await rig.log.conversations(of: Self.agent)
        #expect(rows.first?.conversation.baseIndex == 0)
    }

    @Test func positionsContinueAcrossARestart() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let first = try await ConversationLogRig(temp: temp)
        first.publish([Self.prompt("one"), Self.turnEnd()], for: Self.agent)
        await first.log.shutdown()

        let second = try await ConversationLogRig(temp: temp)
        second.publish([Self.prompt("two"), Self.turnEnd()], for: Self.agent)
        await second.log.sync()
        let stored = await second.log.conversations(of: Self.agent)
        #expect(stored.count == 1)
        #expect(stored.first.map { Self.texts($0.conversation) } == ["one", "result:done", "two", "result:done"])
        #expect(stored.first?.record.providerConversationID == "claude-session-1")
    }

    @Test func clearEndsTheConversationAndTheNextWriteOpensANewOne() async throws {
        let rig = try await ConversationLogRig()
        defer { rig.temp.remove() }
        rig.publish([Self.prompt("before"), .blockDelta(BlockDelta(messageID: "m", index: 0, kind: .text, text: "x"))], for: Self.agent)
        rig.publish([.conversationCleared, Self.prompt("after"), Self.turnEnd()], for: Self.agent)

        let stored = await rig.log.conversations(of: Self.agent)
        #expect(stored.map { Self.texts($0.conversation) } == [["before", "x"], ["after", "result:done"]])
        #expect(stored.first?.record.endedAt != nil && stored.last?.record.endedAt == nil)
        #expect(stored.last?.conversation.baseIndex == 0)
    }

    @Test func theProviderIDComesFromTheSessionStart() async throws {
        let rig = try await ConversationLogRig(providerID: nil)
        defer { rig.temp.remove() }
        let info = AgentSessionInfo(conversationID: "provider-7", model: nil, cwd: nil, permissionMode: nil, slashCommands: [], agentVersion: nil)
        rig.publish([.sessionStarted(info), Self.prompt("go"), Self.turnEnd()], for: Self.agent)
        #expect(await rig.log.conversations(of: Self.agent).first?.record.providerConversationID == "provider-7")
    }

    @Test func picturesGoToBlobsAndComeBack() async throws {
        let rig = try await ConversationLogRig()
        defer { rig.temp.remove() }
        let image = ToolResultImage(mimeType: "image/jpeg", data: Data([1, 2, 3]), width: 2, height: 1)
        let result = ToolResult(toolUseID: "t1", content: "shot", isError: false, truncated: false, images: [image, image])
        rig.publish([Self.prompt("go"), .toolResult(result), Self.turnEnd()], for: Self.agent)
        let stored = await rig.stored(Self.agent)
        #expect(stored.first?.toolResults["t1"] == result)
    }

    @Test func anAgentNoSessionHoldsWritesNothing() async throws {
        let rig = try await ConversationLogRig(owners: { _ in nil })
        defer { rig.temp.remove() }
        rig.publish([Self.prompt("go"), Self.turnEnd()], for: Self.agent)
        #expect(await rig.stored(Self.agent).isEmpty)
    }

    /// No database (a newer daemon's, or one that won't open): agents go on, each told once.
    @Test func withoutADatabaseEachAgentIsWarnedOnce() async throws {
        let rig = try await ConversationLogRig(log: { _ in
            ConversationLog(database: nil, backups: nil, problem: "not saved", owner: { _ in nil })
        })
        defer { rig.temp.remove() }
        rig.publish([Self.prompt("go"), Self.prompt("again"), Self.turnEnd()], for: Self.agent)
        rig.publish([Self.prompt("go"), Self.turnEnd()], for: Self.other)
        await rig.log.sync()
        #expect(rig.warnings.all.map(\.0).sorted { $0.description < $1.description } == [Self.agent, Self.other])
        #expect(rig.hub.conversation(Self.agent).items.contains(.notice(AgentNotice(level: .warning, text: "not saved", sentAt: rig.warnings.all[0].1.sentAt))))
    }

    @Test func aNewerDaemonsDatabaseIsLeftAloneAndWarned() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let paths = PercolatorPaths(root: temp.url)
        try ConversationStoreFixtures.writeNewerSchema(at: paths.databaseFile)
        let rig = try await ConversationLogRig(temp: temp)
        rig.publish([Self.prompt("go"), Self.turnEnd()], for: Self.agent)
        await rig.log.sync()
        #expect(rig.log.database == nil)
        #expect(rig.warnings.all.first?.1.text.contains("newer version") == true)
        // Neither migrated nor replaced: it still holds the newer migration and nothing went aside.
        #expect(ConversationStoreFixtures.isNewerSchema(at: paths.databaseFile))
        #expect(!FileManager.default.fileExists(atPath: paths.databaseBackupsRoot.path))
    }

    @Test func aDamagedDatabaseIsRestoredAndEveryAgentToldOnce() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let paths = PercolatorPaths(root: temp.url)
        try Data("damaged".utf8).write(to: paths.databaseFile)
        let rig = try await ConversationLogRig(temp: temp)
        rig.publish([Self.prompt("go"), Self.turnEnd()], for: Self.agent)
        await rig.log.sync()
        // The warning is published when the log first writes, after the turn; it waits like any newest item.
        rig.log.recorder.finish(Self.agent)
        let stored = await rig.stored(Self.agent)
        #expect(rig.warnings.all.count == 1)
        #expect(rig.warnings.all.first?.1.text.contains("no backup could be restored") == true)
        // The warning is itself part of the conversation, saved like any notice.
        #expect(stored.first.map(Self.texts)?.last?.hasPrefix("notice:") == true)
    }

    /// A write that fails twice is dropped, the agent warned once; later writes still go.
    @Test func aFailingWriteWarnsOnceAndLaterWritesGoOn() async throws {
        let rig = try await ConversationLogRig()
        defer { rig.temp.remove() }
        rig.publish([Self.prompt("one"), Self.turnEnd()], for: Self.agent)
        let record = try #require(await rig.log.conversations(of: Self.agent).first?.record)
        // The conversation goes from under the log: its next row breaks the foreign key.
        let database = try #require(rig.log.database)
        try ConversationStore(database).deleteConversation(record.id)

        rig.publish([Self.prompt("two"), Self.turnEnd()], for: Self.agent)
        rig.publish([Self.prompt("three"), Self.turnEnd()], for: Self.agent)
        await rig.log.sync()
        #expect(rig.warnings.all.count == 1)
        #expect(rig.warnings.all.first?.1.text.contains("couldn't be saved") == true)
    }
}

/// Daily backups on the injected clock (#868): taken at start when today has none, then once per new day; 3 kept.
@Suite(.timeLimit(.minutes(1))) struct ConversationLogBackupTests {
    @Test func backupsRunWhenDueAndKeepTheNewestThree() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let paths = PercolatorPaths(root: temp.url)
        let clock = ManualClock()
        let day: TimeInterval = 24 * 60 * 60
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let log = ConversationLog.open(paths: paths, owner: { _ in nil }, now: {
            start.addingTimeInterval(Double(clock.now.offset.components.seconds))
        })
        await log.startBackups(clock: clock, interval: .seconds(Int64(day)))
        #expect(await waitFor { BackupRotation.backups(in: paths.databaseBackupsRoot).count == 1 })

        for expected in [2, 3, 3, 3] {
            await clock.waitForSleepers()
            clock.advance(by: .seconds(Int64(day)))
            #expect(await waitFor { BackupRotation.backups(in: paths.databaseBackupsRoot).count == expected })
        }
        // The fifth day's is the newest (taken, the oldest two rotated out).
        let fifth = BackupRotation.name(for: start.addingTimeInterval(4 * day))
        #expect(await waitFor { BackupRotation.backups(in: paths.databaseBackupsRoot).first?.lastPathComponent == fifth })
        await log.shutdown()
    }

    /// A backup under way when the daemon stops finishes before `shutdown` returns (#1054): after it the home's lock goes,
    /// and another daemon may own the backup folder.
    @Test func shutdownWaitsForTheBackupUnderWay() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let events = Mutex<[String]>([])
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        let log = ConversationLog.open(paths: PercolatorPaths(root: temp.url), owner: { _ in nil })
        await log.startBackups(clock: ManualClock(), interval: .seconds(60)) { _, _, _, _ in
            events.withLock { $0.append("started") }
            // Bounded: a broken test never strands an I/O thread.
            _ = release.wait(timeout: .now() + 30)
            events.withLock { $0.append("finished") }
        }
        #expect(await waitFor { events.withLock { $0 } == ["started"] })

        let stopping = Task {
            await log.shutdown()
            events.withLock { $0.append("returned") }
        }
        #expect(await staysFalse(for: .milliseconds(300)) { events.withLock { $0.contains("returned") } })
        release.signal()
        #expect(await waitFor { events.withLock { $0.contains("returned") } })
        stopping.cancel()
        #expect(events.withLock { $0 } == ["started", "finished", "returned"])
    }

    /// Shutdown while the loop sleeps returns at once, and no backup runs after it.
    @Test func noBackupRunsAfterShutdown() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let runs = Mutex(0)
        let clock = ManualClock()
        let log = ConversationLog.open(paths: PercolatorPaths(root: temp.url), owner: { _ in nil })
        await log.startBackups(clock: clock, interval: .seconds(60)) { _, _, _, _ in runs.withLock { $0 += 1 } }
        await clock.waitForSleepers()
        #expect(runs.withLock { $0 } == 1)
        await log.shutdown()
        #expect(clock.sleeperCount == 0)
        clock.advance(by: .seconds(60))
        #expect(runs.withLock { $0 } == 1)
    }
}

/// The log's failure paths that leave agents working (#868).
@Suite(.timeLimit(.minutes(1))) struct ConversationLogFailureTests {
    static let agent = ConversationLogTests.agent

    @Test func aDatabaseThatWontOpenLeavesALogWithoutOne() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let paths = PercolatorPaths(root: temp.url.appending(path: "absent/home"))
        let log = ConversationLog.open(paths: paths, owner: { _ in nil })
        #expect(log.database == nil)
        let warned = ConversationLogRig.Warnings()
        await log.start { agent, notice in warned.append((agent, notice)) }
        log.recorder.record(ConversationLogTests.prompt("go"), for: Self.agent)
        log.recorder.record(ConversationLogTests.turnEnd(), for: Self.agent)
        await log.sync()
        #expect(warned.all.first?.1.text.contains("couldn't be opened") == true)
    }

    @Test func aDamagedDatabaseWithABackupIsRestoredFromIt() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let first = try await ConversationLogRig(temp: temp)
        first.publish([ConversationLogTests.prompt("kept"), ConversationLogTests.turnEnd()], for: Self.agent)
        await first.log.sync()
        try BackupRotation.backUp(try #require(first.log.database), into: first.paths.databaseBackupsRoot, now: Date())
        try first.log.database?.close()
        try Data("damaged".utf8).write(to: first.paths.databaseFile)
        // Without its WAL: SQLite would read the pages from there and find the file sound.
        for suffix in ["-wal", "-shm"] { try? FileManager.default.removeItem(atPath: first.paths.databaseFile.path + suffix) }

        let second = try await ConversationLogRig(temp: temp)
        second.publish([ConversationLogTests.prompt("new"), ConversationLogTests.turnEnd()], for: Self.agent)
        await second.log.sync()
        #expect(second.warnings.all.first?.1.text.contains("restored from its backup") == true)
        let texts = await second.stored(Self.agent).first.map(ConversationLogTests.texts)
        #expect(texts?.prefix(4) == ["kept", "result:done", "new", "result:done"])
    }

    /// A read the store refuses throws (`recent`) or answers nil (`page`, `assistantItems`), never an empty window.
    @Test func aReadTheStoreRefusesIsAFailureNotAnEmptyWindow() async throws {
        let rig = try await ConversationLogRig()
        defer { rig.temp.remove() }
        rig.publish(ConversationLogReadTests.turns(1), for: Self.agent)
        let id = try #require(await rig.log.conversations(of: Self.agent).first?.record.id)
        try rig.log.database?.close()

        await #expect(throws: (any Error).self) { try await rig.log.recent(of: Self.agent, maxBytes: 1 << 20) }
        #expect(await rig.log.page(id, before: 3, maxCount: 3, maxBytes: 1 << 20) == nil)
        #expect(await rig.log.assistantItems(id, before: 3, after: nil, limit: 3).map(\.items) == nil)
    }

    /// An item the encoder refuses (a NaN number) is left out; the rest of the turn is written.
    @Test func anItemThatWontEncodeIsSkipped() async throws {
        let rig = try await ConversationLogRig()
        defer { rig.temp.remove() }
        rig.publish([.unrecognized(.number(.nan)), ConversationLogTests.prompt("after"), ConversationLogTests.turnEnd()], for: Self.agent)
        #expect(await rig.stored(Self.agent).map(ConversationLogTests.texts) == [["after", "result:done"]])
    }

    /// A fork whose agent already has an open conversation can't insert its copy: logged, nothing else changes.
    @Test func aForkCopyThatFailsLeavesTheStoreAsItWas() async throws {
        let rig = try await ConversationLogRig()
        defer { rig.temp.remove() }
        rig.publish([ConversationLogTests.prompt("a")] + ConversationRetentionTests.reply("m1", "r") + [ConversationLogTests.turnEnd()], for: Self.agent)
        rig.publish([ConversationLogTests.prompt("b"), ConversationLogTests.turnEnd()], for: ConversationLogTests.other)
        let session = Session(
            id: ConversationLogRig.session, projectID: ConversationLogRig.project, name: "s", workspace: .root, status: .idle,
            agents: [Agent(id: ConversationLogTests.other, conversationID: nil, previousConversationIDs: [])],
            createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0)
        )
        await rig.log.fork(source: Self.agent, messageID: "m1", into: ConversationLogTests.other, of: session, providerConversationID: "p2")
        let other = await rig.log.conversations(of: ConversationLogTests.other)
        #expect(other.count == 1 && other.first.map { ConversationLogTests.texts($0.conversation) } == ["b", "result:done"])
    }

    @Test func aFailingBackupIsLoggedAndTheLoopGoesOn() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let paths = PercolatorPaths(root: temp.url)
        // A file where the backup folder goes: every backup fails.
        try Data().write(to: paths.databaseBackupsRoot)
        let clock = ManualClock()
        let log = ConversationLog.open(paths: paths, owner: { _ in nil })
        await log.startBackups(clock: clock, interval: .seconds(60))
        await clock.waitForSleepers()
        clock.advance(by: .seconds(60))
        await clock.waitForSleepers()
        #expect(BackupRotation.backups(in: paths.databaseBackupsRoot).isEmpty)
        await log.shutdown()
    }

    /// Shutdown writes every agent's open turn.
    @Test func shutdownFlushesOpenTurns() async throws {
        let rig = try await ConversationLogRig()
        defer { rig.temp.remove() }
        rig.publish([ConversationLogTests.prompt("one")], for: Self.agent)
        rig.publish([ConversationLogTests.prompt("two")], for: ConversationLogTests.other)
        await rig.log.shutdown()
        #expect(await rig.stored(Self.agent).map(ConversationLogTests.texts) == [["one"]])
        #expect(await rig.stored(ConversationLogTests.other).map(ConversationLogTests.texts) == [["two"]])
    }

    @Test func rowsCarryDerivedColumnsForEveryKind() throws {
        let exit = try ConversationRows.row(.processExit(ProcessExit(status: 1, signaled: false, message: "gone")), at: 3)
        #expect(exit.kind == "processExit" && exit.text == "gone" && exit.position == 3)
        let odd = try ConversationRows.row(.unrecognized(.string("x")), at: 0)
        #expect(odd.kind == "unrecognized" && odd.text == nil)
        let use = ToolUse(id: "t", name: "Bash", input: .object(["command": .string("ls")]))
        let reply = try ConversationRows.row(.assistant(AssistantMessage(id: "m", parentToolUseID: nil, blocks: [.text("hi"), .toolUse(use)])), at: 1)
        #expect(reply.toolNames == "Bash" && reply.toolInputs == "ls" && reply.text == "hi" && reply.messageID == "m")
    }
}
