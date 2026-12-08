import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorMCPKit
@testable import PercolatorCore

/// One booted device ("B2"), whatever else is asked.
private struct OneBootedSimctl: SimctlRunning {
    func run(_ arguments: [String]) async throws -> Data {
        guard arguments == ["list", "devices", "-j"] else { return Data() }
        let entry = #"{"udid":"B2","name":"phone","state":"Booted","isAvailable":true}"#
        return Data(#"{"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-27-0":[\#(entry)]}}"#.utf8)
    }
}

/// Pins through a real daemon (#1306, ADR 0044): automatic on a report and on a notification, `simulator.keep` from a
/// tool, `slots.simulatorKeep` from the person only; the build queue snapshot shows them.
@Suite(.timeLimit(.minutes(1))) struct DaemonSimulatorPinsTests {
    private struct Rig {
        let daemon: Daemon
        let registry: FakeSimRegistry
        let client: DaemonClient
        let session: SessionID
        let agent: AgentID
        let socket: URL

        func listed() async -> BootedSimulator? {
            let (snapshot, _) = await daemon.slots.subscribe()
            return snapshot.simulators?.first
        }

        /// Registers B2 to the session's checkout: owned by it from the next look.
        func own() async throws {
            let state = await daemon.manager.store.snapshot
            let owner = try #require(state.sessions.first { $0.id == session })
            let project = try #require(state.projects.first { $0.id == owner.projectID })
            let checkout = CheckoutEnvironment.checkout(session: owner, project: project).worktree
            registry.update { $0.sims = [FakeSimRegistry.sim("B2", worktree: checkout, state: "Booted")] }
            await daemon.bootedSimulators.refresh(sample: false)
            #expect(await waitFor { await listed()?.reason == .idle })
        }

        func tool() async throws -> DaemonClient {
            let token = await daemon.toolTokens.mint(scope: ToolScope(sessionID: session, agentID: agent))
            let tool = await DaemonClient.open(transport: try await SocketTransport.connect(unixPath: socket.path))
            _ = try await tool.request(.hello(Hello(protocolVersion: ProtocolVersion.current, clientKind: .tool, token: token)))
            return tool
        }
    }

    private func run(_ body: (Rig) async throws -> Void) async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let repo = try await GitFixture.makeRepository(in: temp.url, name: "snout")
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        let registry = FakeSimRegistry()
        let daemon = try await Daemon(
            paths: paths, version: "test", environment: StubClaude.environment, terminalShell: nil, registry: ProcessGroupRegistry(),
            xcslotBinary: nil, simctl: OneBootedSimctl(), simWorkerFactory: { _ in StubWorker() },
            simulatorIDValidator: SimulatorProvider.validateLoose, simulatorStatePollInterval: .seconds(3600),
            simulatorRegistry: registry, trackBootedSimulators: true)
        try await daemon.start()
        let (client, _) = try await DaemonClient.connect(socketPath: paths.socket, clientKind: .test)
        do {
            let session = try #require(try await client.addProjectWithRootSession(path: repo.path)?.session)
            let agent = try #require(await daemon.manager.store.session(session)?.agents.first?.id)
            try await body(Rig(daemon: daemon, registry: registry, client: client, session: session, agent: agent, socket: paths.socket))
        } catch {
            await client.close()
            await daemon.stop()
            throw error
        }
        await client.close()
        await daemon.stop()
    }

    @Test func aReportPinsTheSessionsBootedDevices() async throws {
        try await run { rig in
            try await rig.own()
            let before = Date()
            _ = try await rig.client.request(.sessionReport(SessionReportParams(sessionID: rig.session, state: .done, summary: "look")))
            #expect(await waitFor { await rig.listed()?.reason == .kept })
            let device = try #require(await rig.listed())
            #expect(device.keptBySessionID == rig.session)
            let until = try #require(device.keptUntil)
            #expect(until >= before.addingTimeInterval(29 * 60) && until <= Date().addingTimeInterval(30 * 60 + 1))
        }
    }

    /// An outside device the session's tool attached: the notification's pin covers it too.
    @Test func aNotificationPinsADeviceTheSessionsToolUsed() async throws {
        try await run { rig in
            #expect(await waitFor { await rig.listed()?.reason == .outside })
            let tool = try await rig.tool()
            let device = SimulatorDeviceParams(sessionID: rig.session, udid: "B2")
            _ = try await tool.request(.simulatorAttach(device))
            _ = try await tool.request(.simulatorDetach(device))
            await tool.close()
            #expect(await waitFor { await rig.listed()?.reason == .outside })
            await rig.daemon.notifier.terminalNotification(
                session: rig.session, terminal: TerminalID(host: rig.session.host, local: "t"), title: "done", body: nil)
            #expect(await waitFor { await rig.listed()?.reason == .kept })
            #expect(await rig.listed()?.keptBySessionID == rig.session)
        }
    }

    @Test func aToolKeepsItsOwnDeviceAndThePersonKeepsAnyFromTheQueue() async throws {
        try await run { rig in
            try await rig.own()
            // `simulator_keep`'s path, naming the device its checkout owns (its tools never used it).
            let token = await rig.daemon.toolTokens.mint(scope: ToolScope(sessionID: rig.session, agentID: rig.agent))
            let socket = rig.socket
            let agentTools = DaemonSession(sessionID: rig.session) {
                try await DaemonClient.connect(socketPath: socket, clientKind: .tool, token: token)
            }
            let kept = try await agentTools.keepSimulator(udid: "B2", minutes: 90)
            #expect(kept.devices.map(\.udid) == ["B2"])
            let tool = try await rig.tool()
            // The answer crossed the wire (ms precision).
            let until = try #require(kept.devices.first?.keptUntil)
            #expect(await waitFor {
                guard let shown = await rig.listed()?.keptUntil else { return false }
                return abs(shown.timeIntervalSince(until)) < 0.01
            })
            // Person only.
            let personKeep = Request.slotsSimulatorKeep(SlotSimulatorKeepParams(udid: "B2", minutes: 120))
            guard case .failure(let refused) = try await tool.request(personKeep) else {
                Issue.record("a tool used the person's keep")
                await tool.close()
                return
            }
            #expect(refused.message.contains("not allowed for this tool"), "\(refused.message)")
            await tool.close()
            #expect(try await rig.client.request(personKeep) == .accepted)
            #expect(await waitFor {
                let device = await rig.listed()
                return device?.reason == .kept && device?.keptBySessionID == nil
            }, "the person's pin extends it and becomes theirs")
        }
    }
}
