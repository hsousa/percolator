import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// #1516: `panels.project.<id>.host.refresh|every|props.…`, a project's own values for host and bundled panels, stored at
/// `panels.projects.<id>.host` apart from its own panels' and the host's.
@Suite(.timeLimit(.minutes(1))) final class PanelProjectValueSettingTests {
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

    @Test func eachIsStoredApartFromTheHostsAndTheProjectsOwnPanels() async throws {
        try await set(HostSettingKey.panelProp("my.prs", "repo"), .json(.string("host")))
        try await set(HostSettingKey.projectPanelProp(project, "my.prs", "repo"), .json(.string("own")))
        try await set(HostSettingKey.projectHostPanelProp(project, "my.prs", "repo"), .json(.string("here")))
        try await set(HostSettingKey.projectHostPanel(project, .every, "my.prs"), .int(60))
        try await set(HostSettingKey.projectHostPanel(project, .refresh, "my.prs"), .string("paused"))
        let expected = ["p1": PanelOverrides(
            props: ["my.prs": ["repo": .string("own")]],
            host: HostPanelOverrides(refresh: ["my.prs": .paused], every: ["my.prs": 60], props: ["my.prs": ["repo": .string("here")]]))]
        #expect(published.last?.projectPanels == expected)
        #expect(ConfigLoader(paths: paths).load(repositoryRoot: nil).config.projectPanels == expected)
        #expect(published.last?.panelProps == ["my.prs": ["repo": .string("host")]])

        try await set(HostSettingKey.projectHostPanelProp(project, "my.prs", "repo"), .unset)
        try await set(HostSettingKey.projectHostPanel(project, .every, "my.prs"), .unset)
        try await set(HostSettingKey.projectHostPanel(project, .refresh, "my.prs"), .unset)
        #expect(published.last?.projectPanels == ["p1": PanelOverrides(props: ["my.prs": ["repo": .string("own")]])])
        #expect(!configText().contains(#""host": {"#), "an emptied table stayed: \(configText())")
    }

    @Test func removingTheProjectDropsThem() async throws {
        try await set(HostSettingKey.projectHostPanel(project, .every, "prs"), .int(60))
        try await service.removeProjectPanels(project)
        #expect(published.last?.projectPanels == nil && !configText().contains("panels"))
    }

    @Test func badKeysAndValuesAreRefusedAndNothingIsWritten() async {
        let refused: [(String, HostSettingValue)] = [
            (HostSettingKey.projectHostPanel(project, .every, "prs"), .int(9)), (HostSettingKey.projectHostPanel(project, .every, "prs"), .int(86_401)),
            (HostSettingKey.projectHostPanel(project, .every, "a/b"), .int(60)), (HostSettingKey.projectHostPanel(project, .refresh, "prs"), .string("often")),
            (HostSettingKey.projectHostPanelProp(project, "prs", "x"), .json(.null)), (HostSettingKey.projectHostPanelProp(project, "..", "x"), .json(.bool(true))),
            ("panels.project.p1.host.props.prs", .json(.bool(true))), ("panels.project.a/b.host.every.prs", .int(60)),
            ("panels.project.p1.host.host.every.prs", .int(60)),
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

    @Test func aPanelsValuesHaveALimitOfTheirOwn() async throws {
        let half = JSONValue.string(String(repeating: "x", count: PanelProp.maxValueBytes / 2))
        try await set(HostSettingKey.panelProp("prs", "a"), .json(half))
        try await set(HostSettingKey.projectPanelProp(project, "prs", "a"), .json(half))
        try await set(HostSettingKey.projectHostPanelProp(project, "prs", "a"), .json(half))
        await #expect(throws: ProtocolError.self) { try await self.set(HostSettingKey.projectHostPanelProp(self.project, "prs", "b"), .json(half)) }
    }

    @Test func mistakenEntriesAreDroppedAndReportedAndTheRestApplies() throws {
        let text = #"{"panels":{"projects":{"p1":{"every":{"a":30},"host":{"every":{"b":60,"c":"x"},"props":{"d":1},"often":{}}},"p2":{"every":{"a":30},"host":3},"p3":{"host":{"every":{}}}}}}"#
        try Data(text.utf8).write(to: paths.configFile)
        let loaded = ConfigLoader(paths: paths).load(repositoryRoot: nil)
        #expect(loaded.config.projectPanels == [
            "p1": PanelOverrides(every: ["a": 30], host: HostPanelOverrides(every: ["b": 60])), "p2": PanelOverrides(every: ["a": 30]),
        ])
        for issue in [
            #""panels.projects.p1.host.every.c" isn't a number of seconds"#, #""panels.projects.p1.host.props.d" isn't a table of prop values"#,
            #"Unknown key "panels.projects.p1.host.often""#, #""panels.projects.p2.host" isn't a table"#,
        ] {
            #expect(loaded.issues.contains { $0.message.hasPrefix(issue) }, "\(issue): \(loaded.issues.map(\.message))")
        }
        #expect(loaded.issues.count == 4)
    }
}
