import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// `browser.publicSites` (#962): global only, and anything unreadable asks.
@Suite(.timeLimit(.minutes(1))) final class BrowserPublicSitesConfigTests {
    let temp: TempDir
    let paths: PercolatorPaths

    init() throws {
        temp = try TempDir()
        paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        try paths.createRoot()
    }

    deinit { temp.remove() }

    private func resolved(global: String?) throws -> BrowserPublicSites {
        if let global { try Data(global.utf8).write(to: paths.configFile) }
        return ConfigLoader(paths: paths).load(repositoryRoot: nil).config.browserPublicSites
    }

    @Test(arguments: [nil, "{}", #"{"browser":{}}"#, #"{"browser":{"publicSites":"allow"}}"#, #"{"browser":{"publicSites":null}}"#])
    func allowsByDefault(_ global: String?) throws {
        #expect(try resolved(global: global) == .allow)
    }

    @Test(arguments: [
        #"{"browser":{"publicSites":"ask"}}"#, #"{"browser":{"publicSites":"Allow"}}"#, #"{"browser":{"publicSites":false}}"#,
        #"{"browser":"allow"}"#, #"{"browser":{"publicSites":"ask"},}}"#, "not json",
    ])
    func asksForAskAnInvalidValueOrABrokenFile(_ global: String) throws {
        #expect(try resolved(global: global) == .ask)
    }

    @Test func anInvalidValueKeepsTheRestOfTheLayerAndIsReported() throws {
        try Data(#"{"browser":{"publicSites":"yes"},"sessions":{"spawnBudget":7}}"#.utf8).write(to: paths.configFile)
        let loaded = ConfigLoader(paths: paths).load(repositoryRoot: nil)
        #expect(loaded.config.maxLiveChildren == 7, "an older spawnBudget stands in for the unset cap")
        #expect(loaded.issues.contains { $0.message.contains("browser.publicSites") })
    }

    @Test(arguments: [ConfigLoader.repositoryFileName, ConfigLoader.localFileName])
    func anInvalidRepositoryValueIsReportedAsIgnoredNotAsAsking(_ name: String) throws {
        let repository = temp.url.appending(path: "repo", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: repository, withIntermediateDirectories: true)
        try Data(#"{"browser":{"publicSites":"yes"}}"#.utf8).write(to: repository.appending(path: name))
        let loaded = ConfigLoader(paths: paths).load(repositoryRoot: repository)
        #expect(loaded.config.browserPublicSites == .allow)
        #expect(!loaded.issues.contains { $0.message == ConfigLoader.publicSitesInvalid })
    }

    @Test(arguments: [ConfigLoader.repositoryFileName, ConfigLoader.localFileName])
    func aRepositoryFileCannotSetIt(_ name: String) throws {
        try Data(#"{"browser":{"publicSites":"ask"}}"#.utf8).write(to: paths.configFile)
        let repository = temp.url.appending(path: "repo", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: repository, withIntermediateDirectories: true)
        try Data(#"{"browser":{"publicSites":"allow"}}"#.utf8).write(to: repository.appending(path: name))
        let loaded = ConfigLoader(paths: paths).load(repositoryRoot: repository)
        #expect(loaded.config.browserPublicSites == .ask)
        #expect(loaded.issues.contains { $0.message.contains(#""browser" is only allowed in the global config"#) })
    }
}
