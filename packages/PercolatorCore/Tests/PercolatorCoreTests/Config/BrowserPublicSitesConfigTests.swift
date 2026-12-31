import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// `browser.publicSites` (#962) is retired (#1240): an older global config with any value reads without an issue and the
/// rest of its layer applies. `browser` stays global only.
@Suite(.timeLimit(.minutes(1))) final class BrowserPublicSitesConfigTests {
    let temp: TempDir
    let paths: PercolatorPaths

    init() throws {
        temp = try TempDir()
        paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        try paths.createRoot()
    }

    deinit { temp.remove() }

    @Test(arguments: [
        #"{"browser":{}}"#, #"{"browser":{"publicSites":"allow"}}"#, #"{"browser":{"publicSites":"ask"}}"#,
        #"{"browser":{"publicSites":null}}"#, #"{"browser":{"publicSites":"yes"}}"#, #"{"browser":{"publicSites":false}}"#,
        #"{"browser":"allow"}"#,
    ])
    func anyLeftoverValueIsIgnoredWithoutAnIssue(_ browser: String) throws {
        let json = String(browser.dropLast()) + #","sessions":{"spawnBudget":7}}"#
        try Data(json.utf8).write(to: paths.configFile)
        let loaded = ConfigLoader(paths: paths).load(repositoryRoot: nil)
        #expect(loaded.issues.isEmpty, "\(loaded.issues)")
        #expect(loaded.config.maxLiveChildren == 7, "the rest of the layer applies")
    }

    /// #1675: unset = Automatic, 0 = no limit.
    @Test(arguments: [("0", 0, 0), ("6", 6, 0), ("-5", 0, 0), ("1000", 256, 0), ("null", nil, 0), ("\"8\"", nil, 1), ("true", nil, 1), ("2.5", nil, 1)]
        as [(String, Int?, Int)])
    func memoryLimitIsAClampedWholeNumber(_ value: String, limit: Int?, issues: Int) throws {
        try Data(#"{"browser":{"memoryLimitGB":\#(value),"sleepTabs":false}}"#.utf8).write(to: paths.configFile)
        let loaded = ConfigLoader(paths: paths).load(repositoryRoot: nil)
        #expect(loaded.config.browserMemoryLimitGB == limit)
        #expect(!loaded.config.browserSleepTabs, "the rest of the table applies")
        #expect(loaded.issues.map(\.message) == Array(repeating: ConfigLoader.memoryLimitInvalid, count: issues))
    }

    /// #1707.
    @Test(arguments: [("true", true, 0), ("false", false, 0), ("null", true, 0), ("\"no\"", true, 1), ("1", true, 1)])
    func issueSectionIsABoolAndOnByDefault(_ value: String, isOn: Bool, issues: Int) throws {
        try Data(#"{"browser":{"issueSection":\#(value)}}"#.utf8).write(to: paths.configFile)
        let loaded = ConfigLoader(paths: paths).load(repositoryRoot: nil)
        #expect(loaded.config.browserIssueSection == isOn)
        #expect(loaded.issues.map(\.message) == Array(repeating: ConfigLoader.issueSectionInvalid, count: issues))
    }

    /// #1666.
    @Test(arguments: [("true", true, 0), ("false", false, 0), ("null", true, 0), ("\"no\"", true, 1), ("1", true, 1)])
    func sleepTabsIsABoolAndOnByDefault(_ value: String, isOn: Bool, issues: Int) throws {
        try Data(#"{"browser":{"sleepTabs":\#(value)}}"#.utf8).write(to: paths.configFile)
        let loaded = ConfigLoader(paths: paths).load(repositoryRoot: nil)
        #expect(loaded.config.browserSleepTabs == isOn)
        #expect(loaded.issues.map(\.message) == Array(repeating: ConfigLoader.sleepTabsInvalid, count: issues))
    }

    @Test(arguments: [ConfigLoader.repositoryFileName, ConfigLoader.localFileName])
    func aRepositoryFileStillCannotHoldIt(_ name: String) throws {
        let repository = temp.url.appending(path: "repo", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: repository, withIntermediateDirectories: true)
        try Data(#"{"browser":{"publicSites":"allow"}}"#.utf8).write(to: repository.appending(path: name))
        let loaded = ConfigLoader(paths: paths).load(repositoryRoot: repository)
        #expect(loaded.issues.contains { $0.message.contains(#""browser" is only allowed in the global config"#) })
    }
}
