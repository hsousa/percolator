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
        try Data(#"{"panels":{"ci":{"refresh":"paused","props":{"repo":"a/b"}}}}"#.utf8).write(to: paths.configFile)
        let daemon = try await Daemon(
            paths: paths, version: "test", environment: StubClaude.environment, terminalShell: nil, registry: ProcessGroupRegistry(),
            xcslotBinary: nil)
        try await daemon.start()
        #expect(await daemon.panels.overridesInForce == ["ci": .paused])
        #expect(await daemon.panels.savedProps(for: "ci", in: .host, of: nil) == [["repo": .string("a/b")]])

        try await daemon.hostSettings.set(HostSettingParams(key: HostSettingKey.panelRefresh("ci"), value: .string("always")))
        #expect(await waitFor { await daemon.panels.overridesInForce == ["ci": .always] })
        await daemon.stop()
    }

    /// #1429, ADR 0058: removing a project forgets its panels' last runs and settings; its files keep them, the host's stay.
    @Test func removingAProjectForgetsItsPanelsAndLeavesItsFiles() async throws {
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
        let change = SetPanelSettingParams(projectID: project.id, panel: "prs", field: .every, user: .int(60))
        guard case .project(let changed) = try await admin.request(.projectSetPanelSetting(change)) else { Issue.record("expected the project"); return }
        #expect(changed.settings?.panels?["prs"]?.user?.every == 60)
        #expect(await waitFor { await daemon.panels.overrides.projects[project.id]?["prs"]?.user?.every == 60 })
        // After missed events, a project it knew nothing of is read too.
        await daemon.panels.forgetSettings(of: project.id)
        await daemon.panels.syncSettings()
        #expect(await daemon.panels.overrides.projects[project.id]?["prs"]?.user?.every == 60)
        await daemon.panels.recordRun("prs", scope: .project(project.id), PanelLastRun(at: Date()))
        await daemon.panels.recordRun("prs", scope: .host, PanelLastRun(at: Date()))

        _ = try await admin.request(.projectRemove(ProjectRemoveParams(projectID: project.id, removeWorktrees: false, force: false)))
        #expect(try String(contentsOf: repo.appending(path: ConfigLoader.localFileName), encoding: .utf8).contains("prs"))
        #expect(await waitFor { await daemon.panels.overrides.projects[project.id] == nil })
        #expect(await daemon.panels.lastRunCount == 1)
    }
}
