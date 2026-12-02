import Foundation
@testable import PercolatorCore
import PercolatorProtocol
@testable import PercolatorUIHarnessKit
import Testing

/// The demo world's providers (#1213): the catalogs, plans and usage the checked-in fake `claude` and fake `codex` answer
/// with, read back through the daemon's own probes (the paths real catalogs and usage take).
@Suite(.timeLimit(.minutes(1))) struct DemoProvidersTests {
    static let now = Date(timeIntervalSince1970: 1_800_000_000)

    static func providers() throws -> (claude: DemoWorld.Provider, codex: DemoWorld.Provider) {
        let providers = try #require(try DemoWorld.load().providers)
        return (try #require(providers.claude), try #require(providers.codex))
    }

    static func config(_ json: String) throws -> ResolvedConfig {
        ResolvedConfig(try JSONDecoder().decode(PercolatorConfig.self, from: Data(json.utf8)))
    }

    static func approximately(_ a: Double?, _ b: Double) -> Bool { a.map { abs($0 - b) < 0.0001 } ?? false }

    // MARK: The world

    @Test func theWorldRunsOpusUnderItsDisplayNameAndGivesCodexOtherUsage() throws {
        let (claude, codex) = try Self.providers()
        #expect(claude.model == "claude-opus-5-5")
        #expect(claude.models.first { $0.resolvedModel == "claude-opus-5-5" && $0.value != "default" }?.displayName == "Opus 5.5")
        let claudeUsage = try #require(claude.usage)
        let codexUsage = try #require(codex.usage)
        #expect(claudeUsage.fiveHour.utilization != codexUsage.fiveHour.utilization)
        #expect(claudeUsage.sevenDay.utilization != codexUsage.sevenDay.utilization)
    }

    /// Every turn's init line names the world's model, the id the status bar looks up in the catalog.
    @Test func turnsRunTheWorldsModel() throws {
        let world = try DemoWorld.load()
        let turn = try #require(world.session(named: "Raise the Honk Limit to 11")?.turn)
        let lines = DemoTurns.lines(for: turn, id: "t", model: world.providers?.claude?.model)
        let line = try #require(lines.first)
        let object = try #require(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
        #expect(object["model"] as? String == "claude-opus-5-5")
    }

    @Test func theAnswersAreWrittenPerProviderUnderTheHome() throws {
        let world = try DemoWorld.load()
        let temp = try TempDir()
        defer { temp.remove() }
        try DemoProviders.write(world, into: temp.url, now: Self.now)
        let directory = temp.url.appending(path: DemoProviders.directoryName)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.appending(path: "claude").path).sorted()
            == ["get_usage.json", "initialize.json"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.appending(path: "codex").path).sorted()
            == ["account-rateLimits-read.json", "account-read.json", "initialize.json", "model-list.json"])
        // One line each: the fakes print a file as one JSON-RPC or stream-json line.
        for provider in ["claude", "codex"] {
            for name in try FileManager.default.contentsOfDirectory(atPath: directory.appending(path: provider).path) {
                let text = try String(contentsOf: directory.appending(path: "\(provider)/\(name)"), encoding: .utf8)
                #expect(!text.contains("\n"), "\(provider)/\(name)")
            }
        }
    }

    // MARK: Through the daemon's probes

    /// The real Claude catalog probe against the checked-in fake `claude`, run in a home holding the world's answers.
    @Test func claudesProbeReadsTheWorldsCatalogPlanAndUsage() async throws {
        let world = try DemoWorld.load()
        let (claude, _) = try Self.providers()
        let temp = try TempDir()
        defer { temp.remove() }
        try DemoProviders.write(world, into: temp.url, now: Self.now)
        let registry = ProcessGroupRegistry()
        let configuration = CatalogProbe.configuration(
            binary: FixtureDaemon.fakeClaude, config: try Self.config("{}"), baseEnvironment: ["PATH": "/usr/bin:/bin", "HOME": temp.url.path],
            accountOverlay: [:], home: temp.url)
        let result = try #require(await CatalogProbe(timeout: .seconds(30), registry: registry, clock: ContinuousClock()).run(configuration))
        #expect(result.models.map(\.value) == claude.models.map(\.value))
        #expect(result.models.map(\.displayName) == claude.models.map(\.displayName))
        #expect(result.models.map(\.resolvedModel) == claude.models.map(\.resolvedModel))
        #expect(result.plan == claude.plan)
        let usage = try #require(claude.usage)
        #expect(Self.approximately(result.usage?.fiveHour?.utilization, usage.fiveHour.utilization))
        #expect(Self.approximately(result.usage?.sevenDay?.utilization, usage.sevenDay.utilization))
        #expect(result.usage?.fiveHour?.resetsAt == Self.now.addingTimeInterval(Double(usage.fiveHour.resetsInMinutes) * 60))
        #expect(registry.live.isEmpty)
    }

    /// Outside the demo (no answers above its directory) the fake `claude` still leaves `initialize` unanswered, as the
    /// iOS lane's fixtures expect: the probe reads nothing.
    @Test func outsideTheDemoTheFakeClaudeAnswersNoCatalog() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let configuration = CatalogProbe.configuration(
            binary: FixtureDaemon.fakeClaude, config: try Self.config("{}"), baseEnvironment: ["PATH": "/usr/bin:/bin", "HOME": temp.url.path],
            accountOverlay: [:], home: temp.url)
        let clock = ManualClock()
        let probe = Task { await CatalogProbe(timeout: .seconds(5), registry: ProcessGroupRegistry(), clock: clock).run(configuration) }
        await clock.waitForSleepers(1)
        clock.advance(by: .seconds(5))
        #expect(await probe.value?.models.isEmpty ?? true)
    }

    /// The fake `codex` passes the daemon's capability check, and the real Codex probe reads the world's catalog, plan
    /// and usage windows from it.
    @Test func codexsProbeReadsTheWorldsCatalogPlanAndUsage() async throws {
        let world = try DemoWorld.load()
        let (_, codex) = try Self.providers()
        let temp = try TempDir()
        defer { temp.remove() }
        try DemoProviders.write(world, into: temp.url, now: Self.now)
        let config = try Self.config(#"{"codex":{"binaryPath":"\#(FixtureDaemon.fakeCodex.path)"}}"#)
        let environment = ["PATH": "/usr/bin:/bin", "HOME": temp.url.path]
        let provider = CodexProvider()
        let info = await provider.info(config: config, environment: environment)
        #expect(info.available, "\(info.unavailableReason ?? "")")

        let registry = ProcessGroupRegistry()
        let configuration = provider.probeConfiguration(
            binary: FixtureDaemon.fakeCodex, config: config, baseEnvironment: environment, accountOverlay: [:], home: temp.url)
        let result = try #require(await provider.probe(configuration, timeout: .seconds(30), registry: registry))
        #expect(result.models.map(\.value) == codex.models.map(\.value))
        #expect(result.models.map(\.displayName) == codex.models.map(\.displayName))
        #expect(result.models.first?.effortLevels == codex.models.first?.effortLevels)
        #expect(result.plan == codex.plan)
        #expect(result.planRead)
        let usage = try #require(codex.usage)
        #expect(Self.approximately(result.usage?.fiveHour?.utilization, usage.fiveHour.utilization))
        #expect(Self.approximately(result.usage?.sevenDay?.utilization, usage.sevenDay.utilization))
        #expect(result.usage?.fiveHour?.durationMinutes == 300)
        #expect(result.usage?.sevenDay?.durationMinutes == 10_080)
        #expect(result.usage?.sevenDay?.resetsAt == Self.now.addingTimeInterval(Double(usage.sevenDay.resetsInMinutes) * 60))
        #expect(registry.live.isEmpty)
    }

    /// Without the world's answers the fake `codex` refuses every request (a JSON-RPC error), so nothing is read.
    @Test func outsideTheDemoTheFakeCodexAnswersNothing() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let config = try Self.config(#"{"codex":{"binaryPath":"\#(FixtureDaemon.fakeCodex.path)"}}"#)
        let provider = CodexProvider()
        let configuration = provider.probeConfiguration(
            binary: FixtureDaemon.fakeCodex, config: config, baseEnvironment: ["PATH": "/usr/bin:/bin", "HOME": temp.url.path],
            accountOverlay: [:], home: temp.url)
        #expect(await provider.probe(configuration, timeout: .seconds(30), registry: ProcessGroupRegistry()) == nil)
    }
}
