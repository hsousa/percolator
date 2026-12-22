import Foundation
import Testing
import PercolatorClient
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
        try Data(#"{"panels":{"refresh":{"ci":"paused"},"props":{"ci":{"repo":"a/b"}}}}"#.utf8).write(to: paths.configFile)
        let daemon = try await Daemon(
            paths: paths, version: "test", environment: StubClaude.environment, terminalShell: nil, registry: ProcessGroupRegistry(),
            xcslotBinary: nil)
        try await daemon.start()
        #expect(await daemon.panels.overridesInForce == ["ci": .paused])
        #expect(await daemon.panels.overrides.savedProps(for: "ci", in: .host, project: nil) == [[:], ["repo": .string("a/b")]])

        try await daemon.hostSettings.set(HostSettingParams(key: HostSettingKey.panelRefresh("ci"), value: .string("always")))
        #expect(await waitFor { await daemon.panels.overridesInForce == ["ci": .always] })
        await daemon.stop()
    }

    /// #1429: removing a project drops its `panels.projects.<id>` table (no empty one left) and its panels' last runs;
    /// another project's and the host's stay.
    @Test func removingAProjectDropsItsPanelOverridesAndLastRuns() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let repo = try await GitFixture.makeRepository(in: temp.url, name: "snout")
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        try paths.createRoot()
        let daemon = try await Daemon(
            paths: paths, version: "test", environment: StubClaude.environment, terminalShell: nil, registry: ProcessGroupRegistry(),
            xcslotBinary: nil)
        try await daemon.start()
        defer { await daemon.stop() }
        let (admin, _) = try await DaemonClient.connect(socketPath: paths.socket, clientKind: .test)
        defer { Task { await admin.close() } }
        guard case .project(let project) = try await admin.request(.projectAdd(ProjectAddParams(path: repo.path))) else {
            Issue.record("expected a project"); return
        }
        let other = ProjectID(host: project.id.host, local: "other")
        try await daemon.hostSettings.set(HostSettingParams(key: HostSettingKey.projectPanel(project.id, .every, "prs"), value: .int(60)))
        try await daemon.hostSettings.set(HostSettingParams(key: HostSettingKey.projectPanel(other, .every, "prs"), value: .int(90)))
        try await daemon.hostSettings.set(HostSettingParams(key: HostSettingKey.projectPanelProp(project.id, "prs", "repo"), value: .json(.string("mine"))))
        await daemon.panels.recordRun("prs", scope: .project(project.id), PanelLastRun(at: Date()))
        await daemon.panels.recordRun("prs", scope: .host, PanelLastRun(at: Date()))

        _ = try await admin.request(.projectRemove(ProjectRemoveParams(projectID: project.id, removeWorktrees: false, force: false)))
        let text = try String(contentsOf: paths.configFile, encoding: .utf8)
        #expect(!text.contains(project.id.local) && !text.contains("mine") && text.contains("other"))
        #expect(await daemon.panels.lastRunCount == 1)
    }
}
