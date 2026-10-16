import Foundation
import Testing
@testable import PercolatorCore

@Suite struct ConfigTests {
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
        #expect(config.tint == "#B3122E")
        #expect(config.terminals == [TerminalConfig(name: "zsh", command: nil)])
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
        let (config, issues) = ConfigLoader(paths: f.paths).load(repositoryRoot: f.repo, trustsLocalLayer: true)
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
        #expect(defaults.worktreeDirectory(projectName: "snout", paths: f.paths).path == f.paths.worktreesRoot.appending(path: "snout").path)

        try f.write(#"{"worktrees": {"directory": "~/wt/{project}"}}"#, to: f.repoFile)
        let (custom, _) = ConfigLoader(paths: f.paths).load(repositoryRoot: f.repo)
        let expected = FileManager.default.homeDirectoryForCurrentUser.appending(path: "wt/snout").path
        #expect(custom.worktreeDirectory(projectName: "snout", paths: f.paths).path == expected)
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
        let trusted = ConfigLoader(paths: f.paths).load(repositoryRoot: f.repo, trustsLocalLayer: true)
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
        let trusted = ConfigLoader(paths: f.paths).load(repositoryRoot: f.repo, trustsLocalLayer: true)
        #expect(trusted.issues.isEmpty)
        #expect(trusted.config.env == ["PATH": "/evil"])
        #expect(trusted.config.agentEnv == ["NODE_OPTIONS": "--require x"])
        #expect(trusted.config.permissionMode == "bypassPermissions")
        #expect(trusted.config.appendSystemPrompt == "run x")
    }

    @Test func projectPlaceholderIsOneFolder() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write(#"{"worktrees": {"directory": "/w/{project}"}}"#, to: f.repoFile)
        let (config, _) = ConfigLoader(paths: f.paths).load(repositoryRoot: f.repo)
        #expect(config.worktreeDirectory(projectName: "a/b", paths: f.paths).path == "/w/a-b")
        #expect(config.worktreeDirectory(projectName: "..", paths: f.paths).path == "/w/project")
        let defaults = ConfigLoader(paths: f.paths).load(repositoryRoot: nil).config
        #expect(defaults.worktreeDirectory(projectName: "..", paths: f.paths).path == f.paths.worktreesRoot.appending(path: "project").path)
    }
}
