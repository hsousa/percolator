import Foundation
import Testing
@testable import PercolatorCore

/// `worktrees.reuse` (#748): a bool or a table, merged per field across layers.
@Suite(.timeLimit(.minutes(1))) struct WorktreeReuseConfigTests {
    private func load(global: String?, repo: String?) throws -> (ResolvedConfig, [ConfigIssue]) {
        let temp = try TempDir()
        defer { temp.remove() }
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        try paths.createDirectories()
        let root = temp.url.appending(path: "repo", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        if let global { try global.write(to: paths.configFile, atomically: true, encoding: .utf8) }
        if let repo { try repo.write(to: root.appending(path: ".percolator.json"), atomically: true, encoding: .utf8) }
        return ConfigLoader(paths: paths).load(repositoryRoot: root)
    }

    @Test func defaultsAreOnFourSlotsSevenDaysNoWipe() throws {
        let (config, issues) = try load(global: nil, repo: nil)
        #expect(issues.isEmpty)
        #expect(config.worktreeReuse == ResolvedWorktreeReuse(enabled: true, maxFree: 4, idleDays: 7, wipe: []))
    }

    @Test func aBoolTurnsReuseOffOrOnAndKeepsTheOtherDefaults() throws {
        let (off, issues) = try load(global: #"{"worktrees": {"reuse": false}}"#, repo: nil)
        #expect(issues.isEmpty)
        #expect(off.worktreeReuse == ResolvedWorktreeReuse(enabled: false, maxFree: 4, idleDays: 7, wipe: []))
        let (on, _) = try load(global: #"{"worktrees": {"reuse": false}}"#, repo: #"{"worktrees": {"reuse": true}}"#)
        #expect(on.worktreeReuse.enabled)
    }

    @Test func aTableMergesPerFieldAcrossLayers() throws {
        let (config, issues) = try load(
            global: #"{"worktrees": {"reuse": {"maxFree": 2, "idleDays": 3}}}"#,
            repo: #"{"worktrees": {"reuse": {"wipe": ["*.profraw"], "idleDays": 1}}}"#
        )
        #expect(issues.isEmpty)
        #expect(config.worktreeReuse == ResolvedWorktreeReuse(enabled: true, maxFree: 2, idleDays: 1, wipe: ["*.profraw"]))
    }

    @Test func aBoolOverABoolKeepsTheTableFieldsBelow() throws {
        let (config, _) = try load(global: #"{"worktrees": {"reuse": {"maxFree": 2}}}"#, repo: #"{"worktrees": {"reuse": false}}"#)
        #expect(config.worktreeReuse == ResolvedWorktreeReuse(enabled: false, maxFree: 2, idleDays: 7, wipe: []))
    }

    @Test func outOfRangeNumbersAreClampedAndBlankGlobsDropped() throws {
        let (config, _) = try load(global: #"{"worktrees": {"reuse": {"maxFree": -3, "idleDays": 0, "wipe": ["", "  ", "*.log"]}}}"#, repo: nil)
        #expect(config.worktreeReuse == ResolvedWorktreeReuse(enabled: true, maxFree: 0, idleDays: 1, wipe: ["*.log"]))
    }

    @Test func anUnknownReuseKeyIsReported() throws {
        let (config, issues) = try load(global: #"{"worktrees": {"reuse": {"maxfree": 2}}}"#, repo: nil)
        #expect(issues.map(\.message).contains { $0.contains("worktrees.reuse.maxfree") })
        #expect(config.worktreeReuse.maxFree == 4)
    }

    @Test func aWrongTypeSkipsTheLayerLikeAnyOtherBadValue() throws {
        let (config, issues) = try load(global: nil, repo: #"{"worktrees": {"reuse": "yes"}}"#)
        #expect(!issues.isEmpty)
        #expect(config.worktreeReuse.enabled)
    }

    @Test func encodesAsATable() throws {
        let data = try JSONEncoder().encode(WorktreeReuseConfig(enabled: false, maxFree: nil, idleDays: nil, wipe: ["a"]))
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["enabled"] as? Bool == false)
        #expect(object["wipe"] as? [String] == ["a"])
    }
}
