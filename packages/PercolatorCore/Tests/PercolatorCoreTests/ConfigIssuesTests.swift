import Foundation
import PercolatorProtocol
import Synchronization
import Testing
@testable import PercolatorCore

/// Config files that exist but can't be read, unknown keys in nested tables, and the log of issues (#36).
@Suite(.timeLimit(.minutes(1))) struct ConfigIssuesTests {
    typealias Fixture = ConfigTests.Fixture

    // MARK: Unreadable files

    /// `chmod 000` doesn't stop root reading, so the test needs a non-root user.
    @Test(.enabled(if: getuid() != 0)) func anUnreadableFileIsReportedAndTheOtherLayersStillApply() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write(#"{"agent": {"model": "g"}}"#, to: f.global)
        try f.write(#"{"agent": {"model": "s"}}"#, to: f.repoFile)
        try f.write(#"{"agent": {"effort": "high"}}"#, to: f.localFile)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: f.repoFile.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: f.repoFile.path) }

        let (config, issues) = ConfigLoader(paths: f.paths).load(repositoryRoot: f.repo)
        #expect(config.agentModel == "g")
        #expect(config.agentEffort == "high")
        #expect(issues.count == 1)
        #expect(issues.first?.file == f.repoFile.path)
        #expect(issues.first?.message.hasPrefix("Couldn't read config: ") == true)
        #expect(issues.first?.message == "Couldn't read config: Permission denied; ignored")
    }

    @Test(.enabled(if: getuid() != 0)) func anUnreadableGlobalConfigIsReported() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write(#"{"agent": {"model": "g"}}"#, to: f.global)
        try f.write(#"{"agent": {"effort": "high"}}"#, to: f.repoFile)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: f.global.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: f.global.path) }

        let result = ConfigLoader(paths: f.paths).loadWithTrust(repositoryRoot: f.repo, approvedHash: nil)
        #expect(result.config.agentModel == nil)
        #expect(result.config.agentEffort == "high")
        #expect(result.issues.map(\.file) == [f.global.path])
        #expect(result.layers.globalIssues == result.issues)
    }

    @Test func aDirectoryAtTheConfigPathIsReported() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write(#"{"agent": {"model": "g"}}"#, to: f.global)
        try FileManager.default.createDirectory(at: f.repoFile, withIntermediateDirectories: true)
        let (config, issues) = ConfigLoader(paths: f.paths).load(repositoryRoot: f.repo)
        #expect(config.agentModel == "g")
        #expect(issues == [ConfigIssue(file: f.repoFile.path, message: "Couldn't read config: it is a directory; ignored")])
    }

    @Test func missingFilesAreNoIssue() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        let result = ConfigLoader(paths: f.paths).loadWithTrust(repositoryRoot: f.repo, approvedHash: nil)
        #expect(result.issues.isEmpty)
        #expect(result.layers.globalIssues.isEmpty)
    }

    @Test func missingPathVariantsAreNoLayerAndNoIssue() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        // A dangling link where the local repo file would be.
        try FileManager.default.createSymbolicLink(atPath: f.localFile.path, withDestinationPath: f.temp.url.appending(path: "gone.json").path)
        #expect(ConfigLoader(paths: f.paths).load(repositoryRoot: f.repo).issues.isEmpty)
        // A global config under a folder that doesn't exist.
        let missing = PercolatorPaths(root: f.temp.url.appending(path: "no/such/home", directoryHint: .isDirectory))
        #expect(ConfigLoader(paths: missing).load(repositoryRoot: f.repo).issues.isEmpty)
        // A file where a parent folder should be (ENOTDIR), for the global and the repo layers.
        let blocker = f.temp.url.appending(path: "blocker")
        try f.write("x", to: blocker)
        let underFile = PercolatorPaths(root: blocker)
        #expect(ConfigLoader(paths: underFile).load(repositoryRoot: blocker).issues.isEmpty)
    }

    // MARK: Unknown keys

    @Test func unknownKeysInEveryNestedTableAreReportedWithTheirPath() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write(##"""
        {"sessions": {"colour": 1, "autoName": {"enabledd": true, "references": [{"pattern": "(?<id>\\d+)", "lable": "x"}]}},
         "worktrees": {"dir": "x"}, "agent": {"modle": "m"}, "terminals": [{"name": "t"}, {"name": "u", "cmd": "x"}],
         "appearance": {"tnt": "#000000", "icon": {"symbol": "star", "colour": "red"}}, "claude": {"bin": "x"},
         "codex": {"future": 1}, "remote": {"bnd": []}, "linkPreviews": {"gen": true}, "xcslot": {"shim": true}}
        """##, to: f.global)
        let (_, issues) = ConfigLoader(paths: f.paths).load(repositoryRoot: nil)
        #expect(issues.map(\.file) == Array(repeating: f.global.path, count: issues.count))
        #expect(issues.map(\.message) == [
            "agent.modle", "appearance.icon.colour", "appearance.tnt", "claude.bin", "codex.future", "linkPreviews.gen",
            "remote.bnd", "sessions.autoName.enabledd", "sessions.autoName.references[0].lable", "sessions.colour",
            "terminals[1].cmd", "worktrees.dir", "xcslot.shim",
        ].map { #"Unknown key "\#($0)""# })
    }

    /// #1011: xcslot's `uiTests` keys are known (the shims read them); a typo under it still is not.
    @Test func xcslotsUITestsKeysAreKnown() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write(#"{"uiTests": {"vm": false, "screen": false, "scren": true}}"#, to: f.repoFile)
        let (_, issues) = ConfigLoader(paths: f.paths).load(repositoryRoot: f.repo)
        #expect(issues == [ConfigIssue(file: f.repoFile.path, message: #"Unknown key "uiTests.scren""#)])
    }

    @Test func nestedUnknownKeysInARepoFileNameThatFile() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write(#"{"agent": {"model": "s", "colour": "red"}}"#, to: f.repoFile)
        let (config, issues) = ConfigLoader(paths: f.paths).load(repositoryRoot: f.repo)
        #expect(config.agentModel == "s")
        #expect(issues == [ConfigIssue(file: f.repoFile.path, message: #"Unknown key "agent.colour""#)])
    }

    @Test func userKeyedMapsTakeAnyKey() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write(#"""
        {"env": {"ANY_VAR": "1", "lower.case": "2"}, "agent": {"env": {"colour": "x"}},
         "claude": {"settings": {"/code": "/s/code.json", "~/other": "/s/other.json"}}}
        """#, to: f.global)
        let (_, issues) = ConfigLoader(paths: f.paths).load(repositoryRoot: nil)
        #expect(issues.isEmpty)
    }

    /// An icon that doesn't decode already has its own issue; its keys aren't reported again.
    @Test func anUndecodableIconIsReportedOnce() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write(#"{"appearance": {"icon": {"automatic": true}}}"#, to: f.global)
        let (_, issues) = ConfigLoader(paths: f.paths).load(repositoryRoot: nil)
        #expect(issues.map(\.message) == [#""appearance.icon" isn't a symbol, emoji or image icon; ignored"#])
    }

    /// #271: an image size that isn't a preset name is reported and dropped from its layer; a valid one is silent.
    @Test func anUnknownImageSizeIsReportedAndIgnored() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write(#"{"attachments": {"imageSize": "Large"}}"#, to: f.global)
        let (_, issues) = ConfigLoader(paths: f.paths).load(repositoryRoot: nil)
        #expect(issues.map(\.message) == [#""attachments.imageSize" "Large" isn't one of original, large, medium, small; ignored"#])
        try f.write(#"{"attachments": {"imageSize": "small"}}"#, to: f.global)
        #expect(ConfigLoader(paths: f.paths).load(repositoryRoot: nil).issues.isEmpty)
    }

    /// #1617: a bad one is an issue, a blank one is just unset; the rest of the layer applies.
    @Test(arguments: [("4", 1), (#""\#(String(repeating: "x", count: IssuePrompt.maxTemplateBytes + 1))""#, 1), (#"" ""#, 0), ("null", 0)])
    func anUnusableIssuePromptIsTheDefault(_ value: String, issueCount: Int) throws {
        let config = try JSONDecoder().decode(SessionsConfig.self, from: Data(#"{"issuePrompt": \#(value), "defaultWorkspace": "root"}"#.utf8))
        #expect(config.issuePrompt == nil && config.defaultWorkspace == .root)
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write(#"{"sessions": {"issuePrompt": \#(value)}}"#, to: f.repoFile)
        let (resolved, issues) = ConfigLoader(paths: f.paths).load(repositoryRoot: f.repo)
        #expect(resolved.issuePrompt == IssuePrompt.defaultTemplate)
        #expect(issues.map(\.message) == Array(repeating: ConfigLoader.issuePromptInvalid, count: issueCount))
    }

    // MARK: Drift guard

    /// Every field set, every map and list non-empty (`populatedConfigSetsEveryField` checks).
    static let populated = PercolatorConfig(
        version: 1,
        sessions: SessionsConfig(
            defaultWorkspace: .worktree,
            spawnBudget: 5, planApproval: .allow, maxLiveChildren: 4,
            autoName: AutoNameConfig(
                enabled: true, model: "haiku", instructions: "short",
                references: [ReferenceConfig(pattern: "#(?<id>\\d+)", label: "issue", resolve: ["gh", "issue", "view", "{id}"])],
                retitleTurns: 5
            ),
            issuePrompt: "Fix {ref}"
        ),
        worktrees: WorktreesConfig(
            directory: "~/w", baseRef: "main", branchPrefix: "p/",
            reuse: WorktreeReuseConfig(enabled: true, maxFree: 2, idleDays: 3, wipe: ["*.profraw"]),
            setup: WorktreeSetupConfig(copy: [".env"], link: ["node_modules"], command: "make deps", wait: true),
            teardown: WorktreeTeardownConfig(command: "make down")
        ),
        agent: AgentConfig(
            model: "m", effort: "high", permissionMode: "plan", appendSystemPrompt: "x", env: ["ANY": "1"], idleTimeoutSeconds: 60,
            idleCompaction: false, autoCompactAfter: 300_000, autoResumeOnLimit: true,
            historyAccess: HistoryAccessSetting(.project)
        ),
        terminals: [TerminalConfig(name: "t", command: "ls")],
        env: ["ANY": "1"],
        appearance: AppearanceConfig(tint: "#112233", icon: .symbol("star")),
        claude: ClaudeConfig(binaryPath: "/c", settings: ["/code": "/s.json"], model: "opus", effort: "high", permissionMode: "plan"),
        codex: CodexConfig(binaryPath: "/x", allowUntestedVersion: true, model: "gpt-5", effort: "low", permissionMode: "auto"),
        remote: RemoteConfig(enabled: true, bind: ["127.0.0.1"], port: 7000, invitationOnly: true, networks: ["10.0.0.0/24"]),
        linkPreviews: LinkPreviewsConfig(generic: true, ghBinaryPath: "/gh"),
        xcslot: XcslotConfig(shims: true, simIsolation: true, simIdleShutdownMinutes: 20, simBootCap: 4),
        attachments: AttachmentsConfig(imageSize: "medium"),
        disk: DiskConfig(disposable: [DisposableRule(glob: "results/*", keep: 2, olderThanDays: 7)], lowSpace: 80, idleBuildHours: 12, buildLimit: 300),
        browser: BrowserConfig(sleepTabs: true, memoryLimitGB: 4, issueSection: false),
        host: HostConfig(name: "Studio", keepAwake: false),
        push: PushConfig(relays: ["https://relay.example"], awayAfterMinutes: 5, lockCountsAsAway: false),
        uiTests: UITestsConfig(vm: false, screen: false),
        simulators: SimulatorsConfig(services: ["icloud": true], muteDuringTests: false),
        panels: PanelsConfig(["prs": PanelSettings(refresh: .always, every: 60, props: ["limit": .number(5)])]),
        mergeQueue: MergeQueueConfig(verify: "make test", landed: "make close", updateProjectFolder: true),
        landing: LandingConfig(method: "queue", when: "asked")
    )

    /// Nil optionals or empty collections anywhere in `value`, as paths.
    static func unset(in value: Any, path: String = "config") -> [String] {
        let mirror = Mirror(reflecting: value)
        switch mirror.displayStyle {
        case .optional:
            guard let wrapped = mirror.children.first?.value else { return [path] }
            return unset(in: wrapped, path: path)
        case .collection:
            guard let first = mirror.children.first?.value else { return [path] }
            return unset(in: first, path: path + "[0]")
        case .dictionary:
            return mirror.children.isEmpty ? [path] : []
        case .struct:
            return mirror.children.flatMap { unset(in: $0.value, path: path + "." + ($0.label ?? "?")) }
        default:
            return []
        }
    }

    @Test func populatedConfigSetsEveryField() {
        #expect(Self.unset(in: Self.populated).isEmpty)
    }

    /// Keys of every table in `json` against `schema`: each table's keys equal the schema's (all fields set), and no object
    /// sits where the schema says `.value` (a nested table nobody classified).
    static func mismatches(_ schema: ConfigSchema, _ json: Any, path: String) -> [String] {
        switch schema {
        case .value:
            return json is [String: Any] || (json as? [Any])?.contains(where: { $0 is [String: Any] }) == true
                ? ["\(path) is an object but classified as a value"] : []
        case .userKeyed:
            return []
        case .table(let keys):
            guard let object = json as? [String: Any] else { return ["\(path) isn't an object"] }
            // An icon (an enum) encodes one of its keys.
            let allSet = path.hasSuffix(".icon") ? Set(object.keys).isSubset(of: keys.keys) : Set(object.keys) == Set(keys.keys)
            var found = allSet ? [] : ["\(path) keys \(object.keys.sorted()) vs \(keys.keys.sorted())"]
            for (key, child) in keys {
                if let value = object[key] { found += mismatches(child, value, path: "\(path).\(key)") }
            }
            return found
        case .list(let element):
            guard let array = json as? [Any] else { return ["\(path) isn't an array"] }
            return array.flatMap { mismatches(element, $0, path: "\(path)[]") }
        }
    }

    static func json(_ value: some Encodable) throws -> Any {
        try JSONSerialization.jsonObject(with: JSONEncoder().encode(value))
    }

    @Test func everyEncodedKeyIsKnownPerTable() throws {
        let json = try Self.json(Self.populated)
        #expect(Self.mismatches(PercolatorConfig.schema, json, path: "config").isEmpty)
        #expect(PercolatorConfig.schema.unknownKeys(in: json).isEmpty)
        // Every icon kind (one key each).
        for icon in [ProjectIcon.symbol("star"), .emoji("🚀"), .image("icon.png")] {
            #expect(ConfigSchema.icon.unknownKeys(in: try Self.json(icon)).isEmpty)
        }
    }

    /// A field left out of its explicit `CodingKeys` is never encoded or decoded, so the key check can't see it.
    @Test func encodedPopulatedConfigDecodesToItself() throws {
        let data = try JSONEncoder().encode(Self.populated)
        #expect(try JSONDecoder().decode(PercolatorConfig.self, from: data) == Self.populated)
    }

    /// End to end: a fully populated global config written to disk loads with no issue (`disk.disposable` is a project's:
    /// `DisposableConfigTests`).
    @Test func aFullyPopulatedConfigLoadsWithoutIssues() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        var global = Self.populated
        global.disk = nil
        try JSONEncoder().encode(global).write(to: f.global)
        let (config, issues) = ConfigLoader(paths: f.paths).load(repositoryRoot: nil)
        #expect(issues.isEmpty)
        #expect(config.agentModel == "m")
    }

    // MARK: Log

    final class Lines: Sendable {
        let value = Mutex<[String]>([])
        var all: [String] { value.withLock { $0 } }
        func append(_ line: String) { value.withLock { $0.append(line) } }
    }

    @Test func issueLogLogsEachSetOnceAndAgainWhenItChanges() {
        let lines = Lines()
        let log = ConfigIssueLog { lines.append($0) }
        let one = ConfigIssue(file: "/a", message: "one")
        log.report([one, one], source: "s", context: "/p")
        log.report([one], source: "s", context: "/p")
        #expect(lines.all == ["/p: /a: one"])
        log.report([], source: "s")
        log.report([one], source: "s", context: "/p")
        #expect(lines.all == ["/p: /a: one", "s: config issues resolved", "/p: /a: one"])
        log.report([one], source: "other")
        #expect(lines.all.last == "other: /a: one")
        log.forget("other")
        log.report([one], source: "other")
        #expect(lines.all.count == 5)
    }

    @Test func issueLogSaysOnceWhenIssuesAreResolved() {
        let lines = Lines()
        let log = ConfigIssueLog { lines.append($0) }
        log.report([], source: "s", context: "/p")
        #expect(lines.all.isEmpty)
        log.report([ConfigIssue(file: "/a", message: "one")], source: "s", context: "/p")
        log.report([], source: "s", context: "/p")
        log.report([], source: "s", context: "/p")
        #expect(lines.all == ["/p: /a: one", "/p: config issues resolved"])
    }

    @Test func projectAndGlobalIssuesAreLoggedOncePerChange() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try ProjectSettingsServiceTests.writeGlobal(f, extra: #""globalTypo": 1"#)
        try GitFixture.write(#"{"colour": 1}"#, to: ".percolator.json", in: f.repo)
        let project = try await f.manager.addProject(path: f.repo.path)
        let lines = Lines()
        let service = ProjectSettingsService(
            configs: ProjectConfigs(loader: ConfigLoader(paths: f.paths), worktrees: WorktreeService()), store: f.store,
            issueLog: ConfigIssueLog { lines.append($0) }
        )
        let repoFile = f.repo.appending(path: ".percolator.json").path
        let global = "global config: \(f.paths.configFile.path): Unknown key \"globalTypo\""

        await service.logGlobalIssues()
        #expect(lines.all == [global])
        await service.refresh(project.id)
        #expect(lines.all == [global, "\(f.repo.path): \(repoFile): Unknown key \"colour\""])

        // Unchanged: nothing again, for the project or the global config.
        await service.refresh(project.id)
        await service.logGlobalIssues()
        #expect(lines.all.count == 2)

        // A changed file (what the watcher's refresh reads) logs the new set.
        try GitFixture.write(#"{"sessions": {"colour": 1}}"#, to: ".percolator.json", in: f.repo)
        _ = await service.refreshReportingPrevious(project.id)
        #expect(lines.all.count == 3)
        #expect(lines.all.last == "\(f.repo.path): \(repoFile): Unknown key \"sessions.colour\"")
    }
}
