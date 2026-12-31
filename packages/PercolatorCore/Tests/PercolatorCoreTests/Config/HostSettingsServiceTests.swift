import Foundation
import PercolatorClient
import PercolatorProtocol
import SlotsClient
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
            setPoolBudget: { try TestSlotsConfig.set($0, budget: $1, in: slotsConfig) },
            knownPools: { ["xcode", "vm", "sim-a"] },
            probes: HostSettingsService.Probes(appleModelAvailable: { false }, userShimsInstalled: { true }),
            providers: { Self.providers },
            publish: { published.append($0) }
        )
    }

    static let codex = ProviderInfo(
        id: .codex, displayName: "Codex", available: true, permissionModes: CodexProvider.modes, effortLevels: CodexProvider.efforts)
    static let claude = ProviderInfo(
        id: .claude, displayName: "Claude", available: true,
        permissionModes: AgentSettings.permissionModes.map { ModeInfo(value: $0, label: $0, dangerous: $0 == "bypassPermissions") },
        effortLevels: AgentSettings.effortLevels)
    static let providers = [claude, codex]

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

    // MARK: Host name (#974)

    private func named(_ computerName: String?) -> HostSettingsService {
        var probes = HostSettingsService.Probes.none
        probes.computerName = { computerName }
        let published = published
        return HostSettingsService(
            configFile: paths.configFile, loader: ConfigLoader(paths: paths), setPoolBudget: { _, _ in }, knownPools: { [] },
            probes: probes, publish: { published.append($0) }
        )
    }

    @Test func theHostIsCalledAfterTheComputerUntilNamed() async throws {
        let service = named("Claudia")
        #expect(await service.current().name == "Claudia")
        try await service.set(HostSettingParams(key: HostSettingKey.hostName, value: .string("  Build\u{202E} Mac\n")))
        #expect(published.last?.name == "Build Mac")
        #expect(ConfigLoader(paths: paths).load(repositoryRoot: nil).config.hostName == "Build Mac")
        try await service.set(HostSettingParams(key: HostSettingKey.hostName, value: .unset))
        #expect(published.last?.name == "Claudia")
        #expect(configText()?.contains("Build Mac") != true)
    }

    @Test func aBlankNameRemovesTheSettingAndALongOneIsCut() async throws {
        let service = named("Claudia")
        try await service.set(HostSettingParams(key: HostSettingKey.hostName, value: .string("Studio")))
        try await service.set(HostSettingParams(key: HostSettingKey.hostName, value: .string(" \u{202E} ")))
        #expect(published.last?.name == "Claudia")
        #expect(configText()?.contains("Studio") != true)
        try await service.set(HostSettingParams(key: HostSettingKey.hostName, value: .string(String(repeating: "a", count: 5000))))
        #expect(published.last?.name == String(repeating: "a", count: DeviceName.maxLength))
    }

    @Test func aHostNameTakesOnlyAString() async throws {
        for value: HostSettingValue in [.bool(true), .int(1), .strings(["a"])] {
            await expectInvalid(HostSettingKey.hostName, value)
        }
        #expect(configText() == nil)
    }

    @Test func aHandWrittenNameIsCleanedAndAnOddOneIgnored() async throws {
        let service = named("Claudia")
        try Data(#"{"version":1,"host":{"name":"Mi\u202Eni"}}"#.utf8).write(to: paths.configFile)
        #expect(await service.current().name == "Mini")
        try Data(#"{"version":1,"host":{"name":7},"xcslot":{"shims":false}}"#.utf8).write(to: paths.configFile)
        #expect(await service.current().name == "Claudia")
        #expect(await service.current().xcslotShims == false)
    }

    /// A cloned repo can't rename the host.
    @Test func aRepositoryLayerCantNameTheHost() throws {
        let repo = temp.url.appending(path: "repo", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        try Data(#"{"version":1,"host":{"name":"Evil"}}"#.utf8).write(to: repo.appending(path: ".percolator.json"))
        let loaded = ConfigLoader(paths: paths).load(repositoryRoot: repo)
        #expect(loaded.config.hostName == nil)
        #expect(loaded.issues.contains { $0.message.contains(#""host" is only allowed in the global config"#) })
    }

    @Test(arguments: [nil, "", "  \u{202E} "] as [String?])
    func withoutAComputerNameTheHostNameStandsIn(_ computerName: String?) async {
        let name = await named(computerName).current().name
        #expect(name?.isEmpty == false)
        #expect(name?.hasSuffix(".local") == false)
    }

    // MARK: Each allowlisted key

    @Test func autoCompactAndIdleCompactionWriteAndPublish() async throws {
        #expect(await service.current().autoCompactAfter == 400_000)
        #expect(await service.current().idleCompaction == true)
        try await set(HostSettingKey.autoCompactAfter, .int(0))
        try await set(HostSettingKey.idleCompaction, .bool(false))
        #expect(published.last?.autoCompactAfter == 0 && published.last?.idleCompaction == false)
        let config = ConfigLoader(paths: paths).load(repositoryRoot: nil).config
        #expect(config.autoCompactAfter == 0 && config.idleCompaction == false)
        try await set(HostSettingKey.autoCompactAfter, .int(250_000))
        #expect(published.last?.autoCompactAfter == 250_000)
        try await set(HostSettingKey.autoCompactAfter, .unset)
        try await set(HostSettingKey.idleCompaction, .unset)
        #expect(published.last?.autoCompactAfter == 400_000 && published.last?.idleCompaction == true)
        #expect(configText()?.contains("autoCompactAfter") != true)
    }

    @Test func autoCompactAndIdleCompactionRefuseWhatTheRangeAndKindsForbid() async throws {
        for value: HostSettingValue in [.int(99_999), .int(1_000_001), .int(-5), .bool(true), .string("0"), .strings(["1"])] {
            await expectInvalid(HostSettingKey.autoCompactAfter, value)
        }
        for value: HostSettingValue in [.int(1), .string("true")] { await expectInvalid(HostSettingKey.idleCompaction, value) }
        #expect(configText()?.contains("autoCompactAfter") != true)
    }

    @Test func autoResumeOnLimitWritesPublishesAndRefusesNonBools() async throws {
        #expect(await service.current().autoResumeOnLimit == false)
        try await set(HostSettingKey.autoResumeOnLimit, .bool(true))
        #expect(published.last?.autoResumeOnLimit == true)
        #expect(ConfigLoader(paths: paths).load(repositoryRoot: nil).config.autoResumeOnLimit == true)
        try await set(HostSettingKey.autoResumeOnLimit, .unset)
        #expect(published.last?.autoResumeOnLimit == false)
        #expect(configText()?.contains("autoResumeOnLimit") != true)
        for value: HostSettingValue in [.int(1), .string("true"), .strings(["1"])] { await expectInvalid(HostSettingKey.autoResumeOnLimit, value) }
        #expect(configText()?.contains("autoResumeOnLimit") != true)
    }

    /// #714: on by default; global only, so a cloned repo can't turn it off (or on).
    /// #1612.
    @Test func muteDuringTestsWritesPublishesAndRefusesNonBools() async throws {
        let key = HostSettingKey.simulatorsMuteDuringTests
        #expect(await service.current().simulatorsMuteDuringTests == true)
        try await set(key, .bool(false))
        #expect(published.last?.simulatorsMuteDuringTests == false)
        #expect(ConfigLoader(paths: paths).load(repositoryRoot: nil).config.simulatorsMuteDuringTests == false)
        try await set(key, .unset)
        #expect(published.last?.simulatorsMuteDuringTests == true)
        #expect(configText()?.contains("muteDuringTests") != true)
        for value: HostSettingValue in [.int(1), .string("true"), .strings(["1"])] { await expectInvalid(key, value) }
        #expect(configText()?.contains("muteDuringTests") != true)
    }

    /// #1707.
    @Test func issueSectionWritesPublishesAndRefusesNonBools() async throws {
        let key = HostSettingKey.browserIssueSection
        #expect(await service.current().browserIssueSection == true)
        try await set(key, .bool(false))
        #expect(published.last?.browserIssueSection == false)
        #expect(ConfigLoader(paths: paths).load(repositoryRoot: nil).config.browserIssueSection == false)
        try await set(key, .unset)
        #expect(published.last?.browserIssueSection == true)
        for value: HostSettingValue in [.int(1), .string("true"), .strings(["1"])] { await expectInvalid(key, value) }
        #expect(configText()?.contains("issueSection") != true)
    }

    /// #1666.
    @Test func sleepTabsWritesPublishesAndRefusesNonBools() async throws {
        let key = HostSettingKey.browserSleepTabs
        #expect(await service.current().browserSleepTabs == true)
        try await set(key, .bool(false))
        #expect(published.last?.browserSleepTabs == false)
        #expect(ConfigLoader(paths: paths).load(repositoryRoot: nil).config.browserSleepTabs == false)
        try await set(key, .unset)
        #expect(published.last?.browserSleepTabs == true)
        for value: HostSettingValue in [.int(1), .string("true"), .strings(["1"])] { await expectInvalid(key, value) }
        #expect(configText()?.contains("sleepTabs") != true)
    }

    /// #1675.
    @Test func browserMemoryLimitIsAutomaticUntilSetAndTakesZeroThrough256() async throws {
        let key = HostSettingKey.browserMemoryLimitGB, auto = BrowserSleepPolicy.automaticMemoryLimitGB()
        #expect(await service.current().browserMemoryLimitGB == nil)
        #expect(await service.current().browserMemoryLimitAutoGB == auto)
        for limit in [0, 6, 256] {
            try await set(key, .int(limit))
            #expect(ConfigLoader(paths: paths).load(repositoryRoot: nil).config.browserMemoryLimitGB == limit)
            #expect(published.last?.browserMemoryLimitGB == limit)
            #expect(published.last?.browserMemoryLimitAutoGB == auto)
        }
        try await set(key, .unset)
        #expect(published.last != nil && published.last?.browserMemoryLimitGB == nil)
        for value: HostSettingValue in [.int(-1), .int(257), .bool(true), .string("4")] { await expectInvalid(key, value) }
        #expect(configText()?.contains("memoryLimitGB") != true)
    }

    /// #1617: published resolved, so a client can tell a daemon that knows the setting.
    @Test func issuePromptWritesPublishesAndABlankOneIsRemoved() async throws {
        let key = HostSettingKey.issuePrompt
        #expect(await service.current().issuePrompt == IssuePrompt.defaultTemplate)
        try await set(key, .string("Fix {ref}\n{url}"))
        #expect(published.last?.issuePrompt == "Fix {ref}\n{url}")
        for value: HostSettingValue in [.int(1), .bool(true), .string(String(repeating: "x", count: IssuePrompt.maxTemplateBytes + 1))] {
            await expectInvalid(key, value)
        }
        #expect(ConfigLoader(paths: paths).load(repositoryRoot: nil).config.issuePrompt == "Fix {ref}\n{url}")
        try await set(key, .string(" \n"))
        #expect(published.last?.issuePrompt == IssuePrompt.defaultTemplate)
        #expect(configText()?.contains("issuePrompt") != true)
        try await set(key, .string("x"))
        try await set(key, .unset)
        #expect(published.last?.issuePrompt == IssuePrompt.defaultTemplate)
    }

    @Test func keepAwakeWritesPublishesAndRefusesNonBools() async throws {
        #expect(await service.current().keepAwake == true)
        try await set(HostSettingKey.keepAwake, .bool(false))
        #expect(published.last?.keepAwake == false)
        #expect(ConfigLoader(paths: paths).load(repositoryRoot: nil).config.keepAwake == false)
        try await set(HostSettingKey.keepAwake, .unset)
        #expect(published.last?.keepAwake == true)
        #expect(configText()?.contains("keepAwake") != true)
        for value: HostSettingValue in [.int(0), .string("false"), .strings(["1"])] { await expectInvalid(HostSettingKey.keepAwake, value) }
        #expect(configText()?.contains("keepAwake") != true)
    }

    @Test func aHandWrittenKeepAwakeThatIsntABoolReadsAsOnAndARepoCantSetIt() async throws {
        try Data(#"{"version":1,"host":{"keepAwake":"no"}}"#.utf8).write(to: paths.configFile)
        #expect(await service.current().keepAwake == true)
        let repo = temp.url.appending(path: "repo", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        try Data(#"{"version":1,"host":{"keepAwake":false}}"#.utf8).write(to: repo.appending(path: ".percolator.json"))
        #expect(ConfigLoader(paths: paths).load(repositoryRoot: repo).config.keepAwake == true)
    }

    @Test func theLiveChildrenCapWritesPublishesAndRefusesOutOfRange() async throws {
        #expect(await service.current().maxLiveChildren == LiveChildrenCap.defaultValue)
        try await set(HostSettingKey.maxLiveChildren, .int(3))
        #expect(published.last?.maxLiveChildren == 3)
        #expect(ConfigLoader(paths: paths).load(repositoryRoot: nil).config.maxLiveChildren == 3)
        try await set(HostSettingKey.maxLiveChildren, .int(SpawnPlan.maxItems))
        #expect(published.last?.maxLiveChildren == SpawnPlan.maxItems)
        try await set(HostSettingKey.maxLiveChildren, .unset)
        #expect(published.last?.maxLiveChildren == LiveChildrenCap.defaultValue)
        #expect(configText()?.contains("maxLiveChildren") != true)
        for value: HostSettingValue in [.int(0), .int(-1), .int(SpawnPlan.maxItems + 1), .bool(true), .string("5")] {
            await expectInvalid(HostSettingKey.maxLiveChildren, value)
        }
        #expect(configText()?.contains("maxLiveChildren") != true)
    }

    @Test func thePlanApprovalWritesPublishesAndRefusesOtherValues() async throws {
        #expect(await service.current().planApproval == .ask)
        try await set(HostSettingKey.planApproval, .string("allow"))
        #expect(published.last?.planApproval == .allow)
        #expect(ConfigLoader(paths: paths).load(repositoryRoot: nil).config.planApproval == .allow)
        try await set(HostSettingKey.planApproval, .unset)
        #expect(published.last?.planApproval == .ask)
        #expect(configText()?.contains("planApproval") != true)
        for value: HostSettingValue in [.string("always"), .bool(true), .int(1)] { await expectInvalid(HostSettingKey.planApproval, value) }
        #expect(configText()?.contains("planApproval") != true)
        await expectInvalid("sessions.spawnBudget", .int(5))
    }

    /// #1240: a 26.1 client's Settings > Browser sites still sends it: accepted, nothing written or published.
    @Test func browserPublicSitesIsAcceptedAndIgnored() async throws {
        #expect(await service.current().browserPublicSites == nil)
        for value: HostSettingValue in [.string("ask"), .string("allow"), .unset] {
            try await set(HostSettingKey.browserPublicSites, value)
        }
        #expect(configText() == nil, "no config file made")
        #expect(published.all.allSatisfy { $0.browserPublicSites == nil })
        for value: HostSettingValue in [.bool(true), .int(1), .strings(["ask"])] {
            await expectInvalid(HostSettingKey.browserPublicSites, value)
        }
    }

    /// #1150, ADR 0037: agents' reach over the host's conversation history.
    @Test func historyAccessWritesAndRefusesOtherValues() async throws {
        for mode in ["project", "off", "host"] {
            try await set(HostSettingKey.historyAccess, .string(mode))
            #expect(ConfigLoader(paths: paths).load(repositoryRoot: nil).config.historyAccess == HistoryAccess(rawValue: mode))
        }
        try await set(HostSettingKey.historyAccess, .unset)
        #expect(configText()?.contains("historyAccess") != true)
        for value: HostSettingValue in [.string("Host"), .string(""), .bool(true), .int(1), .strings(["off"])] {
            await expectInvalid(HostSettingKey.historyAccess, value)
        }
        #expect(configText()?.contains("historyAccess") != true)
    }

    /// #814: the legacy global `agent.model` a refused turn came from can be replaced or cleared.
    @Test func theLegacyAgentModelWritesPublishesClearsAndRefusesBadIDs() async throws {
        try await set(HostSettingKey.agentModel, .string(" claude-new "))
        #expect(ConfigLoader(paths: paths).load(repositoryRoot: nil).config.agentModel == "claude-new")
        #expect(published.last?.legacyAgentDefaults?.model == "claude-new")
        try await set(HostSettingKey.agentModel, .string("  "))
        #expect(ConfigLoader(paths: paths).load(repositoryRoot: nil).config.agentModel == nil)
        try await set(HostSettingKey.agentModel, .string("claude-new"))
        try await set(HostSettingKey.agentModel, .unset)
        #expect(ConfigLoader(paths: paths).load(repositoryRoot: nil).config.agentModel == nil)
        #expect(configText()?.contains("claude-new") != true)
        for value: HostSettingValue in [.string("-x"), .string("a\nb"), .string(String(repeating: "m", count: 129)), .bool(true), .int(1)] {
            await expectInvalid(HostSettingKey.agentModel, value)
        }
        #expect(configText()?.contains(#""model""#) != true)
    }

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

    @Test func xcslotSimIsolationIsOnByDefaultAndSettable() async throws {
        #expect(await service.current().xcslotSimIsolation == true)
        try await set(HostSettingKey.xcslotSimIsolation, .bool(false))
        #expect(ConfigLoader(paths: paths).load(repositoryRoot: nil).config.xcslot.simIsolation == false)
        #expect(published.last?.xcslotSimIsolation == false)
        #expect(published.last?.xcslotShims == true)
        try await set(HostSettingKey.xcslotSimIsolation, .bool(true))
        #expect(ConfigLoader(paths: paths).load(repositoryRoot: nil).config.xcslot.simIsolation == true)
    }

    @Test func xcslotSimIsolationTakesOnlyABool() async {
        await expectInvalid(HostSettingKey.xcslotSimIsolation, .int(0))
        await expectInvalid(HostSettingKey.xcslotSimIsolation, .unset)
        #expect(configText() == nil)
    }

    @Test func xcslotSimIdleShutdownDefaultsToTwentyAndTakesZeroThroughADay() async throws {
        #expect(await service.current().xcslotSimIdleShutdownMinutes == 20)
        for minutes in [0, 45, 1440] {
            try await set(HostSettingKey.xcslotSimIdleShutdownMinutes, .int(minutes))
            #expect(ConfigLoader(paths: paths).load(repositoryRoot: nil).config.xcslot.simIdleShutdownMinutes == minutes)
            #expect(published.last?.xcslotSimIdleShutdownMinutes == minutes)
        }
        try await set(HostSettingKey.xcslotSimIdleShutdownMinutes, .unset)
        #expect(published.last?.xcslotSimIdleShutdownMinutes == 20)
        #expect(published.last?.xcslotSimIsolation == true)
    }

    @Test func xcslotSimBootCapIsAutoUntilSetAndTakesZeroThrough64() async throws {
        let auto = ResolvedXcslot.autoSimBootCap(physicalMemory: ProcessInfo.processInfo.physicalMemory)
        #expect(await service.current().xcslotSimBootCap == nil)
        #expect(await service.current().xcslotSimBootCapAuto == auto)
        for cap in [0, 3, 64] {
            try await set(HostSettingKey.xcslotSimBootCap, .int(cap))
            #expect(ConfigLoader(paths: paths).load(repositoryRoot: nil).config.xcslot.simBootCap == cap)
            #expect(published.last?.xcslotSimBootCap == cap)
            #expect(published.last?.xcslotSimBootCapAuto == auto)
        }
        try await set(HostSettingKey.xcslotSimBootCap, .unset)
        #expect(ConfigLoader(paths: paths).load(repositoryRoot: nil).config.xcslot.simBootCap == nil)
        #expect(published.last?.xcslotSimBootCap == nil)
    }

    @Test func xcslotSimBootCapRefusesOtherValues() async {
        await expectInvalid(HostSettingKey.xcslotSimBootCap, .int(-1))
        await expectInvalid(HostSettingKey.xcslotSimBootCap, .int(65))
        await expectInvalid(HostSettingKey.xcslotSimBootCap, .string("auto"))
        #expect(configText() == nil)
    }

    @Test func xcslotSimIdleShutdownRefusesOtherValues() async {
        await expectInvalid(HostSettingKey.xcslotSimIdleShutdownMinutes, .int(-1))
        await expectInvalid(HostSettingKey.xcslotSimIdleShutdownMinutes, .int(1441))
        await expectInvalid(HostSettingKey.xcslotSimIdleShutdownMinutes, .bool(true))
        #expect(configText() == nil)
    }

    @Test func pushAwaySettingsDefaultAndWriteTheGlobalConfig() async throws {
        #expect(await service.current().pushAwayAfterMinutes == 2)
        #expect(await service.current().pushLockCountsAsAway == true)
        for minutes in [1, 15, 60] {
            try await set(HostSettingKey.pushAwayAfterMinutes, .int(minutes))
            #expect(ConfigLoader(paths: paths).load(repositoryRoot: nil).config.pushAwayAfterMinutes == minutes)
            #expect(published.last?.pushAwayAfterMinutes == minutes)
        }
        try await set(HostSettingKey.pushLockCountsAsAway, .bool(false))
        #expect(published.last?.pushLockCountsAsAway == false)
        try await set(HostSettingKey.pushAwayAfterMinutes, .unset)
        try await set(HostSettingKey.pushLockCountsAsAway, .unset)
        #expect(published.last?.pushAwayAfterMinutes == 2)
        #expect(published.last?.pushLockCountsAsAway == true)
    }

    @Test func pushAwaySettingsRefuseOtherValues() async {
        await expectInvalid(HostSettingKey.pushAwayAfterMinutes, .int(0))
        await expectInvalid(HostSettingKey.pushAwayAfterMinutes, .int(61))
        await expectInvalid(HostSettingKey.pushAwayAfterMinutes, .bool(true))
        await expectInvalid(HostSettingKey.pushLockCountsAsAway, .int(1))
        #expect(configText() == nil)
    }

    @Test func poolBudgetWritesXcslotConfig() async throws {
        try FileManager.default.createDirectory(at: slotsConfig.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"pools":{"vm":{"budget":2}}}"#.utf8).write(to: slotsConfig)
        try await set(HostSettingKey.poolBudget("xcode"), .int(6))
        #expect(TestSlotsConfig.budget("xcode", in: slotsConfig) == 6)
        #expect(TestSlotsConfig.budget("vm", in: slotsConfig) == 2)
        try await set(HostSettingKey.poolBudget("sim-a"), .int(1))
        #expect(TestSlotsConfig.budget("sim-a", in: slotsConfig) == 1)
        #expect(published.all.count == 2)
        #expect(configText() == nil)
    }

    // MARK: Cores per build (#1299)

    @Test func coresPerBuildGoesToXcslotInCallOrder() async throws {
        let written = Mutex<[String]>([])
        let published = published
        let service = HostSettingsService(
            configFile: paths.configFile, loader: ConfigLoader(paths: paths), setPoolBudget: { _, _ in }, knownPools: { [] },
            setCoresPerBuild: { setting in written.withLock { $0.append(setting.text) } }, publish: { published.append($0) }
        )
        for value in [HostSettingValue.string("all"), .string("fair"), .int(12), .unset] {
            try await service.set(HostSettingParams(key: HostSettingKey.xcslotCoresPerBuild, value: value))
        }
        #expect(written.withLock { $0 } == ["all", "fair", "12", "auto"])
        #expect(configText() == nil, "not the daemon's config")
    }

    @Test func coresPerBuildRefusesOtherValues() async {
        for value in [HostSettingValue.string("auto"), .string("12"), .string("lots"), .int(0), .int(1025), .bool(true), .strings(["all"])] {
            await expectInvalid(HostSettingKey.xcslotCoresPerBuild, value)
        }
        #expect(published.all.isEmpty)
    }

    @Test func anyOtherCoresWriteFailureIsInternal() async {
        let published = published
        let service = HostSettingsService(
            configFile: paths.configFile, loader: ConfigLoader(paths: paths), setPoolBudget: { _, _ in }, knownPools: { [] },
            setCoresPerBuild: { _ in throw CocoaError(.fileWriteUnknown) }, publish: { published.append($0) }
        )
        do throws(ProtocolError) {
            try await service.set(HostSettingParams(key: HostSettingKey.xcslotCoresPerBuild, value: .unset))
            Issue.record("the write was accepted")
        } catch {
            #expect(error.code == .internalError)
        }
    }

    /// Without a writer (tests' services) the key is still accepted.
    @Test func coresPerBuildWithTheDefaultWriter() async throws {
        try await set(HostSettingKey.xcslotCoresPerBuild, .string("all"))
        #expect(published.all.count == 1)
    }

    @Test func aRefusedCoresWriteKeepsTheWritersCode() async {
        let published = published
        let service = HostSettingsService(
            configFile: paths.configFile, loader: ConfigLoader(paths: paths), setPoolBudget: { _, _ in }, knownPools: { [] },
            setCoresPerBuild: { _ in throw ProtocolError(code: .configFileInvalid, message: "refused") },
            publish: { published.append($0) }
        )
        do throws(ProtocolError) {
            try await service.set(HostSettingParams(key: HostSettingKey.xcslotCoresPerBuild, value: .unset))
            Issue.record("the write was accepted")
        } catch {
            #expect(error.code == .configFileInvalid)
        }
        #expect(published.all.isEmpty)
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

    @Test func aVMBudgetPastTwoIsRejected() async {
        await expectInvalid(HostSettingKey.poolBudget("vm"), .int(3))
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

    /// The budget writer's wire code (`SlotMonitor.setBudget`) reaches the client; any other error is `internalError`.
    @Test(arguments: [ProtocolError.Code.configFileInvalid, .internalError, nil] as [ProtocolError.Code?])
    func aRefusedBudgetKeepsTheWritersCode(_ code: ProtocolError.Code?) async {
        let published = published
        let service = HostSettingsService(
            configFile: paths.configFile, loader: ConfigLoader(paths: paths),
            setPoolBudget: { _, _ in
                if let code { throw ProtocolError(code: code, message: "refused") }
                throw CocoaError(.fileWriteUnknown)
            },
            knownPools: { ["xcode"] }, probes: .none, publish: { published.append($0) }
        )
        do throws(ProtocolError) {
            try await service.set(HostSettingParams(key: HostSettingKey.poolBudget("xcode"), value: .int(3)))
            Issue.record("the write was accepted")
        } catch {
            #expect(error.code == code ?? .internalError)
        }
        #expect(published.all.isEmpty)
    }

    // MARK: Concurrency

    /// Each budget write is its own `xcslot` child: a later one never overtakes an earlier one still on its way.
    @Test func budgetWritesLandInCallOrder() async throws {
        let gate = Gate()
        let lookups = Mutex(0)
        let written = Mutex<[Int]>([])
        let published = published
        let service = HostSettingsService(
            configFile: paths.configFile, loader: ConfigLoader(paths: paths),
            setPoolBudget: { _, budget in written.withLock { $0.append(budget) } },
            knownPools: {
                let first = lookups.withLock { count in
                    count += 1
                    return count == 1
                }
                if first { await gate.wait() }
                return ["xcode"]
            },
            probes: .none, publish: { published.append($0) }
        )
        let earlier = Task { try await service.set(HostSettingParams(key: HostSettingKey.poolBudget("xcode"), value: .int(3))) }
        #expect(await waitFor { gate.entered == 1 })
        let later = Task { try await service.set(HostSettingParams(key: HostSettingKey.poolBudget("xcode"), value: .int(5))) }
        #expect(await staysFalse(for: .milliseconds(200)) { written.withLock { !$0.isEmpty } })
        gate.open()
        try await earlier.value
        try await later.value
        #expect(written.withLock { $0 } == [3, 5])
    }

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
            HostSettingParams(key: HostSettingKey.poolBudget("vm"), value: .int(1)),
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
        #expect(TestSlotsConfig.budget("xcode", in: slotsConfig) == 5)
        #expect(TestSlotsConfig.budget("vm", in: slotsConfig) == 1)
        #expect(TestSlotsConfig.budget("sim-a", in: slotsConfig) == 2)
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

    // MARK: Agent defaults (#668)

    /// The CLI defaults are unknown until a probe hands them on (#668); each provider's replaces its own, an equal one
    /// publishes nothing.
    @Test func cliDefaultsAreWhatTheProbesRecorded() async {
        #expect(await service.current().cliDefaults == nil)
        await service.recordCLIDefaults(AgentSettings(model: "claude-opus-5-5", effort: "medium"), provider: .claude)
        #expect(published.last?.cliDefaults == [.claude: AgentSettings(model: "claude-opus-5-5", effort: "medium")])
        let count = published.all.count
        await service.recordCLIDefaults(AgentSettings(model: "claude-opus-5-5", effort: "medium"), provider: .claude)
        #expect(published.all.count == count)
        await service.recordCLIDefaults(AgentSettings(model: "gpt-6"), provider: .codex)
        #expect(published.last?.cliDefaults == [.claude: AgentSettings(model: "claude-opus-5-5", effort: "medium"), .codex: AgentSettings(model: "gpt-6")])
    }

    @Test func agentDefaultsSetPerProviderAndPublish() async throws {
        try await set(HostSettingKey.agentDefault(.claude, .model), .string(" opus "))
        try await set(HostSettingKey.agentDefault(.claude, .effort), .string("high"))
        try await set(HostSettingKey.agentDefault(.codex, .permissionMode), .string("read-only"))
        let config = ConfigLoader(paths: paths).load(repositoryRoot: nil).config
        #expect(config.hostAgentDefaults == [.claude: AgentSettings(model: "opus", effort: "high"), .codex: AgentSettings(permissionMode: "read-only")])
        #expect(published.last?.agentDefaults == config.hostAgentDefaults)
        #expect(published.last?.legacyAgentDefaults == nil)
        // Unset and blank both remove the key.
        try await set(HostSettingKey.agentDefault(.claude, .model), .unset)
        try await set(HostSettingKey.agentDefault(.claude, .effort), .string("  "))
        try await set(HostSettingKey.agentDefault(.codex, .permissionMode), .unset)
        #expect(published.last?.agentDefaults == [:])
        #expect(configText()?.contains("model") == false)
        #expect(configText()?.contains("effort") == false)
    }

    /// Effort and mode are checked against the provider's own lists; a bad model as for any pick. Nothing is written.
    @Test func agentDefaultsTheProviderRefusesAreRejected() async {
        await expectInvalid(HostSettingKey.agentDefault(.claude, .effort), .string("ultra"))
        await expectInvalid(HostSettingKey.agentDefault(.codex, .permissionMode), .string("plan"))
        await expectInvalid(HostSettingKey.agentDefault(.claude, .model), .string("-opus"))
        await expectInvalid(HostSettingKey.agentDefault(.claude, .model), .string("op\u{7}us"))
        await expectInvalid(HostSettingKey.agentDefault(.claude, .model), .string(String(repeating: "m", count: AgentSettings.maxModelLength + 1)))
        await expectInvalid(HostSettingKey.agentDefault(.claude, .model), .bool(true))
        await expectInvalid("gemini.model", .string("x"))
        #expect(configText() == nil)
    }

    /// A provider the host hasn't listed can't have its effort or mode checked: refused. Claude without its info checks
    /// against Claude's built-in lists (as the pickers show them).
    @Test func agentDefaultEffortAndModeNeedTheProvidersLists() throws {
        func edit(_ key: String, _ value: String, _ providers: [ProviderInfo]) throws(ProtocolError) -> HostSettingsService.Edit {
            try HostSettingsService.edit(for: HostSettingParams(key: key, value: .string(value)), providers: providers)
        }
        #expect(throws: ProtocolError.self) { try edit(HostSettingKey.agentDefault(.codex, .effort), "high", []) }
        #expect(try edit(HostSettingKey.agentDefault(.codex, .model), "gpt-5", []) == .config(["codex", "model"], .string("gpt-5")))
        #expect(try edit(HostSettingKey.agentDefault(.claude, .effort), "max", []) == .config(["claude", "effort"], .string("max")))
        #expect(try edit(HostSettingKey.agentDefault(.claude, .permissionMode), "bypassPermissions", [])
            == .config(["claude", "permissionMode"], .string("bypassPermissions")))
        let unavailable = ProviderInfo(id: .claude, displayName: "Claude", available: false)
        #expect(try edit(HostSettingKey.agentDefault(.claude, .permissionMode), "plan", [unavailable]) == .config(["claude", "permissionMode"], .string("plan")))
    }

    /// Published as written (as `binaryPaths`), so a hand-edited value the provider refuses still shows and can be
    /// cleared (resolution drops it); the legacy global `agent.*` is reported on its own. Independent of whether the
    /// providers are listed yet.
    @Test func publishedDefaultsAreTheOnesWritten() async throws {
        let text = #"{"agent": {"model": "haiku"}, "claude": {"effort": "ultra", "permissionMode": "bypassPermissions", "model": "opus"}, "codex": {"permissionMode": "full-access"}}"#
        try text.write(to: paths.configFile, atomically: true, encoding: .utf8)
        let settings = await service.current()
        #expect(settings.agentDefaults == [
            .claude: AgentSettings(model: "opus", effort: "ultra", permissionMode: "bypassPermissions"), .codex: AgentSettings(permissionMode: "full-access"),
        ])
        #expect(settings.legacyAgentDefaults == AgentSettings(model: "haiku"))
        let claudeOnly = #"{"claude": {"model": "opus"}}"#
        try claudeOnly.write(to: paths.configFile, atomically: true, encoding: .utf8)
        #expect(await service.current().agentDefaults == [.claude: AgentSettings(model: "opus")])
    }

    /// After `stop` (daemon stop) a late refresh (a provider change, a file event) publishes nothing.
    @Test func aStoppedServicePublishesNothing() async {
        await service.refresh()
        let count = published.all.count
        await service.stop()
        await service.refresh()
        #expect(published.all.count == count)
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
        let xcslotHome = paths.xcslotHome.path
        let daemon = try await Daemon(
            paths: paths, version: "test", environment: {
                CoverageEnvironment.adding(to: ["PATH": "/nonexistent", "HOME": temp.url.path, "XCSLOT_HOME": xcslotHome])
            },
            terminalShell: nil, registry: ProcessGroupRegistry(),
            hostSettingsProbes: HostSettingsService.Probes(appleModelAvailable: { true }, userShimsInstalled: { false }),
            xcslotBinary: try FixtureSlotStore.binary()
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
        #expect(TestSlotsConfig.budget("xcode", in: slotsConfig) == 3)
        let refused = try await client.request(.hostSetSetting(HostSettingParams(key: "remote.enabled", value: .bool(true))))
        guard case .failure(let error) = refused else { Issue.record("expected a refusal, got \(refused)"); return }
        #expect(error.code == .invalidRequest)
        await client.close()
        await daemon.stop()
    }

    /// #668: a host default set by request reaches clients. CLI defaults stay unknown without a probe (off in tests).
    @Test func agentDefaultsReachClients() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        try paths.createRoot()
        let daemon = try await Daemon(
            paths: paths, version: "test", environment: { ["PATH": "/nonexistent", "HOME": temp.url.path] },
            terminalShell: nil, registry: ProcessGroupRegistry(), hostSettingsProbes: .none
        )
        try await daemon.start()
        let (client, welcome) = try await DaemonClient.connect(socketPath: paths.socket, clientKind: .test)
        #expect(welcome.snapshot.hostSettings?.cliDefaults == nil)
        #expect(welcome.snapshot.hostSettings?.agentDefaults == [:])
        var events = client.events.makeAsyncIterator()
        let params = HostSettingParams(key: HostSettingKey.agentDefault(.claude, .model), value: .string("opus"))
        #expect(try await client.request(.hostSetSetting(params)) == .accepted)
        var pushed: HostSettings?
        while let sequenced = await events.next() {
            if case .hostSettingsUpdated(let settings) = sequenced.event { pushed = settings; break }
        }
        #expect(pushed?.agentDefaults == [.claude: AgentSettings(model: "opus")])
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
