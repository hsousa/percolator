import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// #1418 in a daemon: the host's `panels.refresh` overrides in `config.json` are in force from start (seeding publishes
/// no event), and `host.setSetting` changes them.
@Suite(.timeLimit(.minutes(1))) struct PanelRefreshDaemonTests {
    @Test func theConfiguredOverridesAreInForceFromStartAndFollowTheSetting() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        try paths.createRoot()
        try Data(#"{"panels":{"refresh":{"ci":"paused"}}}"#.utf8).write(to: paths.configFile)
        let daemon = try await Daemon(
            paths: paths, version: "test", environment: StubClaude.environment, terminalShell: nil, registry: ProcessGroupRegistry(),
            xcslotBinary: nil)
        try await daemon.start()
        #expect(await daemon.panels.overridesInForce == ["ci": .paused])

        try await daemon.hostSettings.set(HostSettingParams(key: HostSettingKey.panelRefresh("ci"), value: .string("always")))
        #expect(await waitFor { await daemon.panels.overridesInForce == ["ci": .always] })
        await daemon.stop()
    }
}
