import Foundation
import Testing
@testable import PercolatorCore

/// `disk.lowSpace` (#803, ADR 0017): global config only, GB, `0` off.
@Suite(.timeLimit(.minutes(1))) struct LowSpaceConfigTests {
    private func load(global: String? = nil, repo: String? = nil) throws -> (ResolvedConfig, [ConfigIssue]) {
        let temp = try TempDir()
        defer { temp.remove() }
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        try paths.createDirectories()
        let root = temp.url.appending(path: "repo", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        if let global { try global.write(to: paths.configFile, atomically: true, encoding: .utf8) }
        if let repo { try repo.write(to: root.appending(path: ".percolator.json"), atomically: true, encoding: .utf8) }
        return ConfigLoader(paths: paths).load(repositoryRoot: repo == nil ? nil : root)
    }

    @Test func unsetIsTheDefault() throws {
        let (config, issues) = try load()
        #expect(issues.isEmpty)
        #expect(config.lowSpaceGB == nil)
    }

    @Test func theGlobalValueApplies() throws {
        let (config, issues) = try load(global: #"{"disk": {"lowSpace": 80}}"#)
        #expect(issues.isEmpty)
        #expect(config.lowSpaceGB == 80)
        let (off, _) = try load(global: #"{"disk": {"lowSpace": 0}}"#)
        #expect(off.lowSpaceGB == 0)
        let (fraction, _) = try load(global: #"{"disk": {"lowSpace": 12.5}}"#)
        #expect(fraction.lowSpaceGB == 12.5)
    }

    @Test func aRepoLayerCantSetIt() throws {
        let (config, issues) = try load(global: #"{"disk": {"lowSpace": 80}}"#, repo: #"{"disk": {"lowSpace": 1}}"#)
        #expect(config.lowSpaceGB == 80)
        #expect(issues.map(\.message) == [#""disk.lowSpace" is only allowed in the global config; ignored"#])
        for raw in ["-1", #""80""#] {
            let (invalid, invalidIssues) = try load(repo: #"{"disk": {"lowSpace": \#(raw)}}"#)
            #expect(invalid.lowSpaceGB == nil)
            #expect(invalidIssues.map(\.message) == [#""disk.lowSpace" is only allowed in the global config; ignored"#])
        }
    }

    @Test func aNegativeOrNonNumberValueIsIgnoredWithAnIssueAndTheRestApplies() throws {
        for raw in ["-1", #""50""#, "true"] {
            let (config, issues) = try load(global: #"{"disk": {"lowSpace": \#(raw)}, "xcslot": {"shims": false}}"#)
            #expect(config.lowSpaceGB == nil)
            #expect(!config.xcslot.shims)
            #expect(issues.map(\.message) == [#""disk.lowSpace" isn't a number of GB >= 0; ignored"#])
        }
    }

    /// `disk.idleBuildHours` (ADR 0080): global only, 24 by default, `0` off.
    @Test func idleBuildHoursDefaultsToADayAndReadsTheGlobalConfigOnly() throws {
        #expect(try load().0.idleBuildHours == 24)
        #expect(try load(global: #"{"disk": {"idleBuildHours": 2.5}}"#).0.idleBuildHours == 2.5)
        #expect(try load(global: #"{"disk": {"idleBuildHours": 0}}"#).0.idleBuildHours == 0)
        for raw in ["1", "-1"] {
            let (config, issues) = try load(repo: #"{"disk": {"idleBuildHours": \#(raw)}}"#)
            #expect(config.idleBuildHours == 24)
            #expect(issues.map(\.message) == [#""disk.idleBuildHours" is only allowed in the global config; ignored"#])
        }
        let (invalid, issues) = try load(global: #"{"disk": {"idleBuildHours": "1", "lowSpace": 80}}"#)
        #expect(invalid.idleBuildHours == 24 && invalid.lowSpaceGB == 80)
        #expect(issues.map(\.message) == [#""disk.idleBuildHours" isn't a number of hours >= 0; ignored"#])
    }

    /// `disk.buildLimit` (ADR 0080): global only, unset = the default share, `0` off.
    @Test func theBuildLimitReadsTheGlobalConfigOnly() throws {
        #expect(try load().0.buildLimitGB == nil)
        #expect(try load(global: #"{"disk": {"buildLimit": 4000}}"#).0.buildLimitGB == 4000)
        #expect(try load(global: #"{"disk": {"buildLimit": 0}}"#).0.buildLimitGB == 0)
        for raw in ["1", "-1"] {
            let (config, issues) = try load(repo: #"{"disk": {"buildLimit": \#(raw)}}"#)
            #expect(config.buildLimitGB == nil)
            #expect(issues.map(\.message) == [#""disk.buildLimit" is only allowed in the global config; ignored"#])
        }
        let (invalid, issues) = try load(global: #"{"disk": {"buildLimit": -5, "lowSpace": 80}}"#)
        #expect(invalid.buildLimitGB == nil && invalid.lowSpaceGB == 80)
        #expect(issues.map(\.message) == [#""disk.buildLimit" isn't a number of GB >= 0; ignored"#])
    }
}
