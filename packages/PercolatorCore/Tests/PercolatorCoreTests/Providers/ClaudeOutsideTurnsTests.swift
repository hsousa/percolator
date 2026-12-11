import Foundation
import Testing
import PercolatorProtocol
import PercolatorClient
@testable import PercolatorCore

/// A transcript line as Claude Code writes it; `entrypoint` says which program did.
private func line(
    _ type: String = "assistant", entrypoint: String? = "cli", model: String = "claude-haiku-5-5", extra: String = ""
) -> String {
    let origin = entrypoint.map { #","entrypoint":"\#($0)""# } ?? ""
    return #"{"type":"\#(type)","uuid":"\#(UUID().uuidString)","message":{"role":"\#(type)","model":"\#(model)","content":[]}\#(origin)\#(extra)}"# + "\n"
}

private func append(_ text: String, to url: URL) throws {
    if !FileManager.default.fileExists(atPath: url.path) { try Data().write(to: url) }
    let handle = try FileHandle(forWritingTo: url)
    defer { try? handle.close() }
    try handle.seekToEnd()
    try handle.write(contentsOf: Data(text.utf8))
}

/// `#expect` can't call a mutating method.
private func expect(_ watch: inout ClaudeOutsideTurns, _ seen: Bool, _ comment: Comment? = nil, sourceLocation: SourceLocation = #_sourceLocation) {
    let answer = watch.sawOutsideTurns()
    #expect(answer == seen, comment, sourceLocation: sourceLocation)
}

@Suite(.timeLimit(.minutes(1))) struct ClaudeOutsideTurnsTests {
    @Test func aReplyFromATerminalIsSeenOnce() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let url = temp.url.appending(path: "t.jsonl")
        try append(line(), to: url)
        var watch = ClaudeOutsideTurns(transcript: url)
        expect(&watch, false, "what was there when the process launched, it read")
        try append(line("user") + line(), to: url)
        expect(&watch, true)
        expect(&watch, false)
        try append(line(), to: url)
        expect(&watch, true)
    }

    @Test func linesThatAreNotAnOutsideReplyAreIgnored() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let url = temp.url.appending(path: "t.jsonl")
        var watch = ClaudeOutsideTurns(transcript: url)
        try append(
            line(entrypoint: "sdk-cli") + line(entrypoint: "sdk-ts") + line(entrypoint: nil)
                // A terminal resumed and left without a reply: its commands, hooks and bookkeeping.
                + line("user") + line("system") + line(model: "<synthetic>")
                + line(extra: #","isSidechain":true"#) + line(extra: #","isMeta":true"#) + line(extra: #","isCompactSummary":true"#)
                + "not json \"entrypoint\"\n" + "\n",
            to: url)
        expect(&watch, false)
    }

    @Test func aLineStillBeingWrittenIsReadOnceWhole() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let url = temp.url.appending(path: "t.jsonl")
        var watch = ClaudeOutsideTurns(transcript: url)
        let reply = line()
        let half = reply.index(reply.startIndex, offsetBy: reply.count / 2)
        try append(String(reply[..<half]), to: url)
        expect(&watch, false)
        try append(String(reply[half...]), to: url)
        expect(&watch, true)
    }

    @Test func aReplyHalfWrittenAtLaunchIsSeenOnceWhole() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let url = temp.url.appending(path: "t.jsonl")
        let reply = line(extra: #","pad":"\#(String(repeating: "x", count: 200_000))""#)
        let half = reply.index(reply.startIndex, offsetBy: reply.count / 2)
        try append(line() + String(reply[..<half]), to: url)
        var watch = ClaudeOutsideTurns(transcript: url)
        expect(&watch, false)
        try append(String(reply[half...]), to: url)
        expect(&watch, true)
    }

    @Test func aFirstLineHalfWrittenAtLaunchIsSeenOnceWhole() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let url = temp.url.appending(path: "t.jsonl")
        let reply = line()
        let half = reply.index(reply.startIndex, offsetBy: reply.count / 2)
        try append(String(reply[..<half]), to: url)
        var watch = ClaudeOutsideTurns(transcript: url)
        try append(String(reply[half...]), to: url)
        expect(&watch, true)
    }

    /// The test provider stands in for Claude, this included.
    @Test func theTestAliasProviderWatchesClaudesTranscript() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let context = HistoryContext(
            workspace: temp.url, environment: ["CLAUDE_CONFIG_DIR": temp.url.path], config: ResolvedConfig(PercolatorConfig()),
            registry: ProcessGroupRegistry(), binary: nil)
        let id = "00000000-0000-4000-8000-000000000001"
        let alias = TestAliasProvider("alias", loginScratch: temp.url)
        var watch = try #require(alias.outsideTurnsWatch(id, context: context, searchAllFolders: false))
        let transcript = ClaudeTranscripts.expectedURL(sessionID: id, workspace: temp.url, environment: context.environment)
        try FileManager.default.createDirectory(at: transcript.deletingLastPathComponent(), withIntermediateDirectories: true)
        try append(line(), to: transcript)
        let seen = watch.sawOutsideTurns()
        #expect(seen)
    }

    @Test func aReplyPastTheFirstReadChunkIsSeen() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let url = temp.url.appending(path: "t.jsonl")
        var watch = ClaudeOutsideTurns(transcript: url)
        let long = line(entrypoint: "sdk-cli", extra: #","pad":"\#(String(repeating: "x", count: 200_000))""#)
        try append(long + long + line(), to: url)
        expect(&watch, true)
    }

    @Test func aRewrittenOrRemovedTranscriptIsNotAnOutsideTurn() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let url = temp.url.appending(path: "t.jsonl")
        try append(line() + line() + line(), to: url)
        var watch = ClaudeOutsideTurns(transcript: url)
        try Data(line().utf8).write(to: url)
        expect(&watch, false)
        try append(line(), to: url)
        expect(&watch, true, "followed from the new end")
        try FileManager.default.removeItem(at: url)
        expect(&watch, false)
    }
}

