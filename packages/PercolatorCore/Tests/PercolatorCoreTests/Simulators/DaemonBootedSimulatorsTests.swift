import Foundation
import PercolatorClient
import PercolatorProtocol
import Synchronization
import Testing
@testable import PercolatorCore

/// One booted device, whatever else is asked; its screen is a 1×1 PNG.
private struct OneBootedSimctl: SimctlRunning {
    func run(_ arguments: [String]) async throws -> Data {
        if arguments.first == "io", let target = arguments.last {
            let png = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="
            try Data(base64Encoded: png)?.write(to: URL(filePath: target))
        }
        guard arguments == ["list", "devices", "-j"] else { return Data() }
        let entry = #"{"udid":"B2","name":"phone","state":"Booted","isAvailable":true}"#
        return Data(#"{"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-27-0":[\#(entry)]}}"#.utf8)
    }
}

/// The inventory through a real daemon (#1304): the build queue snapshot carries it, and who holds a device decides why
/// it is up.
@Suite(.timeLimit(.minutes(1))) struct DaemonBootedSimulatorsTests {
    @Test func theSnapshotListsBootedDevicesAndSaysWhoHoldsThem() async throws {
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
            try await exercise(daemon, registry: registry, client: client, repo: repo.path, socket: paths.socket)
        } catch {
            await client.close()
            await daemon.stop()
            throw error
        }
        await client.close()
        await daemon.stop()
    }

    private func exercise(_ daemon: Daemon, registry: FakeSimRegistry, client: DaemonClient, repo: String, socket: URL) async throws {
        let session = try #require(try await client.addProjectWithRootSession(path: repo)?.session)
        let agent = try #require(await daemon.manager.store.session(session)?.agents.first?.id)
        func listed() async -> BootedSimulator? {
            let (snapshot, _) = await daemon.slots.subscribe()
            return snapshot.simulators?.first
        }
        #expect(await waitFor { await listed()?.reason == .outside })
        #expect(await listed()?.udid == "B2")
        #expect(await listed()?.runtime == "iOS 27.0")

        // Registered to the session's checkout: owned by it, from the next tick.
        let state = await daemon.manager.store.snapshot
        let owner = try #require(state.sessions.first { $0.id == session })
        let project = try #require(state.projects.first { $0.id == owner.projectID })
        let checkout = CheckoutEnvironment.checkout(session: owner, project: project).worktree
        registry.update { $0.sims = [FakeSimRegistry.sim("B2", worktree: checkout, state: "Booted")] }
        await daemon.bootedSimulators.refresh(sample: false)
        #expect(await waitFor { await listed()?.sessionID == session })
        #expect(await listed()?.reason == .idle)

        let token = await daemon.toolTokens.mint(scope: ToolScope(sessionID: session, agentID: agent))
        let tool = await DaemonClient.open(transport: try await SocketTransport.connect(unixPath: socket.path))
        _ = try await tool.request(.hello(Hello(protocolVersion: ProtocolVersion.current, clientKind: .tool, token: token)))
        let device = SimulatorDeviceParams(sessionID: session, udid: "B2")
        _ = try await tool.request(.simulatorAttach(device))
        // The attach itself nudged the inventory: no wait for the next tick is needed.
        #expect(await waitFor { await listed()?.reason == .agent })
        _ = try await client.request(.simulatorAttach(device))
        #expect(await waitFor { await listed()?.reason == .live })

        let samples = Request.slotsSimulatorSamples(SlotSimulatorParams(udid: "nope"))
        #expect(try await client.request(samples) == .slotSimulatorSamples([]))
        // Person only.
        guard case .failure(let denied) = try await tool.request(samples) else {
            Issue.record("a tool read the samples")
            await tool.close()
            return
        }
        #expect(denied.message.contains("not allowed for this tool"), "\(denied.message)")
        // A still for the person (#1308), the holds unchanged; a tool gets none.
        let still = Request.slotsSimulatorScreenshot(SlotSimulatorParams(udid: "B2"))
        guard case .slotSimulatorScreenshot(let shot) = try await client.request(still) else {
            Issue.record("no still")
            await tool.close()
            return
        }
        #expect(shot.jpeg.starts(with: [0xFF, 0xD8]))
        guard case .failure(let noStill) = try await tool.request(still) else {
            Issue.record("a tool took a still")
            await tool.close()
            return
        }
        #expect(noStill.message.contains("not allowed for this tool"), "\(noStill.message)")
        // The cap the eviction judged against (#1305): Auto with no setting.
        let (snapshot, _) = await daemon.slots.subscribe()
        #expect(snapshot.simulatorCap == ResolvedXcslot.autoSimBootCap(physicalMemory: ProcessInfo.processInfo.physicalMemory))
        // The person shuts it down from the build queue; a tool may not.
        let shutdown = Request.slotsSimulatorShutdown(SlotSimulatorParams(udid: "B2"))
        guard case .failure(let refused) = try await tool.request(shutdown) else {
            Issue.record("a tool shut a simulator down")
            await tool.close()
            return
        }
        #expect(refused.message.contains("not allowed for this tool"), "\(refused.message)")
        #expect(try await client.request(shutdown) == .accepted)
        await tool.close()
    }
}

@Suite(.timeLimit(.minutes(1))) struct SimulatorUsedByAnotherTests {
    @Test func onlyAnotherDaemonsLockCounts() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let uses = SimulatorUses()
        // Nothing to tell before the root is known.
        #expect(await uses.isUsedByAnother(udid: "A1") == false)
        uses.use(root: temp.url)
        #expect(await uses.isUsedByAnother(udid: "A1") == false)
        let theirs = try #require(try SimUseStore(root: temp.url).share(udid: "A1"))
        #expect(await uses.isUsedByAnother(udid: "a1"))
        theirs.release()
        // This daemon's own tab.
        uses.set(["A1"], from: .tabs)
        #expect(await uses.isUsedByAnother(udid: "A1") == false)
        // Nor this daemon's own claim (a shutdown under way).
        uses.set([], from: .tabs)
        let claim = try #require(await uses.claim(udid: "a1"))
        #expect(await uses.isUsedByAnother(udid: "A1") == false)
        claim.release()
        let again = try #require(try SimUseStore(root: temp.url).share(udid: "A1"))
        #expect(await uses.isUsedByAnother(udid: "A1"))
        again.release()
        await uses.close()
    }
}
