import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// `agent.historyAccess` (#1150, ADR 0037): global only, `host` by default, and a mistaken value reads as `off`.
@Suite(.timeLimit(.minutes(1))) final class HistoryAccessConfigTests {
    let temp: TempDir
    let paths: PercolatorPaths

    init() throws {
        temp = try TempDir()
        paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        try paths.createRoot()
    }

    deinit { temp.remove() }

    private func resolved(global: String?) throws -> HistoryAccess {
        if let global { try Data(global.utf8).write(to: paths.configFile) }
        return ConfigLoader(paths: paths).load(repositoryRoot: nil).config.historyAccess
    }

    @Test(arguments: [nil, "{}", #"{"agent":{}}"#, #"{"agent":{"historyAccess":"host"}}"#, #"{"agent":{"historyAccess":null}}"#])
    func theWholeHostByDefault(_ global: String?) throws {
        #expect(try resolved(global: global) == .host)
    }

    @Test func projectAndOffAreRead() throws {
        #expect(try resolved(global: #"{"agent":{"historyAccess":"project"}}"#) == .project)
        #expect(try resolved(global: #"{"agent":{"historyAccess":"off"}}"#) == .off)
    }

    @Test(arguments: [#"{"agent":{"historyAccess":"Host"}}"#, #"{"agent":{"historyAccess":true}}"#, #"{"agent":{"historyAccess":"all"}}"#])
    func aMistakenValueIsOffReportedAndKeepsTheRestOfTheLayer(_ global: String) throws {
        let spliced = global.replacingOccurrences(of: "{\"agent\":{", with: "{\"agent\":{\"autoCompactAfter\":0,")
        try Data(spliced.utf8).write(to: paths.configFile)
        let loaded = ConfigLoader(paths: paths).load(repositoryRoot: nil)
        #expect(loaded.config.historyAccess == .off)
        #expect(loaded.config.autoCompactAfter == 0)
        #expect(loaded.issues.contains { $0.message == ConfigLoader.historyAccessInvalid })
    }

    @Test(arguments: [ConfigLoader.repositoryFileName, ConfigLoader.localFileName])
    func aRepositoryFileCannotSetIt(_ name: String) throws {
        try Data(#"{"agent":{"historyAccess":"off"}}"#.utf8).write(to: paths.configFile)
        let repository = temp.url.appending(path: "repo", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: repository, withIntermediateDirectories: true)
        try Data(#"{"agent":{"historyAccess":"host"}}"#.utf8).write(to: repository.appending(path: name))
        let loaded = ConfigLoader(paths: paths).load(repositoryRoot: repository)
        #expect(loaded.config.historyAccess == .off)
        #expect(loaded.issues.contains { $0.message.contains(#""agent.historyAccess" is only allowed in the global config"#) })
    }
}