@Suite(.timeLimit(.minutes(1))) struct AgentRunnerOutsideTurnsTests {
    static let agent = AgentID(host: HostID(rawValue: "test"), local: "a1")
    static let session = "00000000-0000-4000-8000-000000000001"

    struct Fixture {
        let temp: TempDir
        let fake: FakeClaude
        let hub = ConversationHub()
        let log = UpdateLog()
        let runner: AgentRunner
        var transcript: URL { temp.url.appending(path: "t.jsonl") }

        init() throws {
            temp = try TempDir()
            fake = try FakeClaude.make(in: temp.url)
            runner = AgentRunner(agentID: AgentRunnerOutsideTurnsTests.agent, hub: hub, report: log.reporter)
        }

        func turn(_ text: String) async throws {
            try await runner.startTurn(text, idleTimeout: .seconds(60), launchWithSettings: { [fake, temp, transcript] in
                LaunchPlan(
                    configuration: fake.configuration(workspace: temp.url), settings: AgentSettings(), conversation: .new(id: nil),
                    outsideTurns: ClaudeOutsideTurns(transcript: transcript))
            })
            #expect(await TerminalProbe.eventually { await !runner.isInTurn })
        }

        var notices: [String] {
            hub.conversation(AgentRunnerOutsideTurnsTests.agent).items.compactMap {
                if case .notice(let notice) = $0 { notice.text } else { nil }
            }
        }
    }

    private static let reply = ["#await", FakeLine.initialize(sessionID: session), FakeLine.result("ok")]

    @Test func anOutsideTurnRestartsTheWarmProcessAndSaysSo() async throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.fake.enqueue(Self.reply)
        try f.fake.enqueue(Self.reply)
        try await f.turn("one")
        let first = try #require(await f.runner.processID)
        try append(line("user") + line(), to: f.transcript)

        try await f.turn("two")

        #expect(try #require(await f.runner.processID) != first)
        #expect(f.fake.launchPIDs().count == 2)
        #expect(f.notices == [AgentRunner.outsideTurnsNotice])
        await f.runner.stop()
    }

    @Test func theProcessOwnLinesKeepItWarm() async throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.fake.enqueue(Self.reply + Self.reply)
        try await f.turn("one")
        try append(line("user", entrypoint: "sdk-cli") + line(entrypoint: "sdk-cli"), to: f.transcript)

        try await f.turn("two")

        #expect(f.fake.launchPIDs().count == 1)
        #expect(f.notices.isEmpty)
        await f.runner.stop()
    }

    @Test func aTurnTheAgentWakesForSaysItMissedTheTurns() async throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.fake.enqueue(
            Self.reply + ["#waitfile wake", FakeLine.initialize(sessionID: Self.session), FakeLine.result("woke")] + Self.reply)
        try await f.turn("one")
        try append(line(), to: f.transcript)
        try Data().write(to: f.fake.directory.appending(path: "wake"))
        #expect(await TerminalProbe.eventually { f.notices == [AgentRunner.outsideTurnsMissedNotice] })
        #expect(await TerminalProbe.eventually { await !f.runner.isInTurn })

        try await f.turn("two")

        #expect(f.fake.launchPIDs().count == 1, "its woken reply went on from the old context")
        #expect(f.notices == [AgentRunner.outsideTurnsMissedNotice])
        await f.runner.stop()
    }

    @Test func idleCompactionLeavesAConversationThatContinuedOutsideToTheNextPrompt() async throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.fake.enqueue(Self.reply)
        try f.fake.enqueue(Self.reply)
        try await f.turn("one")
        try append(line(), to: f.transcript)

        await #expect(throws: ProtocolError.self) {
            try await f.runner.startTurn(
                "/compact", idleTimeout: .seconds(60), kind: .idleCompaction,
                launchWithSettings: { throw ProtocolError(code: .launchFailed, message: "no launch expected") })
        }
        #expect(f.notices.isEmpty)
        #expect(f.fake.launchPIDs().count == 1)

        try await f.turn("two")

        #expect(f.fake.launchPIDs().count == 2)
        #expect(f.notices == [AgentRunner.outsideTurnsNotice])
        await f.runner.stop()
    }

    @Test func aRunningTaskKeepsTheProcessAndSaysItMissedTheTurns() async throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.fake.enqueue([
            "#await", FakeLine.initialize(sessionID: Self.session),
            FakeLine.taskStarted(id: "b1", toolUseID: "toolu_1", title: "Sleep"),
            FakeLine.backgroundBash(toolUseID: "toolu_1", taskID: "b1", outputFile: "/tmp/x/tasks/b1.output"),
            FakeLine.result("started"),
        ] + Self.reply + Self.reply)
        try await f.turn("one")
        try append(line(), to: f.transcript)

        try await f.turn("two")
        try await f.turn("three")

        #expect(f.fake.launchPIDs().count == 1)
        #expect(f.notices == [AgentRunner.outsideTurnsMissedNotice], "said once")
        await f.runner.stop()
    }
}

