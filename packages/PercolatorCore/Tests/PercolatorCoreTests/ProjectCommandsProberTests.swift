import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// A never-launched project's slash commands (#823): one token-free `initialize` probe in the project's folder fills
/// `Project.slashCommands` while it has none; a launch's list always wins.
@Suite(.timeLimit(.minutes(1))) struct ProjectCommandsProberTests {
    static let host = HostID(rawValue: "test")
    static let commands = ["compact", "ptr:issue"]
    static let details: [SlashCommandDetail] = [.init(name: "ptr:issue", description: "Work an issue", argumentHint: "<n>")]

    static var answer: String {
        "#control " + FakeLine.initializeResponse(models: [], mode: "default", commands: commands, details: details)
    }

    struct Rig {
        let temp: TempDir
        let fake: FakeClaude
        let hub = EventHub()
        let store: StateStore
        let paths: PercolatorPaths
        let registry = ProcessGroupRegistry()

        init() throws {
            temp = try TempDir()
            fake = try FakeClaude.make(in: temp.url)
            paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
            try paths.createDirectories()
            store = StateStore(paths: paths, hub: hub)
        }

        /// A project in its own folder under the rig (created), with `commands` as its Claude list.
        @discardableResult
        func addProject(_ local: String, commands: [String]? = nil) async throws -> Project {
            let folder = temp.url.appending(path: local, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let project = Project(
                id: ProjectID(host: ProjectCommandsProberTests.host, local: local), name: local, path: folder.path, isGitRepository: false,
                slashCommands: commands.map { [.claude: $0] })
            return try await store.addProject(at: project.path) { project }
        }

        func prober(
            enabled: Bool = true, provider: any AgentProvider = AgentProviders.accountsProvider, binaryPath: String? = nil,
            overlay: @escaping @Sendable (Project) async -> [String: String]? = { _ in [:] }
        ) -> ProjectCommandsProber {
            let fake = fake
            let base = ["PATH": "/usr/bin:/bin", "HOME": temp.url.path].merging(fake.environment) { _, new in new }
            return ProjectCommandsProber(
                enabled: enabled, provider: provider, timeout: TestTiming.beyondTheTimeLimit, registry: registry, store: store, hub: hub,
                config: { _ in
                    var config = CatalogProbeTests.emptyConfig
                    config.claudeBinaryPath = binaryPath ?? fake.executable.path
                    config.env = fake.environment
                    return config
                },
                environment: { base }, overlay: overlay)
        }

        func list(_ project: Project) async -> [String]? {
            await store.project(project.id)?.slashCommands?[.claude]
        }
    }

    @Test func aProjectWithoutAListGetsTheProbesCommandsFromItsOwnFolder() async throws {
        let r = try Rig()
        defer { r.temp.remove() }
        let project = try await r.addProject("snout")
        try r.fake.enqueue([Self.answer])
        var events = r.hub.subscribe().makeAsyncIterator()
        let prober = r.prober()
        await prober.start()

        #expect(await waitFor { await r.list(project) == Self.commands })
        // Published to clients, details merged host-wide like a launch's.
        var published = false
        while let event = await events.next() {
            if case .projectUpserted(let stored) = event.event, stored.slashCommands?[.claude] == Self.commands { published = true; break }
        }
        #expect(published)
        // Merged after the project is published.
        #expect(await waitFor { await r.store.slashCommandDetails[.claude]?.contains(Self.details[0]) == true })
        #expect(r.fake.launchDirectories() == [project.path])
        // `initialize` alone: no usage or settings request.
        #expect(await waitFor { await prober.finishedProbes == 1 })
        let lines = r.fake.stdinLines()
        #expect(lines.count == 1)
        #expect(lines.first?.contains(#""subtype":"initialize""#) == true)
        try CatalogProbeTests.expectLaunchedOnceAndGone(r.fake)
        await prober.shutdown()
    }

    @Test func aProjectThatHasAListIsNeverProbed() async throws {
        let r = try Rig()
        defer { r.temp.remove() }
        let listed = try await r.addProject("listed", commands: ["live"])
        try r.fake.enqueue([Self.answer])
        let prober = r.prober()
        await prober.start()
        // A project added later is probed: the listed one, considered first, never was.
        let later = try await r.addProject("later")
        #expect(await waitFor { await r.list(later) == Self.commands })
        #expect(r.fake.launchDirectories() == [later.path])
        #expect(await r.list(listed) == ["live"])
        await prober.shutdown()
    }

    @Test func aLaunchsListArrivingDuringTheProbeWins() async throws {
        let r = try Rig()
        defer { r.temp.remove() }
        let project = try await r.addProject("snout")
        try r.fake.enqueue(["#waitfile go", Self.answer])
        let prober = r.prober()
        await prober.start()
        #expect(await waitFor { r.fake.launchPIDs().count == 1 })
        try await r.store.updateProject(project.id) { $0.slashCommands = [.claude: ["live"]] }
        try r.fake.touch("go")
        #expect(await waitFor { await prober.finishedProbes == 1 })
        #expect(await r.list(project) == ["live"])
        await prober.shutdown()
    }

    @Test func aFailedProbeRecordsNothingAndIsNotRetriedOnTheNextUpsert() async throws {
        let r = try Rig()
        defer { r.temp.remove() }
        let failed = try await r.addProject("failed")
        let empty = try await r.addProject("empty")
        try r.fake.enqueue(["#control-error boom"])
        try r.fake.enqueue(["#control " + FakeLine.initializeResponse(models: [], mode: "default", commands: [])])
        let prober = r.prober()
        await prober.start()
        #expect(await waitFor { await prober.finishedProbes == 2 })
        #expect(await r.list(failed) == nil)
        #expect(await r.list(empty) == nil)
        // Another upsert of a probed project starts nothing; the next new project is the only launch after.
        try await r.store.updateProject(failed.id) { $0.name = "renamed" }
        try r.fake.enqueue([Self.answer])
        let next = try await r.addProject("next")
        #expect(await waitFor { await r.list(next) == Self.commands })
        #expect(r.fake.launchPIDs().count == 3)
        #expect(await r.list(failed) == nil)
        await prober.shutdown()
    }

    @Test func theProbeRunsUnderTheAccountANewSessionThereGets() async throws {
        let r = try Rig()
        defer { r.temp.remove() }
        let project = try await r.addProject("snout")
        try r.fake.enqueue([Self.answer])
        let seen = SeenProjects()
        let prober = r.prober(overlay: { project in
            await seen.add(project.id)
            return ["CLAUDE_CONFIG_DIR": "/accounts/work"]
        })
        await prober.start()
        #expect(await waitFor { await r.list(project) == Self.commands })
        #expect(await seen.ids == [project.id])
        #expect(r.fake.launchEnvironments().first?["CLAUDE_CONFIG_DIR"] == "/accounts/work")
        await prober.shutdown()
    }

    @Test func anAccountThatCantBeUsedSkipsTheProbe() async throws {
        let r = try Rig()
        defer { r.temp.remove() }
        let project = try await r.addProject("snout")
        let prober = r.prober(overlay: { _ in nil })
        await prober.start()
        #expect(await waitFor { await prober.finishedProbes == 1 })
        #expect(r.fake.launchPIDs().isEmpty)
        #expect(await r.list(project) == nil)
        await prober.shutdown()
    }

    @Test func noBinaryLaunchesNothing() async throws {
        let r = try Rig()
        defer { r.temp.remove() }
        let project = try await r.addProject("snout")
        let prober = r.prober(binaryPath: r.temp.url.appending(path: "missing-claude").path)
        await prober.start()
        #expect(await waitFor { await prober.finishedProbes == 1 })
        #expect(r.fake.launchPIDs().isEmpty)
        #expect(await r.list(project) == nil)
        await prober.shutdown()
    }

    @Test func aProjectRemovedDuringItsProbeStaysRemoved() async throws {
        let r = try Rig()
        defer { r.temp.remove() }
        let project = try await r.addProject("snout")
        try r.fake.enqueue(["#waitfile go", Self.answer])
        let prober = r.prober()
        await prober.start()
        #expect(await waitFor { r.fake.launchPIDs().count == 1 })
        try await r.store.removeProject(project.id)
        try r.fake.touch("go")
        #expect(await waitFor { await prober.finishedProbes == 1 })
        #expect(await r.store.project(project.id) == nil)
        #expect(!FileManager.default.fileExists(atPath: r.paths.projectDirectory(project.id).path))
        await prober.shutdown()
    }

    @Test func shutdownEndsAProbeInFlightAndRecordsNothing() async throws {
        let r = try Rig()
        defer { r.temp.remove() }
        let project = try await r.addProject("snout")
        try r.fake.enqueue(["#hang"])
        let prober = r.prober()
        await prober.start()
        #expect(await waitFor { r.fake.stdinLines().count == 1 })
        await prober.shutdown()
        let pid = try #require(r.fake.launchPIDs().first)
        #expect(CatalogProbeTests.isGone(pid))
        #expect(await r.list(project) == nil)
        // Nothing starts after it.
        try await r.addProject("later")
        #expect(await staysFalse(for: .milliseconds(200)) { r.fake.launchPIDs().count > 1 })
    }

    @Test func switchedOffItNeverLaunches() async throws {
        let r = try Rig()
        defer { r.temp.remove() }
        try await r.addProject("snout")
        let prober = r.prober(enabled: false)
        await prober.start()
        try await r.addProject("later")
        #expect(await staysFalse(for: .milliseconds(200)) { !r.fake.launchPIDs().isEmpty })
        #expect(await prober.finishedProbes == 0)
        await prober.shutdown()
    }

    @Test func aProviderWithoutSlashCommandsHasNoProjectProbe() async throws {
        let codex = try #require(AgentProviders.default[.codex])
        let configuration = codex.projectProbeConfiguration(
            binary: URL(fileURLWithPath: "/bin/codex"), config: CatalogProbeTests.emptyConfig, baseEnvironment: [:], accountOverlay: [:],
            project: URL(fileURLWithPath: "/tmp"))
        #expect(configuration == nil)
        // Nor does it run one: nothing is started.
        let anything = ProcessConfiguration(executable: URL(fileURLWithPath: "/bin/codex"), arguments: [], environment: [:], currentDirectory: URL(fileURLWithPath: "/tmp"))
        #expect(await codex.probeCommands(anything, timeout: .seconds(1), registry: ProcessGroupRegistry()) == nil)
    }

    @Test func theProjectProbeRunsInTheProjectWithItsLaunchsSettingSources() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let claude = temp.url.appending(path: ".claude", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: claude, withIntermediateDirectories: true)
        try Data(#"{"hooks":{}}"#.utf8).write(to: claude.appending(path: "settings.json"))
        let binary = URL(fileURLWithPath: "/bin/claude")
        let configuration = try #require(AgentProviders.accountsProvider.projectProbeConfiguration(
            binary: binary, config: CatalogProbeTests.emptyConfig, baseEnvironment: [:], accountOverlay: [:], project: temp.url))
        #expect(configuration.currentDirectory == temp.url)
        // Unapproved project files: user settings only, as the project's agents launch.
        #expect(configuration.arguments == ClaudeLaunch.streamArguments + ["--setting-sources", "user"])
        #expect(ClaudeLaunch.settingSourcesArguments(config: CatalogProbeTests.emptyConfig, workspace: temp.url) == ["--setting-sources", "user"])
    }
}

/// The projects an overlay closure was asked about.
private actor SeenProjects {
    private(set) var ids: [ProjectID] = []
    func add(_ id: ProjectID) { ids.append(id) }
}
