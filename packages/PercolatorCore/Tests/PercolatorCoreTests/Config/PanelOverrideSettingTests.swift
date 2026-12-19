import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// #1429: `panels.every.<name>` (a host or bundled panel's interval) and `panels.project.<id>.refresh|every.<name>` (a
/// project panel's overrides, kept apart from the host's), global config only, written through `host.setSetting`. Unset
/// removes the key and any table it leaves empty; removing a project removes its table.
@Suite(.timeLimit(.minutes(1))) final class PanelOverrideSettingTests {
    let temp: TempDir
    let paths: PercolatorPaths
    let published = HostSettingsPublished()
    let service: HostSettingsService
    let project = ProjectID(host: HostID(rawValue: "h"), local: "p1")

    init() throws {
        temp = try TempDir()
        paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        try paths.createRoot()
        let published = published
        service = HostSettingsService(
            configFile: paths.configFile, loader: ConfigLoader(paths: paths), setPoolBudget: { _, _ in }, knownPools: { [] },
            publish: { published.append($0) })
    }

    deinit { temp.remove() }

    private func configText() -> String { (try? String(contentsOf: paths.configFile, encoding: .utf8)) ?? "" }

    @Test func anIntervalOverrideWritesTheGlobalLayerAndUnsetRemovesItsTable() async throws {
        try await service.set(HostSettingParams(key: HostSettingKey.panelEvery("my.prs"), value: .int(300)))
        #expect(published.last?.panelEvery == ["my.prs": 300])
        #expect(ConfigLoader(paths: paths).load(repositoryRoot: nil).config.panelEvery == ["my.prs": 300])

        try await service.set(HostSettingParams(key: HostSettingKey.panelEvery("my.prs"), value: .unset))
        #expect(published.last?.panelEvery == nil)
        #expect(!configText().contains("every"))
        #expect(!configText().contains("panels"))
    }

    @Test func aProjectPanelsOverridesStayApartFromTheHostPanelOfTheSameName() async throws {
        try await service.set(HostSettingParams(key: HostSettingKey.panelRefresh("prs"), value: .string("always")))
        try await service.set(HostSettingParams(key: HostSettingKey.projectPanel(project, .refresh, "prs"), value: .string("paused")))
        try await service.set(HostSettingParams(key: HostSettingKey.projectPanel(project, .every, "prs"), value: .int(60)))
        #expect(published.last?.panelRefresh == ["prs": .always])
        #expect(published.last?.projectPanels == ["p1": PanelOverrides(refresh: ["prs": .paused], every: ["prs": 60])])
        let loaded = ConfigLoader(paths: paths).load(repositoryRoot: nil).config
        #expect(loaded.projectPanels == ["p1": PanelOverrides(refresh: ["prs": .paused], every: ["prs": 60])])

        try await service.set(HostSettingParams(key: HostSettingKey.projectPanel(project, .refresh, "prs"), value: .unset))
        try await service.set(HostSettingParams(key: HostSettingKey.projectPanel(project, .every, "prs"), value: .unset))
        #expect(published.last?.projectPanels == nil)
        #expect(!configText().contains("p1"))
        #expect(!configText().contains("projects"))
    }

    @Test func removingAProjectRemovesItsOverridesOnly() async throws {
        let other = ProjectID(host: project.host, local: "p2")
        try await service.set(HostSettingParams(key: HostSettingKey.projectPanel(project, .every, "a"), value: .int(60)))
        try await service.set(HostSettingParams(key: HostSettingKey.projectPanel(other, .every, "a"), value: .int(90)))
        try await service.removeProjectPanels(project)
        #expect(published.last?.projectPanels == ["p2": PanelOverrides(every: ["a": 90])])
        #expect(!configText().contains("p1"))
        // Nothing to remove: no write, no error.
        try await service.removeProjectPanels(ProjectID(host: project.host, local: "gone"))
    }

    @Test func badKeysAndValuesAreRefusedAndNothingIsWritten() async {
        let refused: [(String, HostSettingValue)] = [
            (HostSettingKey.panelEvery("prs"), .int(9)),
            (HostSettingKey.panelEvery("prs"), .int(86_401)),
            (HostSettingKey.panelEvery("prs"), .string("60")),
            (HostSettingKey.panelEvery("a/b"), .int(60)),
            ("panels.every.", .int(60)),
            (HostSettingKey.projectPanel(project, .refresh, "prs"), .string("sometimes")),
            (HostSettingKey.projectPanel(project, .refresh, "prs"), .int(60)),
            (HostSettingKey.projectPanel(project, .every, "prs"), .int(0)),
            (HostSettingKey.projectPanel(project, .every, ".."), .int(60)),
            ("panels.project.p1.refresh.", .string("always")),
            ("panels.project.p1.often.prs", .string("always")),
            ("panels.project..refresh.prs", .string("always")),
        ]
        for (key, value) in refused {
            do {
                try await service.set(HostSettingParams(key: key, value: value))
                Issue.record("\(key) = \(value) was accepted")
            } catch {
                #expect(error.code == .invalidRequest, "\(key): \(error)")
            }
        }
        #expect(!configText().contains("panels"))
    }

    @Test func mistakenEntriesAreDroppedAndReportedAndTheRestApplies() throws {
        let text = #"{"panels":{"every":{"a":60,"b":"often"},"projects":{"p1":{"refresh":{"x":"always","y":"often"},"every":{"x":30,"z":true}}}}}"#
        try Data(text.utf8).write(to: paths.configFile)
        let loaded = ConfigLoader(paths: paths).load(repositoryRoot: nil)
        #expect(loaded.config.panelEvery == ["a": 60])
        #expect(loaded.config.projectPanels == ["p1": PanelOverrides(refresh: ["x": .always], every: ["x": 30])])
        #expect(loaded.issues.contains { $0.message.hasPrefix(#""panels.every.b" isn't a number of seconds"#) })
        #expect(loaded.issues.contains { $0.message.hasPrefix(#""panels.projects.p1.refresh.y" isn't one of"#) })
        #expect(loaded.issues.contains { $0.message.hasPrefix(#""panels.projects.p1.every.z" isn't a number of seconds"#) })
        #expect(!loaded.issues.contains { $0.message.contains("Unknown") })
    }

    @Test(arguments: [
        (#"{"panels":{"projects":["p1"]}}"#, #""panels.projects" isn't a map of project ids"#),
        (#"{"panels":{"projects":{"p1":3}}}"#, #""panels.projects.p1" isn't a table"#),
        (#"{"panels":{"projects":{"p1":{"often":{}}}}}"#, #"Unknown key "panels.projects.p1.often""#),
        (#"{"panels":{"every":[60]}}"#, #""panels.every" isn't a map of panel names to seconds"#),
        (#"{"panels":{"every":{"a":1.5}}}"#, #""panels.every.a" isn't a number of seconds"#),
    ])
    func aHostileShapeIsReportedAndNothingApplies(_ text: String, _ issue: String) throws {
        try Data(text.utf8).write(to: paths.configFile)
        let loaded = ConfigLoader(paths: paths).load(repositoryRoot: nil)
        #expect(loaded.config.panelEvery.isEmpty && loaded.config.projectPanels.isEmpty)
        #expect(loaded.issues.contains { $0.message.hasPrefix(issue) }, "\(loaded.issues.map(\.message))")
    }

    @Test(arguments: [ConfigLoader.repositoryFileName, ConfigLoader.localFileName])
    func aRepositoryFileCannotSetThem(_ name: String) throws {
        let repository = temp.url.appending(path: "repo", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: repository, withIntermediateDirectories: true)
        try Data(#"{"panels":{"every":{"prs":10},"projects":{"p1":{"every":{"prs":10}}}}}"#.utf8).write(to: repository.appending(path: name))
        let loaded = ConfigLoader(paths: paths).load(repositoryRoot: repository)
        #expect(loaded.config.panelEvery.isEmpty)
        #expect(loaded.config.projectPanels.isEmpty)
    }
}