/// Through the daemon: the transcript is where Claude keeps it.
@Suite(.timeLimit(.minutes(1))) struct DaemonOutsideTurnsTests {
    @Test func aConversationContinuedInATerminalIsResumedByTheNextPrompt() async throws {
        let setup = try AgentDaemon()
        defer { setup.temp.remove() }
        let daemon = try await setup.start()
        defer { await daemon.stop() }
        let (client, session) = try await setup.connectWithSession()
        defer { Task { await client.close() } }
        let agent = session.agents[0].id
        try setup.fake.enqueue(FakeLine.textTurn(reply: "One"))
        try setup.fake.enqueue(FakeLine.textTurn(reply: "Two"))
        let (_, stream) = try await client.subscribe(agent: agent)
        var events = stream.makeAsyncIterator()
        #expect(try await client.request(.agentPrompt(AgentPromptParams(agentID: agent, text: "one"))) == .accepted)
        _ = await events.collect { if case .turnCompleted = $0 { true } else { false } }
        #expect(await TerminalProbe.eventually { await !daemon.agents.isInTurn(agent) })

        let id = try #require(await daemon.manager.store.session(session.id)?.agents[0].conversationID)
        let transcript = ClaudeTranscripts.expectedURL(
            sessionID: id, workspace: setup.folder, environment: ["CLAUDE_CONFIG_DIR": setup.claudeHome.path])
        try FileManager.default.createDirectory(at: transcript.deletingLastPathComponent(), withIntermediateDirectories: true)
        try append(line("user") + line(), to: transcript)
        #expect(try await client.request(.agentPrompt(AgentPromptParams(agentID: agent, text: "two"))) == .accepted)
        _ = await events.collect { if case .turnCompleted = $0 { true } else { false } }

        let launches = setup.fake.launches()
        #expect(launches.count == 2)
        #expect(launches.last.flatMap { last in last.firstIndex(of: "--resume").map { last[$0 + 1] } } == id)
        let notices = await daemon.agents.conversation(of: agent).items.compactMap {
            if case .notice(let notice) = $0 { notice.text } else { nil }
        }
        #expect(notices == [AgentRunner.outsideTurnsNotice])
    }
}
