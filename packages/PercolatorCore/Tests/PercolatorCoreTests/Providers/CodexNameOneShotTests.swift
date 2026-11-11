import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// The Codex naming one-shot against `FakeCodex` replaying the recorded `name` run (no tokens): what it sends, the answer
/// it reads, every failure as nil, and its app-server always gone when it returns. Variants are built in code from the
/// recording (fixtures are never edited).
@Suite(.timeLimit(.minutes(1))) struct CodexNameOneShotTests {
    static let task = "Fix the keychain crash when the app launches"
    /// The recorded answer as it sits in the recording's JSON text (`item/completed` and `turn/completed` items).
    static let recordedAnswer = #"{\"title\":\"Fix Keychain Launch Crash\",\"branch\":\"fix-keychain-launch-crash\"}"#

    struct Rig {
        let temp: TempDir
        let home: URL
        let fake: FakeCodex
        let registry = ProcessGroupRegistry()

        init() throws {
            temp = try TempDir()
            home = temp.url.appending(path: "home", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
            fake = try FakeCodex.make(in: temp.url)
        }

        func request(model: String = "gpt-6-luna", environment: [String: String] = [:]) -> NameRequest {
            var env = fake.environment.merging(["PATH": "/usr/bin:/bin", "HOME": temp.url.path]) { _, new in new }
            env.merge(environment) { _, new in new }
            return NameRequest(binary: fake.executable, environment: env, directory: home, task: CodexNameOneShotTests.task, instructions: nil, model: model)
        }

        func generate(
            _ request: NameRequest? = nil, timeout: Duration = TestTiming.beyondTheTimeLimit, clock: any Clock<Duration> = ContinuousClock()
        ) async -> GeneratedName? {
            let request = request ?? self.request()
            return await CodexNameOneShot.generate(
                request, configuration: CodexNameOneShot.configuration(for: request), timeout: timeout, registry: registry, clock: clock
            )
        }

        func pid() throws -> pid_t { try #require(fake.launchPIDs().first) }

        func sent(_ method: String) -> JSONValue? {
            fake.stdinMessages().first { $0["method"]?.stringValue == method }?["params"]
        }
    }

    /// The recorded naming launch as the one-shot makes it (the recorder's own `model/list` left out).
    static func recorded() throws -> [String] {
        try FakeCodex.scenario("name", dropping: ["model/list"])
    }

    /// The recording with the model's answer text replaced by `text`.
    static func answering(_ text: String) throws -> [String] {
        let encoded = try #require(String(data: try JSONEncoder().encode(text), encoding: .utf8))
        let body = String(encoded.dropFirst().dropLast())
        return try recorded().map { $0.replacingOccurrences(of: recordedAnswer, with: body) }
    }

    /// The recording up to and including the first step containing `marker`.
    static func recorded(through marker: String) throws -> [String] {
        let steps = try recorded()
        let end = try #require(steps.firstIndex { $0.contains(marker) })
        return Array(steps[...end])
    }

    @Test(.timeLimit(.minutes(1)))
    func theRecordedRunIsTheNormalizedNameAndSendsTheNamingThread() async throws {
        let r = try Rig()
        defer { r.temp.remove() }
        try r.fake.enqueue(try Self.recorded())
        let name = await r.generate(r.request(environment: ["CODEX_HOME": "/accounts/codex/a1"]))
        #expect(name == GeneratedName(title: "Fix Keychain Launch Crash", branch: "fix-keychain-launch-crash"))
        #expect(r.fake.launches() == [["app-server", "--listen", "stdio://"]])
        #expect(r.fake.launchCodexHomes() == ["/accounts/codex/a1"])
        #expect(r.fake.launchDirectories().map { URL(fileURLWithPath: $0).resolvingSymlinksInPath() } == [r.home.resolvingSymlinksInPath()])
        #expect(r.fake.sentMethods() == ["initialize", "initialized", "thread/start", "turn/start"])
        let thread = try #require(r.sent("thread/start"))
        #expect(thread["cwd"] == .string(r.home.path))
        #expect(thread["model"] == .string("gpt-6-luna"))
        #expect(thread["ephemeral"] == .bool(true))
        #expect(thread["sandbox"] == .string("read-only"))
        #expect(thread["approvalPolicy"] == .string("never"))
        #expect(thread["approvalsReviewer"] == .string("user"))
        #expect(thread["baseInstructions"] == .string(NamingPrompt.system))
        let turn = try #require(r.sent("turn/start"))
        #expect(turn["threadId"] == .string("01a1ac8d-610d-7570-b8cb-8597b21fc354"))
        #expect(turn["input"] == .array([.object(["type": .string("text"), "text": .string(NamingPrompt.user(task: Self.task, instructions: nil))])]))
        #expect(turn["effort"] == .string("low"))
        let schema = try #require(turn["outputSchema"])
        #expect(schema["type"] == .string("object"))
        #expect(schema["required"] == .array([.string("title"), .string("branch")]))
        #expect(schema["additionalProperties"] == .bool(false))
        #expect(schema["properties"]?["title"]?["type"] == .string("string"))
        #expect(schema["properties"]?["branch"]?["type"] == .string("string"))
        await ProviderNameGeneratorTests.expectGone(try r.pid())
        #expect(r.registry.live.isEmpty)
    }

    /// A Claude model (legacy config `haiku`, a `claude-…` id) can't run on Codex: the provider never launches an app-server.
    @Test(.timeLimit(.minutes(1)), arguments: ["haiku", "claude-sonnet-5-5"])
    func aClaudeModelNeverLaunches(model: String) async throws {
        let r = try Rig()
        defer { r.temp.remove() }
        try r.fake.enqueue(try Self.recorded())
        let name = await CodexProvider.patient.generateName(r.request(model: model), timeout: TestTiming.beyondTheTimeLimit, registry: r.registry)
        #expect(name == nil)
        #expect(r.fake.launches().isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func aCodexModelStillRunsThroughTheProvider() async throws {
        let r = try Rig()
        defer { r.temp.remove() }
        try r.fake.enqueue(try Self.recorded())
        let name = await CodexProvider.patient.generateName(r.request(model: "gpt-6-luna"), timeout: TestTiming.beyondTheTimeLimit, registry: r.registry)
        #expect(name != nil)
        #expect(r.fake.launches().count == 1)
    }

    @Test(.timeLimit(.minutes(1)))
    func theRequestedModelIsSent() async throws {
        let r = try Rig()
        defer { r.temp.remove() }
        try r.fake.enqueue(try Self.recorded())
        _ = await r.generate(r.request(model: "gpt-6.1-sol"))
        #expect(r.sent("thread/start")?["model"] == .string("gpt-6.1-sol"))
        #expect(r.fake.launchCodexHomes() == [nil])
    }

    @Test(.timeLimit(.minutes(1)), arguments: [
        "Fix Keychain Launch Crash", "not json at all", #"{"title": "Fix It"}"#, #"{"title": "  ", "branch": "fix-it"}"#,
        #"{"title": "Fix It", "branch": "--"}"#, "",
    ])
    func anUnusableAnswerIsNil(_ text: String) async throws {
        let r = try Rig()
        defer { r.temp.remove() }
        try r.fake.enqueue(try Self.answering(text))
        #expect(await r.generate() == nil)
        await ProviderNameGeneratorTests.expectGone(try r.pid())
    }

    @Test(.timeLimit(.minutes(1)))
    func anAnswerInProseOrAFenceIsStillRead() async throws {
        let r = try Rig()
        defer { r.temp.remove() }
        try r.fake.enqueue(try Self.answering("```json\n{\"title\": \"Fix It\", \"branch\": \"fix-it\"}\n```"))
        #expect(await r.generate() == GeneratedName(title: "Fix It", branch: "fix-it"))
    }

    /// The recorded auth failure's end (the final `error` and a failed `turn/completed`) after the naming turn started.
    @Test(.timeLimit(.minutes(1)))
    func aFailedTurnIsNil() async throws {
        let r = try Rig()
        defer { r.temp.remove() }
        let failure = try FakeCodex.scenario("auth-failure")
        let completed = try #require(failure.last { $0.contains(#""method":"turn/completed""#) })
        let error = try #require(failure.last { $0.contains(#""method":"error""#) })
        try r.fake.enqueue(try Self.recorded(through: #""method":"turn/started""#) + [error, completed])
        #expect(await r.generate() == nil)
        await ProviderNameGeneratorTests.expectGone(try r.pid())
    }

    /// An answer came, but the turn ended other than `completed`: not trusted.
    @Test(.timeLimit(.minutes(1)), arguments: ["failed", "interrupted"])
    func anAnswerOfATurnThatDidntCompleteIsNil(_ status: String) async throws {
        let r = try Rig()
        defer { r.temp.remove() }
        let steps = try Self.recorded().map { step in
            step.contains(#""method":"turn/completed""#) ? step.replacingOccurrences(of: #""status":"completed""#, with: #""status":"\#(status)""#) : step
        }
        #expect(steps.contains { $0.contains(#""status":"\#(status)""#) })
        try r.fake.enqueue(steps)
        #expect(await r.generate() == nil)
        await ProviderNameGeneratorTests.expectGone(try r.pid())
    }

    @Test(.timeLimit(.minutes(1)), arguments: ["thread/start", "turn/start"])
    func anErrorAnswerIsNil(_ method: String) async throws {
        let r = try Rig()
        defer { r.temp.remove() }
        try r.fake.enqueue(try Self.recorded(through: "#request \(method)") + [CodexRecorded.refusal(method, "model not available")])
        #expect(await r.generate() == nil)
        await ProviderNameGeneratorTests.expectGone(try r.pid())
        if method == "thread/start" { #expect(!r.fake.sentMethods().contains("turn/start")) }
    }

    /// Codex exiting right after `turn/completed`: the completed turn's answer still counts.
    @Test(.timeLimit(.minutes(1)))
    func codexExitingRightAfterTheTurnCompletedStillAnswers() async throws {
        let r = try Rig()
        defer { r.temp.remove() }
        try r.fake.enqueue(try Self.recorded(through: #""method":"turn/completed""#) + ["#exit 0"])
        #expect(await r.generate() == GeneratedName(title: "Fix Keychain Launch Crash", branch: "fix-keychain-launch-crash"))
        await ProviderNameGeneratorTests.expectGone(try r.pid())
    }

    // The timeout tests run on a `ManualClock` (#402): one that is never advanced can't end a run, so only the exit or
    // the cancellation can (a wrong wait runs into the time limit); the timeout fires only when the test advances it.

    @Test(.timeLimit(.minutes(1)))
    func codexExitingMidTurnIsNilAtOnce() async throws {
        let r = try Rig()
        defer { r.temp.remove() }
        try r.fake.enqueue(try Self.recorded(through: #""method":"turn/started""#) + ["#exit 0"])
        #expect(await r.generate(timeout: .seconds(20), clock: ManualClock()) == nil)
        await ProviderNameGeneratorTests.expectGone(try r.pid())
    }

    @Test(.timeLimit(.minutes(1)))
    func aTurnThatNeverEndsIsNilAtTheTimeoutAndCodexIsGone() async throws {
        let r = try Rig()
        defer { r.temp.remove() }
        try r.fake.enqueue(try Self.recorded(through: "@ID:turn/start@") + ["#hang"])
        let clock = ManualClock()
        async let name = r.generate(timeout: .seconds(1), clock: clock)
        #expect(await waitFor { r.fake.stdinLines().contains { $0.contains("turn/start") } })
        clock.advance(by: .seconds(1))
        #expect(await name == nil)
        await ProviderNameGeneratorTests.expectGone(try r.pid())
        #expect(r.registry.live.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func aServerThatNeverAnswersIsBoundedByTheTimeoutOverall() async throws {
        let r = try Rig()
        defer { r.temp.remove() }
        try r.fake.enqueue(try Self.recorded(through: "#request thread/start") + ["#hang"])
        let clock = ManualClock()
        async let name = r.generate(timeout: .seconds(1), clock: clock)
        #expect(await waitFor { r.fake.stdinLines().contains { $0.contains("thread/start") } })
        clock.advance(by: .seconds(1))
        #expect(await name == nil)
        await ProviderNameGeneratorTests.expectGone(try r.pid())
    }

    @Test(.timeLimit(.minutes(1)))
    func cancellingEndsItAndCodex() async throws {
        let r = try Rig()
        defer { r.temp.remove() }
        try r.fake.enqueue(try Self.recorded(through: "@ID:turn/start@") + ["#hang"])
        let task = Task { await r.generate(timeout: .seconds(30), clock: ManualClock()) }
        #expect(await waitFor { r.fake.stdinLines().contains { $0.contains("turn/start") } })
        task.cancel()
        #expect(await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() } == nil)
        await ProviderNameGeneratorTests.expectGone(try r.pid())
        #expect(r.registry.live.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func aMissingBinaryIsNil() async throws {
        let r = try Rig()
        defer { r.temp.remove() }
        var request = r.request()
        request.binary = r.temp.url.appending(path: "no-codex")
        #expect(await r.generate(request) == nil)
        #expect(r.registry.live.isEmpty)
    }

    // MARK: Naming model

    /// The recorded catalog's models (`model/list`, as the probe reads them).
    static func catalog() throws -> [ModelInfo] {
        let line = try #require(try CodexFixtures.lines("catalog").first { line in
            line.direction == "in" && (line.message?["result"] as? [String: Any])?["data"] != nil
        })
        let data = try JSONSerialization.data(withJSONObject: try #require(line.message?["result"]))
        return CodexHistory.models(from: try JSONDecoder().decode(JSONValue.self, from: data))
    }

    @Test func theNamingModelIsTheAffordableOneThenALunaThenTheFallback() throws {
        let provider = CodexProvider()
        let catalog = try Self.catalog()
        #expect(catalog.contains { $0.value == "gpt-6-luna" })
        #expect(provider.namingModel(catalog: catalog) == "gpt-6-luna")
        let reordered = catalog.filter { $0.value != "gpt-6-luna" } + catalog.filter { $0.value == "gpt-6-luna" }
        #expect(provider.namingModel(catalog: reordered) == "gpt-6-luna", "the affordable one, wherever it is listed")
        let noAffordable = catalog.filter { !($0.description ?? "").lowercased().contains("affordable") }
        #expect(provider.namingModel(catalog: noAffordable) == "gpt-5.6-luna")
        let noLuna = noAffordable.filter { !$0.value.hasSuffix("-luna") }
        #expect(provider.namingModel(catalog: noLuna) == CodexProvider.fallbackNamingModel)
        #expect(provider.namingModel(catalog: []) == CodexProvider.fallbackNamingModel)
        #expect(CodexProvider.fallbackNamingModel == "gpt-6-luna")
    }
}
