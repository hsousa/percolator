import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// #1486 (ADR 0055): `panels.props.<panel>.<prop>`, any JSON but null, written through `host.setSetting` into the global
/// config's `panels.<panel>.props`. Unset removes the key and any table it leaves empty.
@Suite(.timeLimit(.minutes(1))) final class PanelPropSettingTests {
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

    @Test func badKeysAndValuesAreRefusedAndNothingIsWritten() async {
        let refused: [(String, HostSettingValue)] = [
            (HostSettingKey.panelProp("prs", "x"), .json(.null)), (HostSettingKey.panelProp("prs", "x"), .string("plain")),
            (HostSettingKey.panelProp("prs", "x"), .bool(true)), (HostSettingKey.panelProp("a/b", "x"), .json(.bool(true))),
            (HostSettingKey.panelProp("prs", ""), .json(.bool(true))), (HostSettingKey.panelProp("", "x"), .json(.bool(true))),
            (HostSettingKey.panelProp("prs", "a\u{7}"), .json(.bool(true))), ("panels.props.prs", .json(.bool(true))),
            ("panels.project.p1.props.prs.x", .json(.bool(true))),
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
        try await set(HostSettingKey.panelProp("prs", "a"), .json(half))
        try await set(HostSettingKey.panelProp("prs", "a"), .json(half))
        await #expect(throws: ProtocolError.self) { try await self.set(HostSettingKey.panelProp("prs", "b"), .json(half)) }
        // Another panel has a limit of its own.
        try await set(HostSettingKey.panelProp("other", "a"), .json(half))
        #expect(published.last?.panelProps == ["prs": ["a": half], "other": ["a": half]])
    }
}
