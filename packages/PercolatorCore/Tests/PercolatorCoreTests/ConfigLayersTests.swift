import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// `appearance.icon`, `agent.effort` and the `Project.userSettings` layer (#248).
@Suite(.timeLimit(.minutes(1))) struct ConfigLayersTests {
    struct Fixture {
        let temp: TempDir
        let paths: PercolatorPaths
        let repo: URL

        init() throws {
            temp = try TempDir()
            paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
            try paths.createDirectories()
            repo = temp.url.appending(path: "repo", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        }

        func write(_ text: String, to url: URL) throws {
            try text.write(to: url, atomically: true, encoding: .utf8)
        }

        func writeBytes(_ count: Int, to name: String) throws {
            try Data(repeating: 0, count: count).write(to: repo.appending(path: name))
        }

        var loader: ConfigLoader { ConfigLoader(paths: paths) }
        var global: URL { paths.configFile }
        var repoFile: URL { repo.appending(path: ".percolator.json") }
        var localFile: URL { repo.appending(path: ".percolator.local.json") }

        /// The icon a repo `.percolator.json` naming `icon` resolves to, with the load's issues.
        func sharedIcon(_ icon: String) throws -> (icon: ProjectIcon?, issues: [ConfigIssue]) {
            try write(#"{"appearance": {"icon": \#(icon)}}"#, to: repoFile)
            let result = loader.loadWithTrust(repositoryRoot: repo, approvedHash: nil)
            return (result.config.icon, result.issues)
        }
    }

    // MARK: Precedence

    @Test func layersApplyGlobalThenSharedThenUserSettingsThenLocal() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write(##"{"appearance": {"tint": "#000001"}, "agent": {"model": "g", "effort": "low"}}"##, to: f.global)
        try f.write(##"{"appearance": {"tint": "#000002"}, "agent": {"model": "s", "effort": "medium"}}"##, to: f.repoFile)
        let user = ProjectUserSettings(tint: "#000003", model: "u")
        try f.write(##"{"appearance": {"tint": "#000004"}}"##, to: f.localFile)

        let all = f.loader.loadWithTrust(repositoryRoot: f.repo, localLayer: f.loader.approvedLocal(f.repo), approvedHash: nil, userSettings: user).config
        #expect(all.tint == "#000004")
        #expect(all.agentModel == "u")
        #expect(all.agentEffort == "medium")

        try FileManager.default.removeItem(at: f.localFile)
        let noLocal = f.loader.loadWithTrust(repositoryRoot: f.repo, approvedHash: nil, userSettings: user).config
        #expect(noLocal.tint == "#000003")

        let noUser = f.loader.loadWithTrust(repositoryRoot: f.repo, approvedHash: nil).config
        #expect(noUser.tint == "#000002" && noUser.agentModel == "s")

        try FileManager.default.removeItem(at: f.repoFile)
        let globalOnly = f.loader.loadWithTrust(repositoryRoot: f.repo, approvedHash: nil).config
        #expect(globalOnly.tint == "#000001" && globalOnly.agentModel == "g" && globalOnly.agentEffort == "low")
    }

    @Test func noLayerLeavesEffortAndIconUnset() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        let config = f.loader.load(repositoryRoot: f.repo).config
        #expect(config.agentEffort == nil && config.icon == nil)
        #expect(config.tint == "#B3122E")
    }

    @Test func globalEffortIsTheAgentFallback() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write(#"{"agent": {"effort": "high", "model": "opus"}}"#, to: f.global)
        let config = f.loader.load(repositoryRoot: nil).config
        #expect(AgentSettings.resolved(agent: nil, config: config, provider: nil) == AgentSettings(model: "opus", effort: "high"))
        let picked = AgentSettings.resolved(agent: AgentSettings(effort: "low"), config: config, provider: nil)
        #expect(picked.effort == "low")
    }

    @Test func userSettingsBecomeAConfigLayer() {
        let config = PercolatorConfig(userSettings: ProjectUserSettings(
            tint: "#123456", icon: .symbol("star"), model: "m", effort: "e", permissionMode: "plan"
        ))
        #expect(config.appearance?.tint == "#123456")
        #expect(config.appearance?.icon == .symbol("star"))
        #expect(config.agent?.model == "m" && config.agent?.effort == "e" && config.agent?.permissionMode == "plan")
    }

    // MARK: Trust

    @Test func userSettingsPermissionModeAppliesWithoutTrust() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        let result = f.loader.loadWithTrust(
            repositoryRoot: f.repo, approvedHash: nil, userSettings: ProjectUserSettings(permissionMode: "acceptEdits")
        )
        #expect(result.config.permissionMode == "acceptEdits")
        #expect(result.trust.items.isEmpty && result.trust.hash == nil)
        #expect(result.issues.isEmpty)
    }

    @Test func untrackedLocalPermissionModeAppliesOnlyWhilePinned() async throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        let repo = try await GitFixture.makeRepository(in: f.temp.url, name: "git")
        try GitFixture.write(#"{"agent": {"permissionMode": "plan"}}"#, to: ".percolator.local.json", in: repo)
        let configs = ProjectConfigs(loader: f.loader, worktrees: WorktreeService())
        var project = Self.project(repo)
        #expect(await configs.config(for: project).permissionMode == nil)
        let layers = await configs.layers(for: project)
        #expect(!layers.localTracked)
        #expect(layers.layers.local?.agent?.permissionMode == "plan")
        #expect(ProjectConfigs.status(of: layers.trust, project: project).state == .untrusted)
        project.trustedLocalHash = layers.trust.local.hash
        #expect(await configs.config(for: project).permissionMode == "plan")
        #expect(await configs.trustStatus(for: project).state == .trusted)
        // A pin that no longer matches is `changed`; the shared gate's hash doesn't stand in for it.
        try GitFixture.write(#"{"agent": {"permissionMode": "bypassPermissions"}}"#, to: ".percolator.local.json", in: repo)
        #expect(await configs.trustStatus(for: project).state == .changed)
        project.trustedLocalHash = nil
        project.trustedConfigHash = layers.trust.local.hash
        #expect(await configs.trustStatus(for: project).state == .untrusted)
    }

    @Test func trackedLocalPermissionModeIsStrippedUntilTrusted() async throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        let repo = try await GitFixture.makeRepository(in: f.temp.url, name: "git")
        try GitFixture.write(#"{"agent": {"permissionMode": "plan"}}"#, to: ".percolator.local.json", in: repo)
        try await GitFixture.commitAll("local", in: repo)
        let configs = ProjectConfigs(loader: f.loader, worktrees: WorktreeService())
        var project = Self.project(repo)
        #expect(await configs.config(for: project).permissionMode == nil)
        let layers = await configs.layers(for: project)
        #expect(layers.localTracked)
        #expect(layers.layers.local?.agent?.permissionMode == "plan")
        #expect(layers.trust.items.map(\.key) == ["agent.permissionMode"] && !layers.trust.honoured)

        project.trustedConfigHash = layers.trust.hash
        #expect(await configs.config(for: project).permissionMode == "plan")
        #expect(await configs.layers(for: project).trust.honoured)
    }

    /// A committed case variant of the local file is what a case-insensitive volume opens as `.percolator.local.json`;
    /// git's case-sensitive pathspec misses it, so it must still be gated (#516).
    @Test func committedCaseVariantOfLocalFileIsGated() async throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        let repo = try await GitFixture.makeRepository(in: f.temp.url, name: "git")
        try GitFixture.write(#"{"agent": {"permissionMode": "plan"}}"#, to: ".Percolator.Local.json", in: repo)
        try await GitFixture.commitAll("variant", in: repo)
        let configs = ProjectConfigs(loader: f.loader, worktrees: WorktreeService())
        let project = Self.project(repo)
        #expect(await configs.config(for: project).permissionMode == nil)
        #expect(await configs.layers(for: project).localTracked)
        #expect(await configs.trustStatus(for: project).state == .untrusted)
    }

    /// An untracked file whose on-disk name isn't exactly `.percolator.local.json` isn't the person's: gated (#516).
    @Test func untrackedCaseVariantOfLocalFileIsGated() async throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        let repo = try await GitFixture.makeRepository(in: f.temp.url, name: "git")
        try GitFixture.write(#"{"agent": {"permissionMode": "plan"}}"#, to: ".Percolator.Local.json", in: repo)
        let configs = ProjectConfigs(loader: f.loader, worktrees: WorktreeService())
        let project = Self.project(repo)
        #expect(await configs.config(for: project).permissionMode == nil)
        #expect(await configs.layers(for: project).localTracked)
    }

    @Test func projectConfigsPassUserSettings() async throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        let configs = ProjectConfigs(loader: f.loader, worktrees: WorktreeService())
        var plain = Project(id: ProjectID(host: HostID(rawValue: "t"), local: "p"), name: "p", path: f.repo.path, isGitRepository: false)
        plain.userSettings = ProjectUserSettings(tint: "#ABCDEF", effort: "max")
        let config = await configs.config(for: plain)
        #expect(config.tint == "#ABCDEF" && config.agentEffort == "max")

        let repo = try await GitFixture.makeRepository(in: f.temp.url, name: "git")
        try GitFixture.write(##"{"appearance": {"tint": "#000002"}}"##, to: ".percolator.json", in: repo)
        var git = Self.project(repo)
        git.userSettings = ProjectUserSettings(tint: "#000003")
        #expect(await configs.config(for: git).tint == "#000003")
    }

    /// A non-git project's `.claude/settings.json` is a trust item, approved by `trustedClaudeFiles` (#518, #1271).
    @Test func aNonGitProjectsClaudeFilesAreGatedByItsTrustHash() async throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        let folder = f.temp.url.appending(path: "plain", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder.appending(path: ".claude"), withIntermediateDirectories: true)
        try "{}".write(to: folder.appending(path: ".claude/settings.json"), atomically: true, encoding: .utf8)
        let configs = ProjectConfigs(loader: f.loader, worktrees: WorktreeService())
        var project = Project(id: ProjectID(host: HostID(rawValue: "t"), local: "n"), name: "n", path: folder.path, isGitRepository: false)
        let status = await configs.trustStatus(for: project)
        #expect(status.state == .untrusted && status.items.map(\.file) == [".claude/settings.json"])
        #expect(await configs.config(for: project).approvedClaudeProjectFiles.isEmpty)
        project.trustedClaudeFiles = status.items
        #expect(await configs.trustStatus(for: project).state == .trusted)
        #expect(await configs.config(for: project).approvedClaudeProjectFiles.count == 1)
    }

    // MARK: Icon

    @Test func symbolIconIsKept() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        let result = try f.sharedIcon(#"{"symbol": "hammer"}"#)
        #expect(result.icon == .symbol("hammer") && result.issues.isEmpty)
    }

    /// #1583
    @Test func anEmojiIconIsKeptAndAnythingButOneEmojiIsReported() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        let kept = try f.sharedIcon(#"{"emoji": "🚀"}"#)
        #expect(kept.icon == .emoji("🚀") && kept.issues.isEmpty)
        for text in ["", "a", "🚀🏡"] {
            let refused = try f.sharedIcon(#"{"emoji": "\#(text)"}"#)
            #expect(refused.icon == nil)
            #expect(refused.issues.map(\.message) == [#""appearance.icon" emoji isn't exactly one emoji; ignored"#])
        }
    }

    /// An icon kind this daemon doesn't know (a newer daemon's) drops only the icon, with an issue: the rest of the
    /// layer still applies (#133).
    @Test func unknownIconKindDropsOnlyTheIcon() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write(##"{"appearance": {"tint": "#112233", "icon": {"emoji": "x"}}, "agent": {"model": "m"}}"##, to: f.repoFile)
        let result = f.loader.loadWithTrust(repositoryRoot: f.repo, approvedHash: nil)
        #expect(result.config.icon == nil)
        #expect(result.config.tint == "#112233")
        #expect(result.config.agentModel == "m")
        #expect(result.issues.count == 1)
        #expect(result.issues.first?.file == f.repoFile.path)
        #expect(result.issues.first?.message.contains("appearance.icon") == true)
    }

    /// The withdrawn `{"automatic": true}` icon (written by an earlier build) reads like any unknown kind.
    @Test func theWithdrawnAutomaticIconDropsOnlyTheIcon() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write(##"{"appearance": {"tint": "#112233", "icon": {"automatic": true}}}"##, to: f.localFile)
        let result = f.loader.loadWithTrust(repositoryRoot: f.repo, approvedHash: nil)
        #expect(result.config.icon == nil)
        #expect(result.config.tint == "#112233")
        #expect(result.issues.count == 1)
    }

    @Test func imageInsideTheRepoIsKept() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try FileManager.default.createDirectory(at: f.repo.appending(path: "assets"), withIntermediateDirectories: true)
        try f.writeBytes(10, to: "assets/Logo.PNG")
        let result = try f.sharedIcon(#"{"image": "assets/Logo.PNG"}"#)
        #expect(result.icon == .image("assets/Logo.PNG") && result.issues.isEmpty)
    }

    @Test func imageOutsideTheRepoIsIgnored() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try Data([1]).write(to: f.temp.url.appending(path: "outside.png"))
        let result = try f.sharedIcon(#"{"image": "../outside.png"}"#)
        #expect(result.icon == nil)
        #expect(result.issues.count == 1 && result.issues.first?.file == f.repoFile.path)
        #expect(result.issues.first?.message.contains("appearance.icon") == true)
    }

    @Test func absoluteImagePathIsIgnored() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.writeBytes(10, to: "logo.png")
        let result = try f.sharedIcon(#"{"image": "\#(f.repo.appending(path: "logo.png").path)"}"#)
        #expect(result.icon == nil && result.issues.count == 1)
    }

    @Test func symlinkPointingOutsideIsIgnored() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        let outside = f.temp.url.appending(path: "outside.png")
        try Data([1]).write(to: outside)
        try FileManager.default.createSymbolicLink(at: f.repo.appending(path: "link.png"), withDestinationURL: outside)
        let result = try f.sharedIcon(#"{"image": "link.png"}"#)
        #expect(result.icon == nil && result.issues.count == 1)
    }

    @Test func directoryIsIgnored() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try FileManager.default.createDirectory(at: f.repo.appending(path: "dir.png"), withIntermediateDirectories: true)
        let result = try f.sharedIcon(#"{"image": "dir.png"}"#)
        #expect(result.icon == nil && result.issues.count == 1)
    }

    @Test func missingFileIsIgnored() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        let result = try f.sharedIcon(#"{"image": "nope.png"}"#)
        #expect(result.icon == nil && result.issues.count == 1)
    }

    @Test func nonImageExtensionIsIgnored() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.writeBytes(10, to: "icon.txt")
        let result = try f.sharedIcon(#"{"image": "icon.txt"}"#)
        #expect(result.icon == nil && result.issues.count == 1)
    }

    @Test func imageLargerThanOneMebibyteIsIgnored() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.writeBytes(1_048_577, to: "big.png")
        let big = try f.sharedIcon(#"{"image": "big.png"}"#)
        #expect(big.icon == nil && big.issues.count == 1)

        try f.writeBytes(1_048_576, to: "exact.svg")
        let exact = try f.sharedIcon(#"{"image": "exact.svg"}"#)
        #expect(exact.icon == .image("exact.svg") && exact.issues.isEmpty)
    }

    @Test func imageInGlobalConfigIsIgnoredButSymbolIsKept() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.writeBytes(10, to: "logo.png")
        try f.write(#"{"appearance": {"icon": {"image": "logo.png"}}}"#, to: f.global)
        let image = f.loader.loadWithTrust(repositoryRoot: f.repo, approvedHash: nil)
        #expect(image.config.icon == nil)
        #expect(image.issues.count == 1 && image.issues.first?.file == f.global.path)

        try f.write(#"{"appearance": {"icon": {"symbol": "star"}}}"#, to: f.global)
        let symbol = f.loader.loadWithTrust(repositoryRoot: f.repo, approvedHash: nil)
        #expect(symbol.config.icon == .symbol("star") && symbol.issues.isEmpty)
    }

    @Test func invalidIconInALaterLayerDoesNotHideAnEarlierValidOne() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write(#"{"appearance": {"icon": {"symbol": "star"}}}"#, to: f.repoFile)
        try f.write(#"{"appearance": {"icon": {"image": "../x.png"}}}"#, to: f.localFile)
        let result = f.loader.loadWithTrust(repositoryRoot: f.repo, localLayer: f.loader.approvedLocal(f.repo), approvedHash: nil)
        #expect(result.config.icon == .symbol("star"))
        #expect(result.issues.map(\.file) == [f.localFile.path])
    }

    @Test func validatedIconChecksAgainstTheGivenRoot() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.writeBytes(10, to: "a.jpeg")
        var issues: [ConfigIssue] = []
        #expect(ConfigLoader.validatedIcon(.image("a.jpeg"), repositoryRoot: f.repo, file: "x", issues: &issues) == .image("a.jpeg"))
        #expect(ConfigLoader.validatedIcon(.image("a.jpeg"), repositoryRoot: nil, file: "x", issues: &issues) == nil)
        #expect(ConfigLoader.validatedIcon(.symbol("s"), repositoryRoot: nil, file: "x", issues: &issues) == .symbol("s"))
        #expect(ConfigLoader.validatedIcon(nil, repositoryRoot: f.repo, file: "x", issues: &issues) == nil)
        #expect(issues.map(\.file) == ["x"])
    }

    // MARK: readLayers

    @Test func readLayersReturnsEachFileUnmergedWithGatedKeys() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write(#"{"agent": {"model": "g", "permissionMode": "default"}}"#, to: f.global)
        try f.write(#"{"agent": {"model": "s", "effort": "low", "permissionMode": "plan"}, "remote": {"enabled": true}}"#, to: f.repoFile)
        try f.write(##"{"appearance": {"tint": "#000004", "icon": {"image": "../x.png"}}}"##, to: f.localFile)
        let layers = f.loader.readLayers(repositoryRoot: f.repo)
        #expect(layers.global?.agent?.model == "g" && layers.global?.agent?.permissionMode == "default")
        #expect(layers.shared?.agent?.model == "s" && layers.shared?.agent?.effort == "low")
        #expect(layers.shared?.agent?.permissionMode == "plan")
        #expect(layers.shared?.remote == nil)
        #expect(layers.local?.appearance?.tint == "#000004" && layers.local?.appearance?.icon == nil)
        #expect(layers.local?.agent == nil)
        #expect(layers.issues.map(\.file) == [f.repoFile.path, f.localFile.path])
    }

    @Test func readLayersReportsAMalformedLocalFileAndReadsTheRest() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write(##"{"appearance": {"tint": "#000001"}}"##, to: f.global)
        try f.write(##"{"appearance": {"tint": "#000002"}}"##, to: f.repoFile)
        try f.write("{ not json", to: f.localFile)
        let layers = f.loader.readLayers(repositoryRoot: f.repo)
        #expect(layers.global?.appearance?.tint == "#000001")
        #expect(layers.shared?.appearance?.tint == "#000002")
        #expect(layers.local == nil)
        #expect(layers.issues.count == 1 && layers.issues.first?.file == f.localFile.path)
    }

    @Test func readLayersWithoutARepoReadsOnlyGlobal() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write(##"{"appearance": {"tint": "#000001"}}"##, to: f.global)
        try f.write(##"{"appearance": {"tint": "#000002"}}"##, to: f.repoFile)
        let layers = f.loader.readLayers(repositoryRoot: nil)
        #expect(layers.global?.appearance?.tint == "#000001")
        #expect(layers.shared == nil && layers.local == nil && layers.issues.isEmpty)
    }

    // MARK: userSettings icon root

    private func userIconResult(isGit: Bool, icon: ProjectIcon) async throws
        -> (config: ResolvedConfig, issues: [ConfigIssue]) {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.writeBytes(10, to: "logo.png")
        try Data([1]).write(to: f.temp.url.appending(path: "outside.png"))
        var project = Project(
            id: ProjectID(host: HostID(rawValue: "t"), local: "p"), name: "p", path: f.repo.path, isGitRepository: isGit
        )
        project.userSettings = ProjectUserSettings(icon: icon)
        let configs = ProjectConfigs(loader: f.loader, worktrees: WorktreeService())
        let loaded = f.loader.loadWithTrust(
            repositoryRoot: isGit ? f.repo : nil, approvedHash: nil, userSettings: project.userSettings, userSettingsRoot: f.repo
        )
        return (await configs.config(for: project), loaded.issues)
    }

    @Test(arguments: [true, false]) func userSettingsImageInsideTheProjectIsKept(isGit: Bool) async throws {
        let result = try await userIconResult(isGit: isGit, icon: .image("logo.png"))
        #expect(result.config.icon == .image("logo.png") && result.issues.isEmpty)
    }

    @Test(arguments: [true, false]) func userSettingsImageOutsideTheProjectIsRejected(isGit: Bool) async throws {
        let result = try await userIconResult(isGit: isGit, icon: .image("../outside.png"))
        #expect(result.config.icon == nil)
        #expect(result.issues.count == 1 && result.issues.first?.file == "project settings")
    }

    @Test(arguments: [true, false]) func userSettingsSymbolIsKept(isGit: Bool) async throws {
        let result = try await userIconResult(isGit: isGit, icon: .symbol("hammer"))
        #expect(result.config.icon == .symbol("hammer") && result.issues.isEmpty)
    }

    // MARK: Single read

    @Test func layersTrustMatchesTheReturnedLayers() async throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write(#"{"agent": {"permissionMode": "plan"}, "env": {"A": "1"}}"#, to: f.repoFile)
        let configs = ProjectConfigs(loader: f.loader, worktrees: WorktreeService())
        let result = await configs.layers(for: Self.project(f.repo))
        let items = result.layers.shared?.trustGatedItems(file: ".percolator.json") ?? []
        #expect(items.count == 2)
        #expect(result.trust.items.sorted { $0.key < $1.key } == items.sorted { $0.key < $1.key })
        #expect(result.trust.hash == ConfigLoader.hash(of: items))
    }

    @Test func trustHashIgnoresGlobalOnlyKeysInRepoFiles() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write(
            #"""
            {"remote": {"enabled": true, "bind": ["0.0.0.0"]}, "linkPreviews": {"generic": false},
             "sessions": {"autoName": {"instructions": "x"}},
             "env": {"A": "1"}, "agent": {"permissionMode": "plan"}}
            """#,
            to: f.repoFile
        )
        let result = f.loader.loadWithTrust(repositoryRoot: f.repo, approvedHash: nil)
        let expected = [
            TrustItem(file: ".percolator.json", key: "agent.permissionMode", value: "plan"),
            TrustItem(file: ".percolator.json", key: "env.A", value: "1")
        ]
        #expect(result.trust.hash == ConfigLoader.hash(of: expected))
        #expect(result.trust.items == expected)
    }

    private static func project(_ repo: URL) -> Project {
        Project(id: ProjectID(host: HostID(rawValue: "t"), local: "g"), name: "g", path: repo.path, isGitRepository: true)
    }
}
