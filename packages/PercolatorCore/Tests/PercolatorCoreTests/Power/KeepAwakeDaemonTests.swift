import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// #714 end to end in a daemon: the store's sessions and `host.setSetting` drive the assertion; `stop` lets go; a test
/// daemon (no `powerAssertion`) never keeps anything awake.
@Suite(.timeLimit(.minutes(1))) struct KeepAwakeDaemonTests {
    static let host = HostID(rawValue: "h")

    @Test func aWorkingSessionHoldsTheSettingReleasesAndStopLetsGo() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        let assertion = FakePowerAssertion()
        let daemon = try await Daemon(
            paths: paths, version: "test", environment: StubClaude.environment, terminalShell: nil, registry: ProcessGroupRegistry(),
            xcslotBinary: nil, powerAssertion: assertion)
        try await daemon.start()
        let store = await daemon.manager.store
        let project = Project(id: ProjectID(host: Self.host, local: "p"), name: "p", path: temp.url.path, isGitRepository: false)
        _ = try await store.addProject(at: project.path) { project }
        var agent = Agent(id: AgentID(host: Self.host, local: "a"), conversationID: nil, previousConversationIDs: [])
        agent.turn = .running
        try await store.insert(Session(
            id: SessionID(host: Self.host, local: "s"), projectID: project.id, name: "s", workspace: .root, status: .running,
            agents: [agent], createdAt: Date(timeIntervalSince1970: 1), lastActivityAt: Date(timeIntervalSince1970: 1)))
        #expect(await waitFor { assertion.held })

        try await daemon.hostSettings.set(HostSettingParams(key: HostSettingKey.keepAwake, value: .bool(false)))
        #expect(await waitFor { !assertion.held })
        try await daemon.hostSettings.set(HostSettingParams(key: HostSettingKey.keepAwake, value: .unset))
        #expect(await waitFor { assertion.held })

        await daemon.stop()
        #expect(!assertion.held)
    }

    @Test func aTestDaemonKeepsNothingAwake() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        let daemon = try await Daemon(
            paths: paths, version: "test", environment: StubClaude.environment, terminalShell: nil, registry: ProcessGroupRegistry(),
            xcslotBinary: nil)
        #expect(daemon.keepAwake == nil)
        await daemon.stop()
    }
}
