import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// `disk.disposable` (#801): project layers only, each rule checked at load.
@Suite(.timeLimit(.minutes(1))) struct DisposableConfigTests {
    private func load(global: String? = nil, repo: String? = nil, local: String? = nil) throws -> (ResolvedConfig, [ConfigIssue]) {
        let temp = try TempDir()
        defer { temp.remove() }
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        try paths.createDirectories()
        let root = temp.url.appending(path: "repo", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        if let global { try global.write(to: paths.configFile, atomically: true, encoding: .utf8) }
        if let repo { try repo.write(to: root.appending(path: ".percolator.json"), atomically: true, encoding: .utf8) }
        if let local { try local.write(to: root.appending(path: ".percolator.local.json"), atomically: true, encoding: .utf8) }
        return ConfigLoader(paths: paths).load(repositoryRoot: root, localLayer: .person(approvedHash: nil))
    }

    @Test func unsetIsNoRules() throws {
        let (config, issues) = try load()
        #expect(issues.isEmpty)
        #expect(config.disposable.isEmpty)
    }

    @Test func sharedRulesApplyAndTheLocalListReplacesThem() throws {
        let shared = #"{"disk": {"disposable": [{"glob": ".build/results/*", "keep": 5}]}}"#
        let (config, issues) = try load(repo: shared)
        #expect(issues.isEmpty)
        #expect(config.disposable == [DisposableRule(glob: ".build/results/*", keep: 5)])

        let (replaced, _) = try load(repo: shared, local: #"{"disk": {"disposable": [{"glob": "tmp/*", "olderThanDays": 3}]}}"#)
        #expect(replaced.disposable == [DisposableRule(glob: "tmp/*", olderThanDays: 3)])
        let (emptied, _) = try load(repo: shared, local: #"{"disk": {"disposable": []}}"#)
        #expect(emptied.disposable.isEmpty)
    }

    @Test func theGlobalConfigCantDeclareDisposablePaths() throws {
        let (config, issues) = try load(global: #"{"disk": {"disposable": [{"glob": "tmp/*", "keep": 1}]}}"#)
        #expect(config.disposable.isEmpty)
        #expect(issues.map(\.message) == [#""disk.disposable" is only allowed in a project's config; ignored"#])
    }

    @Test func refusedRulesAreDroppedWithAnIssueAndTheRestApply() throws {
        let (config, issues) = try load(repo: #"""
        {"disk": {"disposable": [
          {"glob": "../up", "keep": 1},
          {"glob": "a/../b", "keep": 1},
          {"glob": "/abs", "keep": 1},
          {"glob": "~/home", "keep": 1},
          {"glob": "  ", "keep": 1},
          {"glob": "./.", "keep": 1},
          {"glob": "all/*"},
          {"glob": "neg/*", "keep": -1},
          {"glob": "negdays/*", "olderThanDays": -2},
          {"glob": "ok/*", "keep": 0, "olderThanDays": 1},
          {"glob": "zero/*", "keep": 0},
          {"glob": "now/*", "olderThanDays": 0},
          {"glob": "both/*", "keep": 0, "olderThanDays": 0}
        ]}}
        """#)
        #expect(config.disposable == [DisposableRule(glob: "ok/*", keep: 0, olderThanDays: 1)])
        #expect(issues.count == 12)
        #expect(issues.map(\.message).contains(
            #""disk.disposable[10]" "zero/*" would delete every match (needs keep >= 1 or olderThanDays >= 1); ignored"#
        ))
        #expect(issues.map(\.message).contains(#""disk.disposable[0]" "../up" climbs out with ".."; ignored"#))
        #expect(issues.map(\.message).contains(#""disk.disposable[2]" "/abs" isn't relative; ignored"#))
        #expect(issues.map(\.message).contains(#""disk.disposable[6]" "all/*" needs keep or olderThanDays; ignored"#))
    }

    @Test func rulesPastTheCapAreIgnored() throws {
        let rules = (0..<(DisposableRule.maxRules + 2)).map { #"{"glob": "r\#($0)/*", "keep": 1}"# }.joined(separator: ",")
        let (config, issues) = try load(repo: #"{"disk": {"disposable": [\#(rules)]}}"#)
        #expect(config.disposable.count == DisposableRule.maxRules)
        #expect(issues.count == 1)
    }

    @Test func anUnknownRuleKeyIsReported() throws {
        let (config, issues) = try load(repo: #"{"disk": {"disposable": [{"glob": "a/*", "keep": 1, "maxAge": 3}], "budget": 1}}"#)
        #expect(Set(issues.map(\.message)) == [#"Unknown key "disk.budget""#, #"Unknown key "disk.disposable[0].maxAge""#])
        #expect(config.disposable == [DisposableRule(glob: "a/*", keep: 1)])
    }
}
