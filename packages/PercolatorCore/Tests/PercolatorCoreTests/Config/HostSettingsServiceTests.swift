import Foundation
import PercolatorClient
import PercolatorProtocol
import Slots
import Synchronization
import Testing
@testable import PercolatorCore

/// What a service published, in order.
final class HostSettingsPublished: Sendable {
    private let values = Mutex<[HostSettings]>([])

    var all: [HostSettings] { values.withLock { $0 } }
    var last: HostSettings? { all.last }

    func append(_ value: HostSettings) { values.withLock { $0.append(value) } }
}

/// `host.setSetting` (#212, #307): the allowlist, validation, writes to the global and xcslot `config.json`, publishing.
@Suite(.timeLimit(.minutes(1))) final class HostSettingsServiceTests {
    let temp: TempDir
    let paths: PercolatorPaths
    let slotsConfig: URL
    let published = HostSettingsPublished()
    let service: HostSettingsService

    init() throws {
        temp = try TempDir()
        paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        try paths.createRoot()
        slotsConfig = temp.url.appending(path: "xcslot/v1/config.json")
        let slotsConfig = slotsConfig
        let published = published
        service = HostSettingsService(
            configFile: paths.configFile, loader: ConfigLoader(paths: paths),
            setPoolBudget: { try PoolConfig.setBudget(pool: $0, budget: $1, configFile: slotsConfig) },
            knownPools: { ["xcode", "vm", "sim-a"] },
            probes: HostSettingsService.Probes(appleModelAvailable: { false }, userShimsInstalled: { true }),
            publish: { published.append($0) }
        )
    }

    deinit { temp.remove() }

    private func configText() -> String? {
        try? String(contentsOf: paths.configFile, encoding: .utf8)
    }

    private func set(_ key: String, _ value: HostSettingValue) async throws(ProtocolError) {
        try await service.set(HostSettingParams(key: key, value: value))
    }

    private func expectInvalid(_ key: String, _ value: HostSettingValue, code: ProtocolError.Code = .invalidRequest) async {
        do {
            try await set(key, value)
            Issue.record("\(key) = \(value) was accepted")
        } catch {
            #expect(error.code == code, "\(key) = \(value): \(error)")
        }
    }

    // MARK: Defaults and probes

    @Test func currentResolvesDefaultsAndProbes() async {
        let settings = await service.current()
        #expect(settings.autoName == HostSettings.AutoName(enabled: true, model: ResolvedAutoName.defaultModels, instructions: nil, references: []))
        #expect(settings.xcslotShims)
        #expect(settings.userShimsInstalled == true)
        #expect(settings.appleModelAvailable == false)
    }

    // MARK: Each allowlisted key

    @Test func autoNameEnabledWritesAndPublishes() async throws {
        try await set(HostSettingKey.autoNameEnabled, .bool(false))
        #expect(ConfigLoader(paths: paths).load(repositoryRoot: nil).config.autoName.enabled == false)
        #expect(published.last?.autoName.enabled == false)
    }

    @Test func autoNameModelTakesOneOrAList() async throws {
        try await set(HostSettingKey.autoNameModel, .strings([" apple ", "haiku"]))
        #expect(published.last?.autoName.model == ["apple", "haiku"])
        #expect(configText()?.contains(#""model": ["apple", "haiku"]"#) == true)
        try await set(HostSettingKey.autoNameModel, .string("haiku"))
        #expect(published.last?.autoName.model == ["haiku"])
        try await set(HostSettingKey.autoNameModel, .strings(["sonnet"]))
        #expect(configText()?.contains(#""model": "sonnet""#) == true)
    }

    /// #457: the Agents pane sets each provider's binary path; blank or unset removes it.
    @Test func binaryPathsSetTrimAndUnset() async throws {
        try await set(HostSettingKey.binaryPath(.claude), .string("  ~/bin/claude "))
        try await set(HostSettingKey.binaryPath(.codex), .string("/opt/codex"))
        let config = ConfigLoader(paths: paths).load(repositoryRoot: nil).config
        #expect(config.claudeBinaryPath == "~/bin/claude")
        #expect(config.codexBinaryPath == "/opt/codex")
        #expect(published.last?.binaryPaths == [.claude: "~/bin/claude", .codex: "/opt/codex"])
        try await set(HostSettingKey.binaryPath(.claude), .unset)
        try await set(HostSettingKey.binaryPath(.codex), .string("  "))
        #expect(published.last?.binaryPaths == [:])
        #expect(configText()?.contains("binaryPath") == false)
    }

    @Test(arguments: ["bin/claude", "./claude", "~claude", "/a\u{7}b", "/" + String(repeating: "a", count: 1024)])
    func invalidBinaryPathsAreRejected(path: String) async {
        await expectInvalid(HostSettingKey.binaryPath(.claude), .string(path))
        #expect(configText() == nil)
    }

    @Test func binaryPathsTakeOnlyStrings() async {
        await expectInvalid(HostSettingKey.binaryPath(.codex), .bool(true))
        await expectInvalid("gh.binaryPath", .string("/x"))
    }

    @Test func autoNameInstructionsSetAndUnset() async throws {
        try await set(HostSettingKey.autoNameInstructions, .string("Short titles"))
        #expect(published.last?.autoName.instructions == "Short titles")
        try await set(HostSettingKey.autoNameInstructions, .unset)
        #expect(published.last?.autoName.instructions == nil)
        try await set(HostSettingKey.autoNameInstructions, .string("x"))
        try await set(HostSettingKey.autoNameInstructions, .string("   "))
        #expect(published.last?.autoName.instructions == nil)
        #expect(configText()?.contains("instructions") == false)
    }

    @Test func autoNameReferencesKeepLabelAndResolveOfKeptPatterns() async throws {
        let original = """
        {
          // hand-written
          "sessions": {"autoName": {"references": [{"pattern": "#(?<id>\\\\d+)", "label": "GH", "resolve": ["gh", "issue", "view", "{id}"]}]}}
        }
        """
        try original.write(to: paths.configFile, atomically: true, encoding: .utf8)
        try await set(HostSettingKey.autoNameReferences, .strings(["#(?<id>\\d+)", "(?<id>ABC-\\d+)"]))
        let references = ConfigLoader(paths: paths).load(repositoryRoot: nil).config.autoName.references
        #expect(references.map(\.pattern) == ["#(?<id>\\d+)", "(?<id>ABC-\\d+)"])
        #expect(references.first?.label == "GH")
        #expect(references.first?.resolve == ["gh", "issue", "view", "{id}"])
        #expect(references.last?.label == nil)
        #expect(published.last?.autoName.references == ["#(?<id>\\d+)", "(?<id>ABC-\\d+)"])
        #expect(configText()?.contains("// hand-written") == true)
        try await set(HostSettingKey.autoNameReferences, .strings([]))
        #expect(published.last?.autoName.references == [])
    }

    @Test func xcslotShimsChangeReachesTheNextLoad() async throws {
        try await set(HostSettingKey.xcslotShims, .bool(false))
        #expect(ConfigLoader(paths: paths).load(repositoryRoot: nil).config.xcslot.shims == false)
        #expect(published.last?.xcslotShims == false)
        try await set(HostSettingKey.xcslotShims, .bool(true))
        #expect(ConfigLoader(paths: paths).load(repositoryRoot: nil).config.xcslot.shims == true)
    }

    @Test func xcslotShimsToggleIsIdempotent() async throws {
        try await set(HostSettingKey.xcslotShims, .bool(false))
        let first = try Data(contentsOf: paths.configFile)
        let attributes = try FileManager.default.attributesOfItem(atPath: paths.configFile.path)
        try await set(HostSettingKey.xcslotShims, .bool(false))
        #expect(try Data(contentsOf: paths.configFile) == first)
        // Unchanged content is never rewritten (same inode).
        let again = try FileManager.default.attributesOfItem(atPath: paths.configFile.path)
        #expect(again[.systemFileNumber] as? Int == attributes[.systemFileNumber] as? Int)
        #expect(published.all.map(\.xcslotShims) == [false, false])
    }

    @Test func poolBudgetWritesXcslotConfig() async throws {
        try FileManager.default.createDirectory(at: slotsConfig.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"pools":{"vm":{"budget":2}}}"#.utf8).write(to: slotsConfig)
        try await set(HostSettingKey.poolBudget("xcode"), .int(6))
        #expect(PoolConfig.configuredBudget(pool: "xcode", configFile: slotsConfig) == 6)
        #expect(PoolConfig.configuredBudget(pool: "vm", configFile: slotsConfig) == 2)
        try await set(HostSettingKey.poolBudget("sim-a"), .int(1))
        #expect(PoolConfig.configuredBudget(pool: "sim-a", configFile: slotsConfig) == 1)
        #expect(published.all.count == 2)
        #expect(configText() == nil)
    }

    // MARK: Refusals

    @Test func unknownKeysAreRejectedAndNothingIsWritten() async {
        for key in ["remote.enabled", "sessions.autoName.retitleTurns", "xcslot", "", "claude.binaryPath", "xcslot.pool.xcode", "xcslot.shims.extra"] {
            await expectInvalid(key, .bool(true))
        }
        #expect(configText() == nil)
        #expect(published.all.isEmpty)
    }

    @Test func wrongValueTypesAreRejected() async {
        await expectInvalid(HostSettingKey.autoNameEnabled, .string("true"))
        await expectInvalid(HostSettingKey.autoNameEnabled, .unset)
        await expectInvalid(HostSettingKey.autoNameModel, .bool(true))
        await expectInvalid(HostSettingKey.autoNameModel, .unset)
        await expectInvalid(HostSettingKey.autoNameInstructions, .strings(["a"]))
        await expectInvalid(HostSettingKey.autoNameReferences, .string("#(?<id>\\d+)"))
        await expectInvalid(HostSettingKey.xcslotShims, .int(1))
        await expectInvalid(HostSettingKey.poolBudget("xcode"), .string("4"))
        await expectInvalid(HostSettingKey.poolBudget("xcode"), .bool(true))
        #expect(configText() == nil)
        #expect(!FileManager.default.fileExists(atPath: slotsConfig.path))
        #expect(published.all.isEmpty)
    }

    @Test func invalidValuesAreRejected() async {
        await expectInvalid(HostSettingKey.autoNameModel, .strings([]))
        await expectInvalid(HostSettingKey.autoNameModel, .string("  "))
        await expectInvalid(HostSettingKey.autoNameModel, .strings(["haiku", ""]))
        await expectInvalid(HostSettingKey.autoNameModel, .string(String(repeating: "m", count: 200)))
        await expectInvalid(HostSettingKey.autoNameModel, .string("a\u{0}b"))
        await expectInvalid(HostSettingKey.autoNameModel, .string("-haiku"))
        await expectInvalid(HostSettingKey.autoNameModel, .strings(["haiku", " --model=x"]))
        await expectInvalid(HostSettingKey.autoNameModel, .strings(Array(repeating: "haiku", count: 9)))
        await expectInvalid(HostSettingKey.autoNameInstructions, .string(String(repeating: "x", count: 5000)))
        await expectInvalid(HostSettingKey.autoNameReferences, .strings(["(unclosed"]))
        await expectInvalid(HostSettingKey.autoNameReferences, .strings(["#\\d+"]))
        await expectInvalid(HostSettingKey.autoNameReferences, .strings(Array(repeating: "(?<id>x)", count: 17)))
        #expect(configText() == nil)
        #expect(published.all.isEmpty)
    }

    @Test(arguments: [0, -3, 65, 1000, Int.max])
    func outOfRangeBudgetsAreRejected(_ budget: Int) async {
        await expectInvalid(HostSettingKey.poolBudget("xcode"), .int(budget))
        #expect(!FileManager.default.fileExists(atPath: slotsConfig.path))
    }

    @Test func invalidOrUnknownPoolsAreRejected() async {
        await expectInvalid("xcslot.pool.Xcode.budget", .int(2))
        await expectInvalid("xcslot.pool.a/b.budget", .int(2))
        await expectInvalid("xcslot.pool.nope.budget", .int(2))
        #expect(!FileManager.default.fileExists(atPath: slotsConfig.path))
        #expect(published.all.isEmpty)
    }

    @Test func corruptGlobalConfigIsRefusedAndUntouched() async throws {
        try "{ not json".write(to: paths.configFile, atomically: true, encoding: .utf8)
        await expectInvalid(HostSettingKey.xcslotShims, .bool(false), code: .configFileInvalid)
        #expect(configText() == "{ not json")
    }

    @Test func symlinkedGlobalConfigIsRefused() async throws {
        let target = temp.url.appending(path: "elsewhere.json")
        try "{}".write(to: target, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: paths.configFile, withDestinationURL: target)
        await expectInvalid(HostSettingKey.xcslotShims, .bool(false), code: .configFileInvalid)
        #expect(try String(contentsOf: target, encoding: .utf8) == "{}")
    }

    @Test func aNewGlobalConfigIsPrivateAndAnExistingOneKeepsItsMode() async throws {
        try await set(HostSettingKey.xcslotShims, .bool(false))
        let created = try FileManager.default.attributesOfItem(atPath: paths.configFile.path)[.posixPermissions] as? Int
        #expect(created == 0o600)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: paths.configFile.path)
        try await set(HostSettingKey.xcslotShims, .bool(true))
        let kept = try FileManager.default.attributesOfItem(atPath: paths.configFile.path)[.posixPermissions] as? Int
        #expect(kept == 0o644)
    }

    @Test func corruptXcslotConfigIsRefused() async throws {
        try FileManager.default.createDirectory(at: slotsConfig.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "[1]".write(to: slotsConfig, atomically: true, encoding: .utf8)
        await expectInvalid(HostSettingKey.poolBudget("xcode"), .int(3), code: .configFileInvalid)
        #expect(try String(contentsOf: slotsConfig, encoding: .utf8) == "[1]")
    }

    // MARK: Concurrency

    @Test func concurrentSetsAllLand() async throws {
        let service = service
        let writer = RemoteConfigWriter(file: paths.configFile)
        let edits: [HostSettingParams] = [
            HostSettingParams(key: HostSettingKey.autoNameEnabled, value: .bool(false)),
            HostSettingParams(key: HostSettingKey.autoNameModel, value: .strings(["apple", "haiku"])),
            HostSettingParams(key: HostSettingKey.autoNameInstructions, value: .string("Short")),
            HostSettingParams(key: HostSettingKey.autoNameReferences, value: .strings(["(?<id>ABC-\\d+)"])),
            HostSettingParams(key: HostSettingKey.xcslotShims, value: .bool(false)),
            HostSettingParams(key: HostSettingKey.poolBudget("xcode"), value: .int(5)),
            HostSettingParams(key: HostSettingKey.poolBudget("vm"), value: .int(3)),
            HostSettingParams(key: HostSettingKey.poolBudget("sim-a"), value: .int(2)),
        ]
        try await withThrowingTaskGroup(of: Void.self) { group in
            for edit in edits {
                group.addTask { try await service.set(edit) }
            }
            // `remote.configure`'s writer shares the global file: neither may lose the other's change.
            group.addTask { try writer.write(ResolvedRemote(enabled: false, bind: ["127.0.0.1"], port: 7788)) }
            try await group.waitForAll()
        }
        let config = ConfigLoader(paths: paths).load(repositoryRoot: nil).config
        #expect(config.autoName.enabled == false)
        #expect(config.autoName.models == ["apple", "haiku"])
        #expect(config.autoName.instructions == "Short")
        #expect(config.autoName.references.map(\.pattern) == ["(?<id>ABC-\\d+)"])
        #expect(config.xcslot.shims == false)
        #expect(config.remote.port == 7788)
        #expect(PoolConfig.configuredBudget(pool: "xcode", configFile: slotsConfig) == 5)
        #expect(PoolConfig.configuredBudget(pool: "vm", configFile: slotsConfig) == 3)
        #expect(PoolConfig.configuredBudget(pool: "sim-a", configFile: slotsConfig) == 2)
        // Resolves run in call order: the last one published saw every write before it.
        #expect(published.last == (await service.current()))
    }

    // MARK: Layers

    @Test func repoLayersCannotOverrideGlobalOnlyKeys() async throws {
        try await set(HostSettingKey.autoNameInstructions, .string("Global"))
        let repo = temp.url.appending(path: "repo", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        let shared = #"{"xcslot": {"shims": false}, "sessions": {"autoName": {"instructions": "Repo", "enabled": false}}}"#
        try shared.write(to: repo.appending(path: ConfigLoader.repositoryFileName), atomically: true, encoding: .utf8)
        let config = ConfigLoader(paths: paths).load(repositoryRoot: repo).config
        #expect(config.xcslot.shims == true)
        #expect(config.autoName.instructions == "Global")
        // Not global-only: a repo may still turn naming off for itself.
        #expect(config.autoName.enabled == false)
    }

    // MARK: Pure validation

    @Test func editMapsKeysToConfigPaths() throws {
        #expect(try HostSettingsService.edit(for: HostSettingParams(key: HostSettingKey.xcslotShims, value: .bool(true)))
            == .config(["xcslot", "shims"], .bool(true)))
        #expect(try HostSettingsService.edit(for: HostSettingParams(key: HostSettingKey.autoNameModel, value: .strings(["a", "b"])))
            == .config(["sessions", "autoName", "model"], .array([.string("a"), .string("b")])))
        #expect(try HostSettingsService.edit(for: HostSettingParams(key: HostSettingKey.autoNameInstructions, value: .unset))
            == .config(["sessions", "autoName", "instructions"], nil))
        #expect(try HostSettingsService.edit(for: HostSettingParams(key: "xcslot.pool.xcode.budget", value: .int(64)))
            == .poolBudget(pool: "xcode", budget: 64))
    }
}

