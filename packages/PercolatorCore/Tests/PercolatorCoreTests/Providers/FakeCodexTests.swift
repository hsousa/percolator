import Foundation
import PercolatorProtocol
@testable import PercolatorCore
import Synchronization
import Testing

/// `FakeCodex` replays recordings faithfully, and a `CodexConnection` drives it through the runner: the handshake, a
/// turn, an approval and the resume fallback, with the ids the daemon sent substituted into the recorded answers.
@Suite(.timeLimit(.minutes(1))) struct FakeCodexTests {
    static let agent = AgentRunnerTests.agent

    struct Fixture {
        let temp: TempDir
        let fake: FakeCodex
        let hub = ConversationHub()
        let log = UpdateLog(includeStatus: true)
        let runner: AgentRunner

        /// With `interruptOnTurnStart`, the runner is interrupted while it reports the turn's start, i.e. while the turn
        /// is still starting (the prompt not yet written).
        init(threadTimeout: Duration = CodexConnection.defaultThreadTimeout, interruptOnTurnStart: Bool = false) throws {
            temp = try TempDir()
            fake = try FakeCodex.make(in: temp.url)
            let holder = Mutex<AgentRunner?>(nil)
            let log = log
            runner = AgentRunner(
                agentID: FakeCodexTests.agent, hub: hub, makeConnection: { CodexConnection(threadTimeout: threadTimeout) },
                report: { update in
                    await log.reporter(update)
                    if interruptOnTurnStart, update == .turnStarted, let runner = holder.withLock({ $0 }) { await runner.interrupt() }
                }
            )
            holder.withLock { $0 = runner }
        }

        func start(_ text: String, conversation: ConversationStart = .new(id: nil), settings: AgentSettings = AgentSettings()) async throws {
            try await runner.startTurn(text, idleTimeout: .seconds(60), launchWithSettings: { [fake, temp] in
                LaunchPlan(configuration: fake.configuration(workspace: temp.url), settings: settings, conversation: conversation)
            })
        }
    }

    // MARK: Scenarios

    @Test func aRecordingBecomesRequestsReadsAndRepliesUnderTheDaemonsIDs() throws {
        let steps = try FakeCodex.scenario("turn")
        #expect(steps.first == "#request initialize")
        #expect(steps[1].hasPrefix(#"{"id":@ID:initialize@,"result":{"userAgent""#))
        #expect(steps[2] == "#read", "the initialized notification")
        #expect(steps[3] == "#request thread/start")
        #expect(steps.contains("#request turn/start"))
        #expect(steps.contains { $0.hasPrefix(#"{"id":@ID:thread/start@,"result":{"thread""#) })
        #expect(steps.contains { $0.hasPrefix(#"{"id":@ID:turn/start@,"result":{"turn""#) })
        // Server lines are kept byte for byte.
        let recorded = try String(contentsOf: CodexFixtures.directory.appending(path: "turn.jsonl"), encoding: .utf8)
        for step in steps where !step.hasPrefix("#") && !step.hasPrefix(#"{"id":@ID:"#) {
            #expect(recorded.contains(#"{"dir":"in","msg":\#(step)}"#))
        }
    }

    @Test func aLaterLaunchAndDroppedRequestsAreCutOut() throws {
        let resumed = try FakeCodex.scenario("resume", launch: 1, dropping: ["thread/items/list", "thread/turns/list"])
        #expect(resumed.first == "#request initialize")
        #expect(resumed.filter { $0.hasPrefix("#request") } == ["#request initialize", "#request thread/resume", "#request turn/start"])
        #expect(!resumed.contains { $0.contains(#""data":["#) }, "the paging answers went with their requests")
        #expect(throws: (any Error).self) { try FakeCodex.scenario("turn", launch: 1) }
        let auth = try FakeCodex.scenario("auth-failure", dropping: ["account/read"])
        #expect(!auth.contains { $0.contains("requiresOpenaiAuth") })
        // A server request is printed as recorded, its answer read.
        let approval = try FakeCodex.scenario("approval-accept")
        let request = try #require(approval.firstIndex { $0.contains("item/commandExecution/requestApproval") })
        #expect(approval[request + 1] == "#read")
    }

    @Test func aRecordedAnswerIsReaddressedWhereverItsIDSits() throws {
        #expect(FakeCodex.topLevelID(of: #"{"params":{"id":"nested"},"id":3,"result":{}}"#) == "3")
        #expect(FakeCodex.topLevelID(of: #"{"result":{"text":"\"id\":9"},"id":"a\"b"}"#) == #""a\"b""#)
        #expect(FakeCodex.topLevelID(of: #"{"method":"x","params":{"id":1}}"#) == nil)
        let message = #"{"result":{"id":"inner"},"id":12}"#
        let range = try #require(FakeCodex.topLevelValueRange("id", in: message))
        #expect(message.replacingCharacters(in: range, with: "@ID:m@") == #"{"result":{"id":"inner"},"id":@ID:m@}"#)
    }

    @Test(.timeLimit(.minutes(1)))
    func aRequestStepReadsTheIDWhateverTheKeyOrderAndRefusesAnotherMethod() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let fake = try FakeCodex.make(in: temp.url)
        try fake.enqueue([
            "#request initialize", #"{"id":@ID:initialize@,"result":{}}"#,
            "#request thread/start", #"{"id":@ID:thread/start@,"result":{}}"#,
            "#request turn/start", "#exit 0",
        ])
        let run = try ManagedProcess.launch(fake.configuration(workspace: temp.url))
        // Unsorted keys, a nested id first, an escaped quote in a string and spaces around a numeric id.
        try run.write(Data(#"{"params":{"id":"nested","t":"a \"id\": 3 }"},"method":"initialize","id":"top"}"#.utf8 + [0x0A]))
        try run.write(Data(#"{"method":"thread/start", "id" : 7 }"#.utf8 + [0x0A]))
        // Not the request the step expects: the fake fails loudly instead of answering it as one.
        try run.write(Data(#"{"id":"z","method":"turn/interrupt"}"#.utf8 + [0x0A]))
        var printed: [String] = []
        for await output in run.output { if case .line(let line) = output { printed.append(String(decoding: line, as: UTF8.self)) } }
        #expect(printed == [#"{"id":"top","result":{}}"#, #"{"id":7,"result":{}}"#])
        #expect(await run.waitForExit() == .exited(98))
        #expect(run.stderrText.contains(#"fake codex: expected a turn/start request, read: {"id":"z","method":"turn/interrupt"}"#))
    }

    @Test(.timeLimit(.minutes(1)))
    func aWaitfileStepHoldsTheScenarioUntilTheFileExists() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let fake = try FakeCodex.make(in: temp.url)
        try fake.enqueue(["#waitfile go", #"{"method":"released","params":{}}"#, "#exit 0"])
        let run = try ManagedProcess.launch(fake.configuration(workspace: temp.url))
        let printed = Mutex<[String]>([])
        let reader = Task {
            for await output in run.output {
                if case .line(let line) = output { printed.withLock { $0.append(String(decoding: line, as: UTF8.self)) } }
            }
        }
        // Held: nothing printed and still running a while after the launch.
        try await Task.sleep(for: .milliseconds(300))
        #expect(printed.withLock { $0 }.isEmpty)
        try fake.touch("go")
        await reader.value
        #expect(await run.waitForExit() == .exited(0))
        #expect(printed.withLock { $0 } == [#"{"method":"released","params":{}}"#])
    }

    @Test(.timeLimit(.minutes(1)))
    func aServeStepAnswersEveryRequestOfItsMethodWithTheFilesCurrentText() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let fake = try FakeCodex.make(in: temp.url)
        try fake.enqueue(["#serve thread/items/list page"])
        try fake.answer("page", with: #"{"id":@ID@,"result":{"data":[],"n":1}}"#)
        let run = try ManagedProcess.launch(fake.configuration(workspace: temp.url))
        var lines = run.output.makeAsyncIterator()
        func next() async -> String? {
            guard case .line(let line)? = await lines.next() else { return nil }
            return String(decoding: line, as: UTF8.self)
        }
        try run.write(Data(#"{"method":"thread/items/list","id":"a-1","params":{}}"#.utf8 + [0x0A]))
        #expect(await next() == #"{"id":"a-1","result":{"data":[],"n":1}}"#)
        // Another method is only logged; the file's new text answers the next request.
        try run.write(Data(#"{"id":"a-2","method":"thread/turns/list","params":{}}"#.utf8 + [0x0A]))
        try fake.answer("page", with: #"{"id":@ID@,"result":{"data":[],"n":2}}"#)
        try run.write(Data(#"{"id":7,"method":"thread/items/list"}"#.utf8 + [0x0A]))
        #expect(await next() == #"{"id":7,"result":{"data":[],"n":2}}"#)
        run.closeInput()
        #expect(await next() == nil)
        #expect(await run.waitForExit() == .exited(0))
        #expect(fake.sentMethods() == ["thread/items/list", "thread/turns/list", "thread/items/list"])
        #expect(fake.launchHasExited(0))
    }

    @Test func theFakeAnswersVersionAndLogsWhatItWasGiven() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let fake = try FakeCodex.make(in: temp.url)
        #expect(await CodexProvider.version(of: fake.executable, environment: fake.environment) == CodexVersion(0, 165, 0))
        try fake.version("codex-cli 0.166.1")
        // The version cache keys on the binary's modification time, which the version file doesn't change: read the text.
        let configuration = ProcessConfiguration(
            executable: fake.executable, arguments: ["--version"], environment: fake.environment, currentDirectory: temp.url
        )
        let process = try ManagedProcess.launch(configuration)
        var text = ""
        for await output in process.output { if case .line(let line) = output { text += String(decoding: line, as: UTF8.self) } }
        #expect(text == "codex-cli 0.166.1")
        #expect(await CodexProvider.hasAppServer(fake.executable, environment: fake.environment))
        #expect(fake.launches().isEmpty, "--version and app-server --help use no scenario and log no launch")

        try fake.enqueue(["#read", #"{"method":"warning","params":{}}"#, "#stderr oops", "#exit 3"])
        var environment = fake.environment
        environment["CODEX_HOME"] = "/accounts/codex/a1"
        let run = try ManagedProcess.launch(ProcessConfiguration(
            executable: fake.executable, arguments: ["app-server", "--listen", "stdio://"], environment: environment, currentDirectory: temp.url
        ))
        try run.write(Data("hello\n".utf8))
        var printed: [String] = []
        for await output in run.output { if case .line(let line) = output { printed.append(String(decoding: line, as: UTF8.self)) } }
        #expect(await run.waitForExit() == .exited(3))
        #expect(printed == [#"{"method":"warning","params":{}}"#])
        #expect(run.stderrText.contains("oops"))
        #expect(fake.launches() == [["app-server", "--listen", "stdio://"]])
        #expect(fake.launchCodexHomes() == ["/accounts/codex/a1"])
        #expect(fake.launchDirectories().map { URL(fileURLWithPath: $0).resolvingSymlinksInPath() } == [temp.url.resolvingSymlinksInPath()])
        #expect(fake.stdinLines() == ["hello"])
    }

    /// Launches racing for the queue each claim their own scenario.
    @Test(.timeLimit(.minutes(1)))
    func concurrentLaunchesClaimDistinctScenarios() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let fake = try FakeCodex.make(in: temp.url)
        let count = 6
        for index in 0 ..< count { try fake.enqueue([#"{"n":\#(index)}"#, "#exit 0"]) }
        func launch(_ arguments: [String]) throws -> ManagedProcess {
            try ManagedProcess.launch(ProcessConfiguration(
                executable: fake.executable, arguments: arguments, environment: fake.environment, currentDirectory: temp.url
            ), registry: ProcessGroupRegistry())
        }
        let servers = try (0 ..< count).map { _ in try launch(["app-server", "--listen", "stdio://"]) }
        var printed: [String] = []
        for server in servers {
            for await output in server.output { if case .line(let line) = output { printed.append(String(decoding: line, as: UTF8.self)) } }
            #expect(await untilCancelled { await server.waitForExit() } == .exited(0))
        }
        #expect(Set(printed) == Set((0 ..< count).map { #"{"n":\#($0)}"# }), "each scenario ran exactly once: \(printed)")
    }

    // MARK: Through the runner

    @Test(.timeLimit(.minutes(1)))
    func aRecordedTurnRunsThroughTheRunner() async throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.fake.enqueue(fixture: "turn")
        var updates = f.log.stream.makeAsyncIterator()
        try await f.start("Run `ls -la`", settings: AgentSettings(effort: "medium", permissionMode: "auto"))
        let seen = await updates.collect { $0 == .turnEnded(succeeded: true) || AgentRunnerSeamTests.isExit($0) }
        #expect(seen.contains(.sessionIdentified("01a193b7-73e8-7571-9618-9f7a629b8716")))
        #expect(seen.contains(.turnStarted))
        #expect(seen.last == .turnEnded(succeeded: true))
        #expect(seen.contains(.contextUsage(21_370)))
        // What the daemon sent, in order, each request answered under its own id.
        #expect(f.fake.sentMethods() == ["initialize", "initialized", "thread/start", "turn/start"])
        let messages = f.fake.stdinMessages()
        #expect(messages.compactMap { $0["id"]?.stringValue } == ["percolator-ctl-1", "percolator-ctl-2", "percolator-ctl-3"])
        #expect(messages[2]["params"]?["cwd"] == .string(f.temp.url.path))
        #expect(messages[3]["params"]?["threadId"] == .string("01a193b7-73e8-7571-9618-9f7a629b8716"))
        #expect(messages[3]["params"]?["effort"] == .string("medium"))
        let conversation = f.hub.conversation(Self.agent)
        let texts = conversation.items.compactMap { item -> String? in
            guard case .assistant(let message) = item, case .text(let text)? = message.blocks.first else { return nil }
            return text
        }
        #expect(texts.last == "Ran `ls -la` and created `notes.txt` containing `hello`.")
        #expect(conversation.toolResults["exec-68b45191-d037-4b91-9a9b-7b8837bbdc9a"]?.isError == false)
        await f.runner.stop()
    }

    static let turnThread = "01a193b7-73e8-7571-9618-9f7a629b8716"

    /// `onRefused` (#758) runs once Codex answers the written prompt with an error, never for an accepted one.
    @Test(.timeLimit(.minutes(1)))
    func aRefusedPromptRunsItsRefusalHandlerAndAnAcceptedOneDoesnt() async throws {
        for refused in [true, false] {
            let f = try Fixture()
            defer { f.temp.remove() }
            let steps = try FakeCodex.scenario("turn")
            let start = try #require(steps.firstIndex(of: "#request turn/start"))
            try f.fake.enqueue(refused
                ? Array(steps[...start]) + [#"{"id":@ID:turn/start@,"error":{"code":-32600,"message":"no thread"}}"#, "#hang"]
                : steps)
            let calls = Mutex(0)
            var updates = f.log.stream.makeAsyncIterator()
            try await f.runner.startTurn("hi", idleTimeout: .seconds(60), preamble: "note\n\n", onRefused: { calls.withLock { $0 += 1 } },
                                         launchWithSettings: { [fake = f.fake, temp = f.temp] in
                LaunchPlan(configuration: fake.configuration(workspace: temp.url), settings: AgentSettings(), conversation: .new(id: nil))
            })
            let seen = await updates.collect { $0.endsTurn || AgentRunnerSeamTests.isExit($0) }
            #expect(seen.last == .turnEnded(succeeded: !refused))
            if refused { #expect(await waitFor { calls.withLock { $0 } == 1 }) }
            #expect(calls.withLock { $0 } == (refused ? 1 : 0))
            #expect(try #require(try await f.fake.waitForStdinLine(containing: "turn/start")).contains("note\\n\\nhi"))
            await f.runner.stop()
        }
    }

    /// The recorded turn up to its `turn/start`, whose answer comes 0.3 s late (the turn named `tu-late`); then the fake
    /// expects a `turn/interrupt` and ends the turn interrupted.
    static func lateTurnAnswerSteps() throws -> [String] {
        let steps = try FakeCodex.scenario("turn")
        let start = try #require(steps.firstIndex(of: "#request turn/start"))
        return Array(steps[..<start]) + [
            "#request turn/start", "#sleep 0.3",
            #"{"id":@ID:turn/start@,"result":{"turn":{"id":"tu-late","items":[],"status":"inProgress","error":null}}}"#,
            "#request turn/interrupt", #"{"id":@ID:turn/interrupt@,"result":{}}"#,
            #"{"method":"turn/completed","params":{"threadId":"\#(turnThread)","turn":{"id":"tu-late","items":[],"status":"interrupted","error":null}}}"#,
            "#hang",
        ]
    }

    /// The interrupt reached Codex naming the late-named turn, after the `turn/start` answer, and the turn ended interrupted.
    static func expectInterruptSent(_ f: Fixture, updates: inout AsyncStream<AgentRunnerUpdate>.Iterator) async throws {
        let line = try #require(try await f.fake.waitForStdinLine(containing: "turn/interrupt"), "the interrupt was never sent")
        let interrupt = try JSONDecoder().decode(JSONValue.self, from: Data(line.utf8))
        #expect(interrupt["params"] == .object(["threadId": .string(turnThread), "turnId": .string("tu-late")]))
        #expect(f.fake.sentMethods().suffix(2) == ["turn/start", "turn/interrupt"])
        let seen = await updates.collect { $0.endsTurn || AgentRunnerSeamTests.isExit($0) }
        #expect(seen.last == .turnEnded(succeeded: false))
        #expect(f.hub.conversation(agent).items.contains {
            if case .turnResult(let result) = $0 { result.subtype == "interrupted" } else { false }
        })
    }

    @Test(.timeLimit(.minutes(1)))
    func anInterruptBeforeCodexNamesTheTurnIsSentOnceItDoes() async throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.fake.enqueue(try Self.lateTurnAnswerSteps())
        var updates = f.log.stream.makeAsyncIterator()
        try await f.start("hi")
        // The prompt is written; Codex hasn't answered it yet, so the connection can't name the turn.
        await f.runner.interrupt()
        try await Self.expectInterruptSent(f, updates: &updates)
        await f.runner.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func anInterruptWhileTheTurnStartsIsSentOnceCodexNamesTheTurn() async throws {
        let f = try Fixture(interruptOnTurnStart: true)
        defer { f.temp.remove() }
        try f.fake.enqueue(try Self.lateTurnAnswerSteps())
        var updates = f.log.stream.makeAsyncIterator()
        try await f.start("hi")
        try await Self.expectInterruptSent(f, updates: &updates)
        await f.runner.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func anApprovalIsAnsweredThroughTheRunner() async throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.fake.enqueue(fixture: "approval-accept")
        var updates = f.log.stream.makeAsyncIterator()
        try await f.start("touch approved.txt", settings: AgentSettings(permissionMode: "read-only"))
        _ = await updates.collect { $0 == .waitingForUser }
        try await f.runner.respond(to: "codex-0", with: .allow)
        let seen = await updates.collect { $0 == .turnEnded(succeeded: true) || AgentRunnerSeamTests.isExit($0) }
        #expect(seen.last == .turnEnded(succeeded: true))
        let answer = try #require(f.fake.stdinLines().first { $0.contains("decision") })
        #expect(answer == #"{"id":0,"result":{"decision":"accept"}}"#)
        await f.runner.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aResumeCodexRefusesFallsBackToANewThread() async throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        // The recorded turn, with a refused `thread/resume` in front of its `thread/start`.
        var steps = try FakeCodex.scenario("turn")
        let start = try #require(steps.firstIndex(of: "#request thread/start"))
        steps.insert(contentsOf: [
            "#request thread/resume", #"{"id":@ID:thread/resume@,"error":{"code":-32600,"message":"no rollout found for thread"}}"#,
        ], at: start)
        try f.fake.enqueue(steps)
        var updates = f.log.stream.makeAsyncIterator()
        try await f.start("hi", conversation: .resume("01a193b7-0000-7000-8000-000000000000"))
        let seen = await updates.collect { $0 == .turnEnded(succeeded: true) || AgentRunnerSeamTests.isExit($0) }
        #expect(seen.last == .turnEnded(succeeded: true))
        // The fresh thread's id replaces the stored one.
        #expect(seen.contains(.sessionIdentified("01a193b7-73e8-7571-9618-9f7a629b8716")))
        #expect(f.fake.sentMethods() == ["initialize", "initialized", "thread/resume", "thread/start", "turn/start"])
        await f.runner.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aResumeThatTimesOutFailsTheLaunchWithoutAFallback() async throws {
        // Codex may still be loading the thread: starting a second one beside it would be wrong.
        let f = try Fixture(threadTimeout: .milliseconds(300))
        defer { f.temp.remove() }
        try f.fake.enqueue(Array(try FakeCodex.scenario("turn").prefix(3)) + ["#request thread/resume", "#hang"])
        var updates = f.log.stream.makeAsyncIterator()
        let error = await #expect(throws: ProtocolError.self) {
            try await f.start("hi", conversation: .resume("01a193b7-0000-7000-8000-000000000000"))
        }
        #expect(error == ProtocolError(code: .launchFailed, message: "Couldn't start Codex: timeout"))
        let seen = await updates.collect(until: AgentRunnerSeamTests.isExit)
        guard case .exited(let exit?) = seen.last else { Issue.record("no launch failure: \(seen)"); return }
        #expect(exit.reason == .launchFailed)
        #expect(!f.fake.sentMethods().contains("thread/start"))
        #expect(f.hub.conversation(Self.agent).items.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func aCodexThatExitsDuringTheResumeFailsTheLaunch() async throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.fake.enqueue(Array(try FakeCodex.scenario("turn").prefix(3)) + ["#request thread/resume", "#sleep 0.2", "#stderr gone", "#exit 1"])
        var updates = f.log.stream.makeAsyncIterator()
        await #expect(throws: ProtocolError.self) { try await f.start("hi", conversation: .resume("01a193b7-0000-7000-8000-000000000000")) }
        let seen = await updates.collect(until: AgentRunnerSeamTests.isExit)
        guard case .exited(let exit?) = seen.last else { Issue.record("no launch failure: \(seen)"); return }
        #expect(exit.reason == .launchFailed)
        #expect(!f.fake.sentMethods().contains("thread/start"))
        #expect(f.hub.conversation(Self.agent).items.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func aRefusedFallbackFailsTheLaunch() async throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.fake.enqueue(Array(try FakeCodex.scenario("turn").prefix(3)) + [
            "#request thread/resume", #"{"id":@ID:thread/resume@,"error":{"code":-32600,"message":"no rollout"}}"#,
            "#request thread/start", #"{"id":@ID:thread/start@,"error":{"code":-32600,"message":"no cwd"}}"#, "#hang",
        ])
        var updates = f.log.stream.makeAsyncIterator()
        let error = await #expect(throws: ProtocolError.self) {
            try await f.start("hi", conversation: .resume("01a193b7-0000-7000-8000-000000000000"))
        }
        #expect(error == ProtocolError(code: .launchFailed, message: "Couldn't start Codex: no cwd"))
        _ = await updates.collect(until: AgentRunnerSeamTests.isExit)
        #expect(f.fake.sentMethods() == ["initialize", "initialized", "thread/resume", "thread/start"])
    }
}
