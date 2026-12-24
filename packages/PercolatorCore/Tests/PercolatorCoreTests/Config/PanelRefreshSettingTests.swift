import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// `panels.refresh.<name>` (#1418, ADR 0050): the host's per-panel refresh override, in the global config, written through
/// `host.setSetting` and published as `HostSettings.panelRefresh`.
@Suite(.timeLimit(.minutes(1))) final class PanelRefreshSettingTests {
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

    @Test func nothingSetPublishesNil() async {
        #expect(await service.current().panelRefresh == nil)
    }

    @Test func anOverrideWritesTheGlobalLayerAndUnsetRemovesIt() async throws {
        try await service.set(HostSettingParams(key: HostSettingKey.panelRefresh("my.prs"), value: .string("always")))
        try await service.set(HostSettingParams(key: HostSettingKey.panelRefresh("board"), value: .string("paused")))
        #expect(published.last?.panelRefresh == ["my.prs": .always, "board": .paused])
        #expect(ConfigLoader(paths: paths).load(repositoryRoot: nil).config.panelRefresh == ["my.prs": .always, "board": .paused])

        try await service.set(HostSettingParams(key: HostSettingKey.panelRefresh("my.prs"), value: .unset))
        #expect(published.last?.panelRefresh == ["board": .paused])
        try await service.set(HostSettingParams(key: HostSettingKey.panelRefresh("board"), value: .unset))
        #expect(published.last?.panelRefresh == nil)
        #expect(!configText().contains("board"))
    }

    @Test func badNamesAndValuesAreRefusedAndNothingIsWritten() async {
        let refused: [(String, HostSettingValue)] = [
            (HostSettingKey.panelRefresh("prs"), .string("sometimes")),
            (HostSettingKey.panelRefresh("prs"), .string("Always")),
            (HostSettingKey.panelRefresh("prs"), .bool(true)),
            (HostSettingKey.panelRefresh("prs"), .int(60)),
            (HostSettingKey.panelRefresh("a/b"), .string("always")),
            (HostSettingKey.panelRefresh(".."), .string("always")),
            ("panels.refresh.", .string("always")),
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
}
