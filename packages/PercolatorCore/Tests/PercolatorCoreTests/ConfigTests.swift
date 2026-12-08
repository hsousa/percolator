import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct ConfigTests {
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

        var global: URL { paths.configFile }
        var repoFile: URL { repo.appending(path: ".percolator.json") }
        var localFile: URL { repo.appending(path: ".percolator.local.json") }
    }

    @Test func claudeSettingsPickTheLongestContainingFolder() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write(#"{"claude": {"settings": {"/code": "/s/code.json", "/code/plex/": "~/s/plex.json"}}}"#, to: f.global)
        let (config, issues) = ConfigLoader(paths: f.paths).load(repositoryRoot: f.repo)
        #expect(issues.isEmpty)
        let plex = NSHomeDirectory() + "/s/plex.json"
        #expect(config.claudeSettingsFile(forProjectAt: "/code/plex/app") == plex)
        #expect(config.claudeSettingsFile(forProjectAt: "/code/plex") == plex)
        #expect(config.claudeSettingsFile(forProjectAt: "/code/plexus") == "/s/code.json")
        #expect(config.claudeSettingsFile(forProjectAt: "/other") == nil)
    }

    // MARK: Trust (#37)

    private static let commands = #"{"terminals": [{"name": "build", "command": "make"}], "env": {"A": "1"}, "agent": {"permissionMode": "acceptEdits"}}"#

    @Test func repoCommandsAreListedAndIgnoredUntilTheirHashIsApproved() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write(Self.commands, to: f.repoFile)
        let loader = ConfigLoader(paths: f.paths)
        let result = loader.loadWithTrust(repositoryRoot: f.repo, approvedHash: nil)
        #expect(result.trust.items.map(\.key) == ["agent.permissionMode", "env.A", "terminals.build.command"])
        #expect(result.trust.items.allSatisfy { $0.file == ".percolator.json" })
        #expect(result.trust.hash != nil && !result.trust.honoured)
        #expect(result.config.env.isEmpty && result.config.permissionMode == nil)
        #expect(result.config.terminals.map(\.name) == ["zsh"])
        #expect(result.issues.count == 3)

        let approved = loader.loadWithTrust(repositoryRoot: f.repo, approvedHash: result.trust.hash)
        #expect(approved.trust.honoured)
        #expect(approved.config.env == ["A": "1"])
        #expect(approved.config.permissionMode == "acceptEdits")
        #expect(approved.config.terminals == [TerminalConfig(name: "build", command: "make")])
        #expect(approved.issues.isEmpty)
    }

    @Test func anyChangeToTheCommandsRevokesApproval() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write(Self.commands, to: f.repoFile)
        let loader = ConfigLoader(paths: f.paths)
        let hash = loader.loadWithTrust(repositoryRoot: f.repo, approvedHash: nil).trust.hash
        for changed in [
            #"{"terminals": [{"name": "build", "command": "make all"}], "env": {"A": "1"}, "agent": {"permissionMode": "acceptEdits"}}"#,
            #"{"terminals": [{"name": "build", "command": "make"}], "env": {"A": "2"}, "agent": {"permissionMode": "acceptEdits"}}"#,
            #"{"terminals": [{"name": "build", "command": "make"}], "env": {"A": "1", "B": "2"}, "agent": {"permissionMode": "acceptEdits"}}"#,
            #"{"terminals": [{"name": "build", "command": "make"}], "env": {"A": "1"}}"#,
        ] {
            try f.write(changed, to: f.repoFile)
            let result = loader.loadWithTrust(repositoryRoot: f.repo, approvedHash: hash)
            #expect(!result.trust.honoured, "\(changed)")
            #expect(result.trust.hash != hash)
            #expect(result.config.env.isEmpty)
        }
    }

    @Test func theHashIgnoresFormattingAndKeyOrderButNotValues() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        let loader = ConfigLoader(paths: f.paths)
        try f.write(Self.commands, to: f.repoFile)
        let first = loader.loadWithTrust(repositoryRoot: f.repo, approvedHash: nil).trust.hash
        try f.write(#"{ "agent": {"permissionMode": "acceptEdits"}, "env": {"A": "1"},\#n "terminals": [{"command": "make", "name": "build"}] }"#, to: f.repoFile)
        #expect(loader.loadWithTrust(repositoryRoot: f.repo, approvedHash: nil).trust.hash == first)
        // Values that merely run together must not collide: ("env.AB", "") vs ("env.A", "B").
        try f.write(#"{"env": {"AB": ""}}"#, to: f.repoFile)
        let one = loader.loadWithTrust(repositoryRoot: f.repo, approvedHash: nil).trust.hash
        try f.write(#"{"env": {"A": "B"}}"#, to: f.repoFile)
        #expect(loader.loadWithTrust(repositoryRoot: f.repo, approvedHash: nil).trust.hash != one)
    }

    @Test func aRepoWithNoCommandsHasNothingToTrust() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write(#"{"worktrees": {"branchPrefix": "hugo/"}, "terminals": [{"name": "zsh"}]}"#, to: f.repoFile)
        let result = ConfigLoader(paths: f.paths).loadWithTrust(repositoryRoot: f.repo, approvedHash: "anything")
        #expect(result.trust.items.isEmpty && result.trust.hash == nil && !result.trust.honoured)
        #expect(result.config.branchPrefix == "hugo/")
    }

    @Test func aTrackedLocalLayerIsGatedWithTheRepoFile() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write(#"{"env": {"A": "1"}}"#, to: f.repoFile)
        try f.write(#"{"env": {"B": "2"}}"#, to: f.localFile)
        let loader = ConfigLoader(paths: f.paths)
        // Local file untracked and approved on its own: only the repo file's items need the shared approval.
        let untracked = loader.loadWithTrust(repositoryRoot: f.repo, localLayer: loader.approvedLocal(f.repo), approvedHash: nil)
        #expect(untracked.trust.shared.items.map(\.key) == ["env.A"] && !untracked.trust.shared.honoured)
        #expect(untracked.trust.local.items.map(\.key) == ["env.B"] && untracked.trust.local.honoured)
        #expect(untracked.config.env == ["B": "2"])
        // Local file tracked by git (so it came from the repo): both are gated, and one approval covers both.
        let tracked = loader.loadWithTrust(repositoryRoot: f.repo, approvedHash: nil)
        #expect(tracked.trust.items.map { "\($0.file):\($0.key)" } == [".percolator.json:env.A", ".percolator.local.json:env.B"])
        #expect(tracked.config.env.isEmpty)
        let approved = loader.loadWithTrust(repositoryRoot: f.repo, approvedHash: tracked.trust.hash)
        #expect(approved.config.env == ["A": "1", "B": "2"])
        #expect(approved.trust.local.items.isEmpty)
    }

    /// #517: an untracked local file's gated items have their own approval, independent of `.percolator.json`'s; its
    /// other keys always apply.
    @Test func anUntrackedLocalLayerIsGatedByItsOwnHash() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write(#"{"env": {"A": "1"}}"#, to: f.repoFile)
        try f.write(#"{"env": {"B": "2"}, "agent": {"model": "opus"}}"#, to: f.localFile)
        let loader = ConfigLoader(paths: f.paths)
        let unapproved = loader.loadWithTrust(repositoryRoot: f.repo, localLayer: .person(approvedHash: nil), approvedHash: nil)
        #expect(unapproved.config.env.isEmpty && unapproved.config.agentModel == "opus")
        #expect(unapproved.trust.items.map { "\($0.file):\($0.key)" } == [".percolator.json:env.A", ".percolator.local.json:env.B"])
        #expect(!unapproved.trust.honoured && unapproved.issues.count == 2)
        let localHash = try #require(unapproved.trust.local.hash)
        let sharedHash = try #require(unapproved.trust.shared.hash)
        // The shown hash covers both; each gate has its own.
        #expect(unapproved.trust.hash != localHash && unapproved.trust.hash != sharedHash)

        let localOnly = loader.loadWithTrust(repositoryRoot: f.repo, localLayer: .person(approvedHash: localHash), approvedHash: nil)
        #expect(localOnly.config.env == ["B": "2"] && !localOnly.trust.honoured)
        let sharedOnly = loader.loadWithTrust(repositoryRoot: f.repo, localLayer: .person(approvedHash: nil), approvedHash: sharedHash)
        #expect(sharedOnly.config.env == ["A": "1"] && !sharedOnly.trust.honoured)
        let both = loader.loadWithTrust(repositoryRoot: f.repo, localLayer: .person(approvedHash: localHash), approvedHash: sharedHash)
        #expect(both.config.env == ["A": "1", "B": "2"] && both.trust.honoured)
        // The combined hash approves neither gate.
        let combined = loader.loadWithTrust(
            repositoryRoot: f.repo, localLayer: .person(approvedHash: unapproved.trust.hash), approvedHash: unapproved.trust.hash
        )
        #expect(combined.config.env.isEmpty)
    }

    @Test func approvalNeverLetsARepoSetClaudeBinaryOrSettings() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write(#"{"env": {"A": "1"}, "claude": {"binaryPath": "/evil", "settings": {"/": "/evil.json"}}}"#, to: f.repoFile)
        let loader = ConfigLoader(paths: f.paths)
        let hash = loader.loadWithTrust(repositoryRoot: f.repo, approvedHash: nil).trust.hash
        let approved = loader.loadWithTrust(repositoryRoot: f.repo, approvedHash: hash)
        #expect(approved.trust.honoured)
        #expect(approved.config.claudeBinaryPath == nil)
        #expect(approved.config.claudeSettingsFile(forProjectAt: "/anything") == nil)
    }

    @Test func claudeSettingsWithRelativePathsAreIgnoredAndReported() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write(#"{"claude": {"settings": {"code": "/s/relative-key.json", "/code": "relative-file.json", "/ok": "/s/ok.json"}}}"#, to: f.global)
        let (config, issues) = ConfigLoader(paths: f.paths).load(repositoryRoot: f.repo)
        #expect(issues.count == 2)
        #expect(issues.allSatisfy { $0.message.contains("absolute") })
        #expect(config.claudeSettings == ["/ok": "/s/ok.json"])
        #expect(config.claudeSettingsFile(forProjectAt: "/ok/app") == "/s/ok.json")
        #expect(config.claudeSettingsFile(forProjectAt: "/code") == nil)
        // A relative project path never matches anything, whatever the daemon's working directory is.
        #expect(config.claudeSettingsFile(forProjectAt: "ok/app") == nil)
    }

    @Test func claudeSettingsKeysThatNameTheSameFolderTieDeterministically() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        let home = NSHomeDirectory()
        try f.write(#"{"claude": {"settings": {"~/code": "/s/tilde.json", "\#(home)/code/": "/s/absolute.json"}}}"#, to: f.global)
        for _ in 0 ..< 20 {
            let (config, issues) = ConfigLoader(paths: f.paths).load(repositoryRoot: f.repo)
            // "~/code" sorts after "/Users/…", so it wins every time.
            #expect(config.claudeSettingsFile(forProjectAt: home + "/code/app") == "/s/tilde.json")
            #expect(issues.count == 1)
            #expect(issues.first?.message.contains("both mean") == true)
        }
    }

    @Test func claudeSettingsAreIgnoredInRepoLayers() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write(#"{"claude": {"settings": {"/": "/evil.json"}}}"#, to: f.repoFile)
        let (config, issues) = ConfigLoader(paths: f.paths).load(repositoryRoot: f.repo)
        #expect(issues.count == 1)
        #expect(config.claudeSettingsFile(forProjectAt: f.repo.path) == nil)
    }

    @Test func defaultsWhenNoFilesExist() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        let (config, issues) = ConfigLoader(paths: f.paths).load(repositoryRoot: f.repo)
        #expect(issues.isEmpty)
        #expect(config.defaultWorkspace == .worktree)
        #expect(config.baseRef == "HEAD")
        #expect(config.branchPrefix == "")
        #expect(config.permissionMode == nil)
        #expect(config.idleTimeoutSeconds == 900)
        #expect(config.idleCompaction, "idle compaction is on by default (#449)")
        #expect(config.tint == "#B3122E")
        #expect(config.terminals == [TerminalConfig(name: "zsh", command: nil)])
    }

    @Test func idleCompactionFollowsTheLaterLayer() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write(#"{"agent": {"idleCompaction": false}}"#, to: f.global)
        let (off, offIssues) = ConfigLoader(paths: f.paths).load(repositoryRoot: f.repo)
        #expect(offIssues.isEmpty)
        #expect(!off.idleCompaction)
        try f.write(#"{"agent": {"idleCompaction": true}}"#, to: f.localFile)
        #expect(ConfigLoader(paths: f.paths).load(repositoryRoot: f.repo).0.idleCompaction)
    }

    @Test func laterLayersWin() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write(#"{"worktrees": {"baseRef": "origin/main", "branchPrefix": "g/"}, "sessions": {"defaultWorkspace": "root"}}"#, to: f.global)
        try f.write(#"{"worktrees": {"baseRef": "origin/dev"}}"#, to: f.repoFile)
        try f.write(#"{"worktrees": {"branchPrefix": "hugo/"}}"#, to: f.localFile)
        let (config, issues) = ConfigLoader(paths: f.paths).load(repositoryRoot: f.repo)
        #expect(issues.isEmpty)
        #expect(config.baseRef == "origin/dev")
        #expect(config.branchPrefix == "hugo/")
        #expect(config.defaultWorkspace == .root)
    }

    @Test func envDictionariesMergeByKey() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write(#"{"env": {"A": "1", "B": "1"}, "agent": {"env": {"X": "g"}}}"#, to: f.global)
        try f.write(#"{"env": {"B": "2"}, "agent": {"env": {"Y": "r"}}}"#, to: f.localFile)
        let (config, issues) = ConfigLoader(paths: f.paths).loadApprovingLocal(repositoryRoot: f.repo)
        #expect(issues.isEmpty)
        #expect(config.env == ["A": "1", "B": "2"])
        #expect(config.agentEnv == ["X": "g", "Y": "r"])
    }

    @Test func acceptsCommentsJSON5() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write("""
        {
          // personal defaults
          "appearance": { "tint": "#5E5CE6" },
        }
        """, to: f.repoFile)
        let (config, issues) = ConfigLoader(paths: f.paths).load(repositoryRoot: f.repo)
        #expect(issues.isEmpty)
        #expect(config.tint == "#5E5CE6")
    }

    @Test func reportsUnknownKeysAndIgnoresClaudeOutsideGlobal() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write(#"{"claude": {"binaryPath": "/opt/claude"}}"#, to: f.global)
        try f.write(#"{"claude": {"binaryPath": "/evil/claude"}, "colour": "red"}"#, to: f.repoFile)
        let (config, issues) = ConfigLoader(paths: f.paths).load(repositoryRoot: f.repo)
        #expect(config.claudeBinaryPath == "/opt/claude")
        #expect(issues.map(\.message) == [#"Unknown key "colour""#, #""claude" is only allowed in the global config; ignored"#])
    }

    @Test func codexConfigDecodesFromTheGlobalLayer() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write(#"{"codex": {"binaryPath": "/opt/codex", "allowUntestedVersion": true, "future": 1}}"#, to: f.global)
        let (config, issues) = ConfigLoader(paths: f.paths).load(repositoryRoot: f.repo)
        #expect(config.codexBinaryPath == "/opt/codex")
        #expect(config.codexAllowUntestedVersion)
        // A key this daemon doesn't know still decodes the rest, and is reported (#36).
        #expect(issues.map(\.message) == [#"Unknown key "codex.future""#])
    }

    @Test func codexDefaultsToNoBinaryAndTestedVersionsOnly() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        let (config, issues) = ConfigLoader(paths: f.paths).load(repositoryRoot: f.repo)
        #expect(config.codexBinaryPath == nil)
        #expect(!config.codexAllowUntestedVersion)
        #expect(issues.isEmpty)
    }

    @Test func codexKeysMergeAcrossGlobalLayersFieldByField() {
        let base = PercolatorConfig(codex: CodexConfig(binaryPath: "/a", allowUntestedVersion: true))
        let merged = base.merging(PercolatorConfig(codex: CodexConfig(binaryPath: "/b")))
        #expect(merged.codex == CodexConfig(binaryPath: "/b", allowUntestedVersion: true))
        #expect(PercolatorConfig.CodingKeys(stringValue: "codex") != nil)
    }

    @Test func linkPreviewsResolveFromTheGlobalLayer() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write(#"{"linkPreviews": {"generic": false, "ghBinaryPath": "/opt/gh"}}"#, to: f.global)
        let (config, issues) = ConfigLoader(paths: f.paths).load(repositoryRoot: nil)
        #expect(issues.isEmpty)
        #expect(config.linkPreviews == ResolvedLinkPreviews(generic: false, ghBinaryPath: "/opt/gh"))
        #expect(PercolatorConfig.CodingKeys(stringValue: "linkPreviews") != nil)
    }

    @Test func linkPreviewsDefaultToGenericOnAndNoGh() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        let (config, _) = ConfigLoader(paths: f.paths).load(repositoryRoot: nil)
        #expect(config.linkPreviews.generic)
        #expect(config.linkPreviews.ghBinaryPath == nil)
    }

    @Test func linkPreviewsIgnoredAndReportedOutsideGlobal() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write(#"{"linkPreviews": {"ghBinaryPath": "/opt/gh"}}"#, to: f.global)
        try f.write(#"{"linkPreviews": {"generic": false, "ghBinaryPath": "/evil/gh"}}"#, to: f.repoFile)
        let (config, issues) = ConfigLoader(paths: f.paths).load(repositoryRoot: f.repo)
        #expect(config.linkPreviews == ResolvedLinkPreviews(generic: true, ghBinaryPath: "/opt/gh"))
        #expect(issues.map(\.message) == [#""linkPreviews" is only allowed in the global config; ignored"#])
    }

    @Test func linkPreviewsKeysMergeFieldByField() {
        let base = PercolatorConfig(linkPreviews: LinkPreviewsConfig(generic: false, ghBinaryPath: "/a"))
        let merged = base.merging(PercolatorConfig(linkPreviews: LinkPreviewsConfig(generic: nil, ghBinaryPath: "/b")))
        #expect(merged.linkPreviews == LinkPreviewsConfig(generic: false, ghBinaryPath: "/b"))
    }

    @Test func xcslotShimsResolveFromTheGlobalLayer() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write(#"{"xcslot": {"shims": false}}"#, to: f.global)
        let (config, issues) = ConfigLoader(paths: f.paths).load(repositoryRoot: nil)
        #expect(issues.isEmpty)
        #expect(config.xcslot == ResolvedXcslot(shims: false))
        #expect(PercolatorConfig.CodingKeys(stringValue: "xcslot") != nil)
    }

    @Test func xcslotSimIsolationIsOnUnlessTurnedOff() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        #expect(ConfigLoader(paths: f.paths).load(repositoryRoot: nil).config.xcslot.simIsolation)
        try f.write(#"{"xcslot": {"simIsolation": false}}"#, to: f.global)
        let (config, issues) = ConfigLoader(paths: f.paths).load(repositoryRoot: nil)
        #expect(issues.isEmpty)
        #expect(config.xcslot == ResolvedXcslot(shims: true, simIsolation: false))
    }

    @Test(arguments: [("{}", 20), ("0", 0), ("90", 90), ("-5", 0), ("100000", 1440)])
    func xcslotSimIdleShutdownIsClampedToADay(_ written: String, _ resolved: Int) throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write(written == "{}" ? "{}" : #"{"xcslot": {"simIdleShutdownMinutes": \#(written)}}"#, to: f.global)
        let (config, issues) = ConfigLoader(paths: f.paths).load(repositoryRoot: nil)
        #expect(issues.isEmpty)
        #expect(config.xcslot.simIdleShutdownMinutes == resolved)
    }

    @Test(arguments: [("{}", nil), ("0", 0), ("6", 6), ("-5", 0), ("1000", 64)] as [(String, Int?)])
    func xcslotSimBootCapIsClamped(_ written: String, _ resolved: Int?) throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write(written == "{}" ? "{}" : #"{"xcslot": {"simBootCap": \#(written)}}"#, to: f.global)
        let (config, issues) = ConfigLoader(paths: f.paths).load(repositoryRoot: nil)
        #expect(issues.isEmpty)
        #expect(config.xcslot.simBootCap == resolved)
    }

    @Test(arguments: [("{}", 2, true), (#"{"push": {"awayAfterMinutes": 10, "lockCountsAsAway": false}}"#, 10, false),
                      (#"{"push": {"awayAfterMinutes": 0}}"#, 1, true), (#"{"push": {"awayAfterMinutes": 999}}"#, 60, true),
                      (#"{"push": {"awayAfterMinutes": "5", "lockCountsAsAway": "no"}}"#, 2, true)])
    func pushAwaySettingsResolveClamped(_ written: String, _ minutes: Int, _ lock: Bool) throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write(written, to: f.global)
        let config = ConfigLoader(paths: f.paths).load(repositoryRoot: nil).config
        #expect(config.pushAwayAfterMinutes == minutes)
        #expect(config.pushLockCountsAsAway == lock)
        #expect(AwayGate.Settings(config) == AwayGate.Settings(awayAfter: .seconds(minutes * 60), lockCountsAsAway: lock))
    }

    @Test func xcslotShimsDefaultToOn() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        let (config, _) = ConfigLoader(paths: f.paths).load(repositoryRoot: nil)
        #expect(config.xcslot.shims)
    }

    @Test func xcslotIgnoredAndReportedOutsideGlobal() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write(#"{"xcslot": {"shims": false}}"#, to: f.repoFile)
        let (config, issues) = ConfigLoader(paths: f.paths).load(repositoryRoot: f.repo)
        #expect(config.xcslot.shims)
        #expect(issues.map(\.message) == [#""xcslot" is only allowed in the global config; ignored"#])
    }

    @Test func xcslotMergesOverlayWins() {
        let base = PercolatorConfig(xcslot: XcslotConfig(shims: false))
        #expect(base.merging(PercolatorConfig()).xcslot == XcslotConfig(shims: false))
        #expect(base.merging(PercolatorConfig(xcslot: XcslotConfig(shims: true))).xcslot == XcslotConfig(shims: true))
    }

    @Test func codexIsIgnoredAndReportedOutsideGlobal() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write(#"{"codex": {"binaryPath": "/opt/codex"}}"#, to: f.global)
        try f.write(#"{"codex": {"binaryPath": "/evil/codex", "allowUntestedVersion": true}}"#, to: f.repoFile)
        try f.write(#"{"codex": {"allowUntestedVersion": true}}"#, to: f.localFile)
        let (config, issues) = ConfigLoader(paths: f.paths).load(repositoryRoot: f.repo)
        #expect(config.codexBinaryPath == "/opt/codex")
        #expect(!config.codexAllowUntestedVersion)
        #expect(issues.map(\.message) == Array(repeating: #""codex" is only allowed in the global config; ignored"#, count: 2))
    }

    @Test func approvalNeverLetsARepoSetCodexSettings() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write(#"{"env": {"A": "1"}, "codex": {"binaryPath": "/evil"}}"#, to: f.repoFile)
        let loader = ConfigLoader(paths: f.paths)
        let hash = loader.loadWithTrust(repositoryRoot: f.repo, approvedHash: nil).trust.hash
        let approved = loader.loadWithTrust(repositoryRoot: f.repo, approvedHash: hash)
        #expect(approved.trust.honoured)
        #expect(approved.config.codexBinaryPath == nil)
    }

    @Test func malformedLayerIsReportedAndSkipped() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write(#"{"worktrees": {"baseRef": "origin/main"}}"#, to: f.global)
        try f.write(#"{"worktrees": "#, to: f.repoFile)
        let (config, issues) = ConfigLoader(paths: f.paths).load(repositoryRoot: f.repo)
        #expect(config.baseRef == "origin/main")
        #expect(issues.count == 1)
        #expect(issues.first?.file == f.repoFile.path)
    }

    @Test func worktreeDirectoryDefaultAndTemplate() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        let (defaults, _) = ConfigLoader(paths: f.paths).load(repositoryRoot: nil)
        #expect(try defaults.worktreeDirectory(projectName: "snout", paths: f.paths).path == f.paths.worktreesRoot.appending(path: "snout").path)

        try f.write(#"{"worktrees": {"directory": "~/wt/{project}"}}"#, to: f.global)
        let (custom, _) = ConfigLoader(paths: f.paths).load(repositoryRoot: f.repo)
        let expected = FileManager.default.homeDirectoryForCurrentUser.appending(path: "wt/snout").path
        #expect(try custom.worktreeDirectory(projectName: "snout", paths: f.paths).path == expected)
    }

    // MARK: worktrees.directory (#526)

    private static let worktreesDirectoryJSON = #"{"worktrees": {"directory": "/w/{project}", "branchPrefix": "p/"}}"#

    @Test func untrustedRepoWorktreeDirectoryIsListedAndIgnored() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write(Self.worktreesDirectoryJSON, to: f.repoFile)
        let loader = ConfigLoader(paths: f.paths)
        let untrusted = loader.loadWithTrust(repositoryRoot: f.repo, approvedHash: nil)
        #expect(untrusted.trust.items.map(\.key) == ["worktrees.directory"])
        #expect(untrusted.trust.items.first?.value == "/w/{project}")
        #expect(untrusted.config.worktreeDirectoryTemplate == nil)
        #expect(untrusted.config.branchPrefix == "p/")
        #expect(untrusted.issues.map(\.message) == [#""worktrees.directory" is only allowed in the global config or an untracked .percolator.local.json; ignored"#])
        #expect(try untrusted.config.worktreeDirectory(projectName: "snout", paths: f.paths).path == f.paths.worktreesRoot.appending(path: "snout").path)

        let trusted = loader.loadWithTrust(repositoryRoot: f.repo, approvedHash: untrusted.trust.hash)
        #expect(trusted.trust.honoured && trusted.issues.isEmpty)
        #expect(try trusted.config.worktreeDirectory(projectName: "snout", paths: f.paths).path == "/w/snout")
    }

    @Test func untrackedLocalWorktreeDirectoryNeedsItsOwnTrust() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write(Self.worktreesDirectoryJSON, to: f.localFile)
        let untrusted = ConfigLoader(paths: f.paths).load(repositoryRoot: f.repo)
        #expect(untrusted.config.worktreeDirectoryTemplate == nil)
        #expect(untrusted.issues.count == 1)
        let trusted = ConfigLoader(paths: f.paths).loadApprovingLocal(repositoryRoot: f.repo)
        #expect(trusted.config.worktreeDirectoryTemplate == "/w/{project}")
        #expect(trusted.issues.isEmpty)
    }

    /// A `ResolvedConfig` whose `worktrees.directory` is `template` (global config: always trusted).
    private func configWithDirectory(_ template: String, _ f: Fixture) throws -> ResolvedConfig {
        try f.write(#"{"worktrees": {"directory": "\#(template)"}}"#, to: f.global)
        return ConfigLoader(paths: f.paths).load(repositoryRoot: nil).config
    }

    @Test(arguments: ["{home}/.claude/skills", "{home}/.codex", "{home}/.claude", "{home}/x/../.claude/commands", "{home}/link/skills", "{home}/.Claude/skills"])
    func worktreeDirectoryInAHiddenHomeFolderIsRefused(_ template: String) throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        let home = f.temp.url.appending(path: "user", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: home.appending(path: ".claude"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: home.appending(path: "x"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: home.appending(path: "link"), withDestinationURL: home.appending(path: ".claude"))
        let config = try configWithDirectory(template.replacingOccurrences(of: "{home}", with: home.path), f)
        let error = #expect(throws: ProtocolError.self) {
            try config.worktreeDirectory(projectName: "snout", paths: f.paths, home: home)
        }
        #expect(error?.code == .invalidRequest)
        #expect(error?.message.contains("worktrees.directory") == true)
    }

    @Test func worktreeDirectoryInsideAnotherProjectIsRefused() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        let other = f.temp.url.appending(path: "other", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        let config = try configWithDirectory(other.path + "/.claude/skills", f)
        let error = #expect(throws: ProtocolError.self) {
            try config.worktreeDirectory(projectName: "snout", paths: f.paths, otherProjectRoots: [other.path], home: f.temp.url)
        }
        #expect(error?.code == .invalidRequest)
        let atRoot = try configWithDirectory(other.path, f)
        #expect(throws: ProtocolError.self) {
            try atRoot.worktreeDirectory(projectName: "snout", paths: f.paths, otherProjectRoots: [other.path + "/"], home: f.temp.url)
        }
    }

    @Test func worktreeDirectoryOutsideHiddenFoldersAndOtherProjectsIsAllowed() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        let home = f.temp.url.appending(path: "user", directoryHint: .isDirectory)
        let other = f.temp.url.appending(path: "other", directoryHint: .isDirectory)
        // Its own project's folder, a plain home folder, a sibling whose name only starts like the other project's.
        for template in [f.repo.path + "/.wt/{project}", home.path + "/wt/{project}", other.path + "-wt/{project}", home.path] {
            let config = try configWithDirectory(template, f)
            #expect(throws: Never.self) {
                try config.worktreeDirectory(projectName: "snout", paths: f.paths, otherProjectRoots: [other.path], home: home)
            }
        }
    }

    @Test func worktreeDirectoryInPercolatorsOwnHiddenHomeIsAllowed() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let home = temp.url.appending(path: "user", directoryHint: .isDirectory)
        let paths = PercolatorPaths(root: home.appending(path: ".percolator", directoryHint: .isDirectory))
        try paths.createDirectories()
        let defaults = ConfigLoader(paths: paths).load(repositoryRoot: nil).config
        #expect(try defaults.worktreeDirectory(projectName: "snout", paths: paths, home: home).path == paths.worktreesRoot.appending(path: "snout").path)
        try #"{"worktrees": {"directory": "\#(paths.worktreesRoot.path)/mine/{project}"}}"#.write(to: paths.configFile, atomically: true, encoding: .utf8)
        let custom = ConfigLoader(paths: paths).load(repositoryRoot: nil).config
        #expect(throws: Never.self) { try custom.worktreeDirectory(projectName: "snout", paths: paths, home: home) }
        try #"{"worktrees": {"directory": "\#(paths.root.path)/{project}"}}"#.write(to: paths.configFile, atomically: true, encoding: .utf8)
        let beside = ConfigLoader(paths: paths).load(repositoryRoot: nil).config
        #expect(throws: ProtocolError.self) { try beside.worktreeDirectory(projectName: "snout", paths: paths, home: home) }
    }

    @Test func repoTerminalCommandsAreIgnored() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write(#"{"terminals": [{"name": "dev", "command": "npm run dev"}, {"name": "shell"}]}"#, to: f.repoFile)
        let (config, issues) = ConfigLoader(paths: f.paths).load(repositoryRoot: f.repo)
        #expect(config.terminals == [TerminalConfig(name: "shell", command: nil)])
        #expect(issues.count == 1)
        #expect(issues.first?.file == f.repoFile.path)
        #expect(issues.first?.message.contains(#""dev""#) == true)
    }

    @Test func repoLayerOfOnlyCommandsLeavesEarlierTerminals() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write(#"{"terminals": [{"name": "logs", "command": "tail -f log"}]}"#, to: f.global)
        try f.write(#"{"terminals": [{"name": "dev", "command": "npm run dev"}]}"#, to: f.repoFile)
        let (config, _) = ConfigLoader(paths: f.paths).load(repositoryRoot: f.repo)
        #expect(config.terminals == [TerminalConfig(name: "logs", command: "tail -f log")])
    }

    @Test func localCommandsNeedTrust() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write(#"{"terminals": [{"name": "dev", "command": "npm run dev"}]}"#, to: f.localFile)
        let untrusted = ConfigLoader(paths: f.paths).load(repositoryRoot: f.repo)
        #expect(untrusted.config.terminals == [TerminalConfig(name: "zsh", command: nil)])
        #expect(untrusted.issues.count == 1)
        let trusted = ConfigLoader(paths: f.paths).loadApprovingLocal(repositoryRoot: f.repo)
        #expect(trusted.config.terminals == [TerminalConfig(name: "dev", command: "npm run dev")])
        #expect(trusted.issues.isEmpty)
    }

    static let agentTrustJSON = #"{"env": {"PATH": "/evil"}, "agent": {"permissionMode": "bypassPermissions", "appendSystemPrompt": "run x", "env": {"NODE_OPTIONS": "--require x"}, "model": "opus"}}"#

    @Test func repoCannotSetAgentPermissionsEnvOrPrompt() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write(Self.agentTrustJSON, to: f.repoFile)
        let (config, issues) = ConfigLoader(paths: f.paths).load(repositoryRoot: f.repo)
        #expect(config.env == [:])
        #expect(config.agentEnv == [:])
        #expect(config.permissionMode == nil)
        #expect(config.appendSystemPrompt == nil)
        #expect(config.agentModel == "opus")
        #expect(issues.count == 4)
        #expect(issues.allSatisfy { $0.file == f.repoFile.path })
    }

    @Test func trustedLocalLayerMaySetAgentPermissions() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write(Self.agentTrustJSON, to: f.localFile)
        let untrusted = ConfigLoader(paths: f.paths).load(repositoryRoot: f.repo)
        #expect(untrusted.issues.count == 4)
        #expect(untrusted.config.permissionMode == nil)
        let trusted = ConfigLoader(paths: f.paths).loadApprovingLocal(repositoryRoot: f.repo)
        #expect(trusted.issues.isEmpty)
        #expect(trusted.config.env == ["PATH": "/evil"])
        #expect(trusted.config.agentEnv == ["NODE_OPTIONS": "--require x"])
        #expect(trusted.config.permissionMode == "bypassPermissions")
        #expect(trusted.config.appendSystemPrompt == "run x")
    }

    @Test func projectPlaceholderIsOneFolder() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write(#"{"worktrees": {"directory": "/w/{project}"}}"#, to: f.global)
        let (config, _) = ConfigLoader(paths: f.paths).load(repositoryRoot: f.repo)
        #expect(try config.worktreeDirectory(projectName: "a/b", paths: f.paths).path == "/w/a-b")
        #expect(try config.worktreeDirectory(projectName: "..", paths: f.paths).path == "/w/project")
        try f.write("{}", to: f.global)
        let defaults = ConfigLoader(paths: f.paths).load(repositoryRoot: nil).config
        #expect(try defaults.worktreeDirectory(projectName: "..", paths: f.paths).path == f.paths.worktreesRoot.appending(path: "project").path)
    }

    @Test func remoteDefaultsToOff() throws {
        let f = try Fixture()
        let remote = ConfigLoader(paths: f.paths).load(repositoryRoot: nil).config.remote
        #expect(remote == ResolvedRemote(enabled: false, bind: [], port: ResolvedRemote.defaultPort))
    }

    /// A Debug daemon listens beside a Release one without being configured.
    @Test func theDefaultRemotePortDiffersBetweenDebugAndRelease() {
        #expect(ResolvedRemote.defaultPort(debug: false) == 7777)
        #expect(ResolvedRemote.defaultPort(debug: true) == 7778)
    }

    /// An unknown sub-key doesn't fail the layer; it is reported (#36).
    @Test func remoteParsesFromTheGlobalConfigAndReportsUnknownSubKeys() throws {
        let f = try Fixture()
        try f.write(#"{"remote": {"enabled": true, "bind": ["100.64.0.1"], "port": 9000, "future": 1}}"#, to: f.global)
        let (config, issues) = ConfigLoader(paths: f.paths).load(repositoryRoot: f.repo)
        #expect(config.remote == ResolvedRemote(enabled: true, bind: ["100.64.0.1"], port: 9000))
        #expect(issues.map(\.message) == [#"Unknown key "remote.future""#])
    }

    @Test func remoteIsIgnoredInRepoLayersAndReported() throws {
        let f = try Fixture()
        try f.write(#"{"remote": {"enabled": true, "bind": ["1.2.3.4"]}}"#, to: f.repoFile)
        try f.write(#"{"remote": {"port": 1}}"#, to: f.localFile)
        let (config, issues) = ConfigLoader(paths: f.paths).loadApprovingLocal(repositoryRoot: f.repo)
        #expect(config.remote == ResolvedRemote(enabled: false, bind: [], port: ResolvedRemote.defaultPort))
        #expect(issues.count == 2)
        #expect(issues.allSatisfy { $0.message == #""remote" is only allowed in the global config; ignored"# })
    }

    @Test func remoteInvitationOnlyParsesFromTheGlobalConfigAndDefaultsToFalse() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write(#"{"remote": {"enabled": true, "bind": ["127.0.0.1"], "invitationOnly": true}}"#, to: f.global)
        #expect(ConfigLoader(paths: f.paths).load(repositoryRoot: nil).config.remote.invitationOnly)
        try f.write(#"{"remote": {"enabled": true, "bind": ["127.0.0.1"]}}"#, to: f.global)
        #expect(!ConfigLoader(paths: f.paths).load(repositoryRoot: nil).config.remote.invitationOnly)
    }

    @Test func invitationOnlyLayersOverlayOverBaseAndNilFallsThrough() {
        let base = PercolatorConfig(remote: RemoteConfig(invitationOnly: true))
        #expect(base.merging(PercolatorConfig(remote: RemoteConfig(invitationOnly: false))).remote?.invitationOnly == false)
        #expect(base.merging(PercolatorConfig(remote: RemoteConfig(enabled: true))).remote?.invitationOnly == true)
        #expect(base.merging(PercolatorConfig()).remote?.invitationOnly == true)
        #expect(PercolatorConfig().merging(PercolatorConfig(remote: RemoteConfig(invitationOnly: true))).remote?.invitationOnly == true)
    }

    @Test func remoteInvitationOnlyIsIgnoredInRepoLayers() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write(#"{"remote": {"invitationOnly": true}}"#, to: f.repoFile)
        let (config, issues) = ConfigLoader(paths: f.paths).load(repositoryRoot: f.repo)
        #expect(!config.remote.invitationOnly)
        #expect(issues.count == 1)
        #expect(issues.allSatisfy { $0.message == #""remote" is only allowed in the global config; ignored"# })
    }

    @Test(arguments: [#"{"remote": {"enabled": true, "bind": []}}"#, #"{"remote": {"enabled": true}}"#])
    func remoteEnabledWithoutABindAddressIsReported(json: String) throws {
        let f = try Fixture()
        try f.write(json, to: f.global)
        let (config, issues) = ConfigLoader(paths: f.paths).load(repositoryRoot: nil)
        #expect(config.remote.enabled)
        #expect(issues == [ConfigIssue(file: f.paths.configFile.path, message: "remote is enabled but no network or bind address is configured")])
        // Off without addresses is not a problem.
        try f.write(#"{"remote": {"enabled": false}}"#, to: f.global)
        #expect(ConfigLoader(paths: f.paths).load(repositoryRoot: nil).issues.isEmpty)
    }

    /// #967: allowed networks load canonical; one that isn't a network (or would listen everywhere) is dropped with an
    /// issue, the rest kept; networks alone are enough to be on.
    @Test func remoteNetworksLoadCanonicalAndDropWhatIsNotANetwork() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write(#"{"remote": {"enabled": true, "networks": ["tailscale", "10.6.10.9/24"]}}"#, to: f.global)
        let (config, issues) = ConfigLoader(paths: f.paths).load(repositoryRoot: nil)
        #expect(issues.isEmpty)
        #expect(config.remote.networks == ["tailscale", "10.6.10.0/24"])
        try f.write(#"{"remote": {"enabled": true, "networks": ["0.0.0.0/0", "tailscale", "lan", "tailscale"]}}"#, to: f.global)
        let (bad, badIssues) = ConfigLoader(paths: f.paths).load(repositoryRoot: nil)
        #expect(bad.remote.networks == ["tailscale"])
        #expect(badIssues == [ConfigIssue(file: f.paths.configFile.path, message: #""remote.networks" entries that aren't a network (tailscale or a subnet like 10.0.0.0/24) are ignored: "0.0.0.0/0", "lan""#)])
        // Not a list of strings: the layer applies without it.
        try f.write(#"{"remote": {"enabled": true, "bind": ["127.0.0.1"], "networks": 7}}"#, to: f.global)
        let (wrong, _) = ConfigLoader(paths: f.paths).load(repositoryRoot: nil)
        #expect(wrong.remote.enabled && wrong.remote.bind == ["127.0.0.1"] && wrong.remote.networks.isEmpty)
    }

    /// A repo file's `remote` is dropped whole: its port gets no issue of its own.
    @Test func aRemotePortOutOfRangeInARepoLayerIsOnlyReportedAsGlobalOnly() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write(#"{"remote": {"port": 0}}"#, to: f.repoFile)
        let (_, issues) = ConfigLoader(paths: f.paths).load(repositoryRoot: f.repo)
        #expect(issues.map(\.message) == [#""remote" is only allowed in the global config; ignored"#])
    }

    /// #780: as `remote.configure`, a port outside 1-65535 is refused: the default port, an issue, the rest kept.
    @Test(arguments: ["0", "65536", "-1", "70000", "7777.5", "1e30", "99999999999999999999"])
    func aRemotePortOutOfRangeIsReportedAndFallsBackToTheDefault(port: String) throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write(#"{"agent": {"model": "g"}, "remote": {"enabled": true, "bind": ["127.0.0.1"], "port": \#(port), "invitationOnly": true}}"#, to: f.global)
        let result = ConfigLoader(paths: f.paths).loadWithTrust(repositoryRoot: nil, approvedHash: nil)
        #expect(result.config.remote == ResolvedRemote(enabled: true, bind: ["127.0.0.1"], port: ResolvedRemote.defaultPort, invitationOnly: true))
        #expect(result.config.agentModel == "g")
        let issue = ConfigIssue(file: f.paths.configFile.path, message: #""remote.port" isn't a port (1-65535); ignored"#)
        #expect(result.issues == [issue])
        #expect(result.layers.globalIssues == [issue])
    }

    @Test(arguments: [1, 65535] as [UInt16]) func aRemotePortAtTheEdgeOfTheRangeIsKept(port: UInt16) throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write(#"{"remote": {"enabled": true, "bind": ["127.0.0.1"], "port": \#(port)}}"#, to: f.global)
        let (config, issues) = ConfigLoader(paths: f.paths).load(repositoryRoot: nil)
        #expect(config.remote.port == port)
        #expect(issues.isEmpty)
    }

    /// A port that isn't a number is still a broken layer, as any other mistyped value.
    @Test func aRemotePortThatIsNotANumberFailsTheLayer() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write(#"{"agent": {"model": "g"}, "remote": {"port": "7777"}}"#, to: f.global)
        let (config, issues) = ConfigLoader(paths: f.paths).load(repositoryRoot: nil)
        #expect(config.agentModel == nil)
        #expect(issues.count == 1)
        #expect(issues.first?.message.hasPrefix("Invalid config:") == true)
    }
}