/// The service wired into a daemon: Welcome, the request, the event, the store (#307).
@Suite(.timeLimit(.minutes(1))) struct HostSettingsDaemonTests {
    @Test func storePublishesOnlyOnChange() async throws {
        let hub = EventHub()
        let temp = try TempDir()
        defer { temp.remove() }
        let store = StateStore(paths: PercolatorPaths(root: temp.url), hub: hub)
        var events = hub.subscribe().makeAsyncIterator()
        await store.setHostSettings(HostSettingsWireSample.value)
        await store.setHostSettings(HostSettingsWireSample.value)
        var changed = HostSettingsWireSample.value
        changed.xcslotShims.toggle()
        await store.setHostSettings(changed)
        #expect(await events.next()?.event == .hostSettingsUpdated(HostSettingsWireSample.value))
        #expect(await events.next()?.event == .hostSettingsUpdated(changed))
        #expect(await store.snapshot.hostSettings == changed)
    }

    @Test func hostSettingsAreNotLocalOnly() {
        #expect(!DaemonServer.isLocalOnly(.hostSettingsUpdated(HostSettingsWireSample.value)))
    }

    @Test func welcomeCarriesSettingsAndASetReachesClients() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        try paths.createRoot()
        let xcslotHome = temp.url.appending(path: "xcslot").path
        let daemon = try await Daemon(
            paths: paths, version: "test", environment: { ["PATH": "/nonexistent", "HOME": temp.url.path, "XCSLOT_HOME": xcslotHome] },
            terminalShell: nil, registry: ProcessGroupRegistry(),
            hostSettingsProbes: HostSettingsService.Probes(appleModelAvailable: { true }, userShimsInstalled: { false })
        )
        try await daemon.start()
        let (client, welcome) = try await DaemonClient.connect(socketPath: paths.socket, clientKind: .test)
        let initial = try #require(welcome.snapshot.hostSettings)
        #expect(initial.xcslotShims)
        #expect(initial.appleModelAvailable == true)
        #expect(initial.userShimsInstalled == false)
        var events = client.events.makeAsyncIterator()
        #expect(try await client.request(.hostSetSetting(HostSettingParams(key: HostSettingKey.xcslotShims, value: .bool(false)))) == .accepted)
        var pushed: HostSettings?
        while let sequenced = await events.next() {
            if case .hostSettingsUpdated(let settings) = sequenced.event { pushed = settings; break }
        }
        #expect(pushed?.xcslotShims == false)
        #expect(try await client.request(.hostSetSetting(HostSettingParams(key: HostSettingKey.poolBudget("xcode"), value: .int(3)))) == .accepted)
        let slotsConfig = URL(fileURLWithPath: xcslotHome).appending(path: "v1/config.json")
        #expect(PoolConfig.configuredBudget(pool: "xcode", configFile: slotsConfig) == 3)
        let refused = try await client.request(.hostSetSetting(HostSettingParams(key: "remote.enabled", value: .bool(true))))
        guard case .failure(let error) = refused else { Issue.record("expected a refusal, got \(refused)"); return }
        #expect(error.code == .invalidRequest)
        await client.close()
        await daemon.stop()
    }

    /// `start` seeds the settings without an event, so the first Welcome has them and its watermark doesn't move; the
    /// first hello re-resolves the same values and publishes nothing.
    @Test func startSeedsSilently() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        try paths.createRoot()
        let daemon = try await Daemon(
            paths: paths, version: "test", environment: { ["PATH": "/nonexistent", "HOME": temp.url.path] },
            terminalShell: nil, registry: ProcessGroupRegistry(), hostSettingsProbes: .none
        )
        var events = daemon.hub.subscribe().makeAsyncIterator()
        try await daemon.start()
        let (client, welcome) = try await DaemonClient.connect(socketPath: paths.socket, clientKind: .test)
        #expect(welcome.snapshot.hostSettings?.xcslotShims == true)
        let sentinel = daemon.hub.publish(.slashCommandsUpdated(provider: .claude, names: ["host-settings-sentinel"]))
        while let sequenced = await events.next(), sequenced.seq != sentinel.seq {
            if case .hostSettingsUpdated = sequenced.event { Issue.record("unexpected host.settings at seq \(sequenced.seq)") }
        }
        await client.close()
        await daemon.stop()
    }

    /// Every non-tool hello re-resolves: a probe that flipped and a hand edit of `config.json` since the last hello reach
    /// the next Welcome and are pushed (`host.settings`) to clients already connected.
    @Test func aHelloPicksUpProbeAndHandEditChanges() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        try paths.createRoot()
        let appleModel = Mutex(false)
        let daemon = try await Daemon(
            paths: paths, version: "test", environment: { ["PATH": "/nonexistent", "HOME": temp.url.path] },
            terminalShell: nil, registry: ProcessGroupRegistry(),
            hostSettingsProbes: HostSettingsService.Probes(appleModelAvailable: { appleModel.withLock { $0 } }, userShimsInstalled: { nil })
        )
        try await daemon.start()
        let (first, welcome) = try await DaemonClient.connect(socketPath: paths.socket, clientKind: .test)
        #expect(welcome.snapshot.hostSettings?.appleModelAvailable == false)
        #expect(welcome.snapshot.hostSettings?.xcslotShims == true)
        var events = first.events.makeAsyncIterator()
        appleModel.withLock { $0 = true }
        try #"{"xcslot": {"shims": false}}"#.write(to: paths.configFile, atomically: true, encoding: .utf8)
        let (second, nextWelcome) = try await DaemonClient.connect(socketPath: paths.socket, clientKind: .test)
        let next = try #require(nextWelcome.snapshot.hostSettings)
        #expect(next.appleModelAvailable == true)
        #expect(next.xcslotShims == false)
        var pushed: HostSettings?
        while let sequenced = await events.next() {
            if case .hostSettingsUpdated(let settings) = sequenced.event { pushed = settings; break }
        }
        #expect(pushed == next)
        await second.close()
        await first.close()
        await daemon.stop()
    }

    @Test func aHandlerWithoutTheServiceRefuses() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let handler = RequestHandler(manager: f.manager, store: f.store, agents: f.agents, terminals: f.terminals, hostID: ManagerFixture.host, gate: .test)
        let response = await handler.handle(.hostSetSetting(HostSettingParams(key: HostSettingKey.xcslotShims, value: .bool(false))))
        guard case .failure(let error) = response else { Issue.record("expected a refusal"); return }
        #expect(error.code == .invalidRequest)
    }
}

/// A fully populated `HostSettings` for Core tests.
enum HostSettingsWireSample {
    static let value = HostSettings(
        autoName: HostSettings.AutoName(enabled: false, model: ["apple"], instructions: "x", references: ["(?<id>\\d+)"]),
        xcslotShims: true, userShimsInstalled: false, appleModelAvailable: true
    )
}
