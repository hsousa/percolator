import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// #1429, ADR 0058: `panels.every.<name>` written through `host.setSetting` into the global config's `panels.<name>.every`, that
/// file's shape and what it reports. Unset removes the key and any table it leaves empty.
@Suite(.timeLimit(.minutes(1))) final class PanelOverrideSettingTests {
    let temp: TempDir
    let paths: PercolatorPaths
    let published = HostSettingsPublished()
    let service: HostSettingsService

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

    @Test func onePanelsSettingsShareOneTable() async throws {
        try await service.set(HostSettingParams(key: HostSettingKey.panelRefresh("prs"), value: .string("always")))
        try await service.set(HostSettingParams(key: HostSettingKey.panelEvery("prs"), value: .int(60)))
        try await service.set(HostSettingParams(key: HostSettingKey.panelProp("prs", "limit"), value: .json(.number(5))))
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: paths.configFile)) as? [String: Any]
        let table = (json?["panels"] as? [String: Any])?["prs"] as? [String: Any]
        #expect(table?["refresh"] as? String == "always" && table?["every"] as? Int == 60 && table?["props"] as? [String: Int] == ["limit": 5])
        // Unsetting one leaves the others.
        try await service.set(HostSettingParams(key: HostSettingKey.panelProp("prs", "limit"), value: .unset))
        #expect(!configText().contains("props"))
        #expect(ConfigLoader(paths: paths).load(repositoryRoot: nil).config.panels == ["prs": PanelSettings(refresh: .always, every: 60)])
        #expect(published.last?.projectPanels == nil)
    }

    @Test func badKeysAndValuesAreRefusedAndNothingIsWritten() async {
        let refused: [(String, HostSettingValue)] = [
            (HostSettingKey.panelEvery("prs"), .int(9)),
            (HostSettingKey.panelEvery("prs"), .int(86_401)),
            (HostSettingKey.panelEvery("prs"), .string("60")),
            (HostSettingKey.panelEvery("a/b"), .int(60)),
            ("panels.every.", .int(60)),
            // Retired in 228 (ADR 0058): a project's values are its own files'.
            ("panels.project.p1.refresh.prs", .string("always")),
            ("panels.project.p1.host.every.prs", .int(60)),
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
        let text = #"{"panels":{"a":{"every":60,"refresh":"often"},"b":{"every":"often","props":3},"c":7,"d":{"every":1.5,"often":1},"e":null}}"#
        try Data(text.utf8).write(to: paths.configFile)
        let loaded = ConfigLoader(paths: paths).load(repositoryRoot: nil)
        #expect(loaded.config.panels == ["a": PanelSettings(every: 60)])
        let expected = [
            #""panels.a.refresh" isn't one of backoff, always, paused"#, #""panels.b.every" isn't a number of seconds"#,
            #""panels.b.props" isn't a table of prop values"#, #""panels.c" isn't a table"#, #"Unknown key "panels.d.often""#,
            #""panels.d.every" isn't a number of seconds"#,
        ]
        for issue in expected { #expect(loaded.issues.contains { $0.message.hasPrefix(issue) }, "\(issue): \(loaded.issues.map(\.message))") }
        #expect(loaded.issues.count == expected.count)
    }

    @Test func numbersJSONCantCarryAreDroppedAndReported() throws {
        try Data(#"{"panels":{"a":{"props":{"bad":[NaN],"far":Infinity,"ok":1}}}}"#.utf8).write(to: paths.configFile)
        let loaded = ConfigLoader(paths: paths).load(repositoryRoot: nil)
        #expect(loaded.config.panels == ["a": PanelSettings(props: ["ok": .number(1)])])
        #expect(loaded.issues.map { String($0.message.prefix(21)) } == [#""panels.a.props.bad" "#, #""panels.a.props.far" "#])
    }

    /// The layout before ADR 0058 is ignored and said so, once per old table; the new one beside it applies.
    @Test func theOldLayoutIsIgnoredAndReported() throws {
        let text = #"{"panels":{"refresh":{"prs":"always"},"every":{"prs":60},"props":{"prs":{"limit":5}},"projects":{"p1":{"every":{"a":30}}},"prs":{"every":90}}}"#
        try Data(text.utf8).write(to: paths.configFile)
        let loaded = ConfigLoader(paths: paths).load(repositoryRoot: nil)
        #expect(loaded.config.panels == ["prs": PanelSettings(every: 90)])
        for name in ["refresh", "every", "props", "projects"] {
            #expect(loaded.issues.contains { $0.message.hasPrefix("\"panels.\(name)\" is the old layout") }, "\(loaded.issues.map(\.message))")
        }
        #expect(loaded.issues.count == 4)
    }

    @Test(arguments: [#"{"panels":[60]}"#, #"{"panels":"always"}"#])
    func aValueThatIsntAMapIsReported(_ text: String) throws {
        try Data(text.utf8).write(to: paths.configFile)
        let loaded = ConfigLoader(paths: paths).load(repositoryRoot: nil)
        #expect(loaded.config.panels.isEmpty)
        #expect(loaded.issues.contains { $0.message.hasPrefix(#""panels" isn't a map of panel names"#) })
    }

    /// A project's files are layers of their own (`ProjectSettings.panels`): the host's published values never take them.
    @Test(arguments: [ConfigLoader.repositoryFileName, ConfigLoader.localFileName])
    func aRepositoryFilesValuesNeverReachTheHosts(_ name: String) async throws {
        let repository = temp.url.appending(path: "repo", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: repository, withIntermediateDirectories: true)
        try Data(#"{"panels":{"prs":{"every":10}}}"#.utf8).write(to: repository.appending(path: name))
        #expect(ConfigLoader(paths: paths).load(repositoryRoot: repository).issues.isEmpty)
        #expect(await service.current().panelEvery == nil)
    }
}
