import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// #1486 (ADR 0055): `panels.props.<panel>.<prop>` and `panels.project.<id>.props.<panel>.<prop>`, any JSON but null,
/// global config only, written through `host.setSetting`. Unset removes the key and any table it leaves empty.
@Suite(.timeLimit(.minutes(1))) final class PanelPropSettingTests {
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
    private func set(_ key: String, _ value: HostSettingValue) async throws { try await service.set(HostSettingParams(key: key, value: value)) }

    @Test func everyKindOfValueIsStoredAndUnsetRemovesItsTables() async throws {
        let values: [String: JSONValue] = [
            "text": .string("Look at {n}:\n\"{title}\""), "on": .bool(false), "limit": .number(20), "ratio": .number(0.25),
            "list": .array([.string("a"), .null]), "map": .object(["b": .number(1), "a": .bool(true)]), "a/b": .string("slash"),
        ]
        for (name, value) in values { try await set(HostSettingKey.panelProp("my.prs", name), .json(value)) }
        #expect(published.last?.panelProps == ["my.prs": values])
        #expect(ConfigLoader(paths: paths).load(repositoryRoot: nil).config.panelProps == ["my.prs": values])
        for name in values.keys { try await set(HostSettingKey.panelProp("my.prs", name), .unset) }
        #expect(published.last?.panelProps == nil)
        #expect(!configText().contains("panels"))
    }

    @Test func aProjectPanelsValuesStayApartFromTheHostPanelOfTheSameName() async throws {
        try await set(HostSettingKey.panelProp("prs", "repo"), .json(.string("host")))
        try await set(HostSettingKey.projectPanelProp(project, "prs", "repo"), .json(.string("project")))
        #expect(published.last?.panelProps == ["prs": ["repo": .string("host")]])
        #expect(published.last?.projectPanels == ["p1": PanelOverrides(props: ["prs": ["repo": .string("project")]])])
        try await set(HostSettingKey.projectPanelProp(project, "prs", "repo"), .unset)
        #expect(published.last?.projectPanels == nil && !configText().contains("projects"))
        #expect(published.last?.panelProps == ["prs": ["repo": .string("host")]])
    }

    @Test func badKeysAndValuesAreRefusedAndNothingIsWritten() async {
        let refused: [(String, HostSettingValue)] = [
            (HostSettingKey.panelProp("prs", "x"), .json(.null)), (HostSettingKey.panelProp("prs", "x"), .string("plain")),
            (HostSettingKey.panelProp("prs", "x"), .bool(true)), (HostSettingKey.panelProp("a/b", "x"), .json(.bool(true))),
            (HostSettingKey.panelProp("prs", ""), .json(.bool(true))), (HostSettingKey.panelProp("", "x"), .json(.bool(true))),
            (HostSettingKey.panelProp("prs", "a\u{7}"), .json(.bool(true))), ("panels.props.prs", .json(.bool(true))),
            (HostSettingKey.projectPanelProp(project, "..", "x"), .json(.bool(true))), ("panels.project.p1.props.prs", .json(.bool(true))),
            (HostSettingKey.panelEvery("prs"), .json(.number(60))),
        ]
        for (key, value) in refused {
            do {
                try await set(key, value)
                Issue.record("\(key) = \(value) was accepted")
            } catch {
                #expect((error as? ProtocolError)?.code == .invalidRequest, "\(key): \(error)")
            }
        }
        #expect(!configText().contains("panels"))
    }

    @Test func aPanelsValuesTogetherHaveALimitAndReplacingOneCountsOnce() async throws {
        let half = JSONValue.string(String(repeating: "x", count: PanelProp.maxValueBytes / 2))
        for key in [HostSettingKey.panelProp("prs", "a"), HostSettingKey.projectPanelProp(project, "prs", "a")] {
            try await set(key, .json(half))
            try await set(key, .json(half))
            await #expect(throws: ProtocolError.self) { try await self.set(String(key.dropLast()) + "b", .json(half)) }
        }
        // Another panel has a limit of its own.
        try await set(HostSettingKey.panelProp("other", "a"), .json(half))
        #expect(published.last?.panelProps == ["prs": ["a": half], "other": ["a": half]])
    }

    @Test func mistakenEntriesAreDroppedAndReportedAndTheRestApplies() throws {
        let text = #"{"panels":{"props":{"a":{"x":1},"b":"often"},"projects":{"p1":{"props":{"x":{"y":true},"z":3}},"p2":{"props":[1]}}}}"#
        try Data(text.utf8).write(to: paths.configFile)
        let loaded = ConfigLoader(paths: paths).load(repositoryRoot: nil)
        #expect(loaded.config.panelProps == ["a": ["x": .number(1)]])
        #expect(loaded.config.projectPanels["p1"] == PanelOverrides(props: ["x": ["y": .bool(true)]]))
        for issue in [
            #""panels.props.b" isn't a table of prop values"#, #""panels.projects.p1.props.z" isn't a table of prop values"#,
            #""panels.projects.p2.props" isn't a map of panel names"#,
        ] {
            #expect(loaded.issues.contains { $0.message.hasPrefix(issue) }, "\(issue): \(loaded.issues.map(\.message))")
        }
        #expect(!loaded.issues.contains { $0.message.contains("Unknown") })
    }

    @Test(arguments: [ConfigLoader.repositoryFileName, ConfigLoader.localFileName])
    func aRepositoryFileCannotSetThem(_ name: String) throws {
        let repository = temp.url.appending(path: "repo", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: repository, withIntermediateDirectories: true)
        try Data(#"{"panels":{"props":{"prs":{"x":1}},"projects":{"p1":{"props":{"prs":{"x":1}}}}}}"#.utf8).write(to: repository.appending(path: name))
        let loaded = ConfigLoader(paths: paths).load(repositoryRoot: repository)
        #expect(loaded.config.panelProps.isEmpty && loaded.config.projectPanels.isEmpty)
    }
}
