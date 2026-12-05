import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// `simulator.*` over a real daemon socket, with a fake simctl and worker.
@Suite(.timeLimit(.minutes(1))) struct DaemonSimulatorTests {
    private static let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x01])
    /// The state hub never polls here: a poll would take a scripted `simctl list` response meant for a later call.
    private static let noPoll: Duration = .seconds(3600)

    private struct Rig {
        let temp: TempDir
        let daemon: Daemon
        let client: DaemonClient
        let session: SessionID
        let agent: AgentID
        let socket: URL

        func stop() async {
            await client.close()
            await daemon.stop()
            temp.remove()
        }
    }

    /// `looseIDs: false` leaves `Daemon`'s own `simulatorIDValidator` default in place (the production check).
    private static func start(_ simctl: FakeSimctl, worker: StubWorker = StubWorker(), looseIDs: Bool = true) async throws -> Rig {
        let temp = try TempDir()
        let repo = try await GitFixture.makeRepository(in: temp.url, name: "snout")
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        let daemon: Daemon
        if looseIDs {
            daemon = try await Daemon(
                paths: paths, version: "test", environment: StubClaude.environment, terminalShell: nil, registry: ProcessGroupRegistry(),
                simctl: simctl, simWorkerFactory: { _ in worker }, simulatorIDValidator: SimulatorProvider.validateLoose,
                simulatorStatePollInterval: Self.noPoll
            )
        } else {
            daemon = try await Daemon(
                paths: paths, version: "test", environment: StubClaude.environment, terminalShell: nil, registry: ProcessGroupRegistry(),
                simctl: simctl, simWorkerFactory: { _ in worker }, simulatorStatePollInterval: Self.noPoll
            )
        }
        try await daemon.start()
        let (client, _) = try await DaemonClient.connect(socketPath: paths.socket, clientKind: .test)
        guard let home = try await client.addProjectWithRootSession(path: repo.path)?.session,
              let agent = await daemon.manager.store.session(home)?.agents.first?.id else {
            throw SetupFailed()
        }
        return Rig(temp: temp, daemon: daemon, client: client, session: home, agent: agent, socket: paths.socket)
    }

    private struct SetupFailed: Error {}

    /// Runs `body` over a fresh rig, torn down (awaited) on every path, thrown errors included.
    private static func run(_ simctl: FakeSimctl, worker: StubWorker = StubWorker(), looseIDs: Bool = true,
                            _ body: (Rig) async throws -> Void) async throws {
        let rig = try await start(simctl, worker: worker, looseIDs: looseIDs)
        do { try await body(rig) } catch {
            await rig.stop()
            throw error
        }
        await rig.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func listsBootsAndScreenshotsOverTheWire() async throws {
        let simctl = FakeSimctl(script: [
            .success(Data(SimulatorProviderTests.listJSON.utf8)),
            .success(Data()),
            .success(Self.png),
        ])
        try await Self.run(simctl) { rig in
        guard case .simulators(let devices) = try await rig.client.request(.simulatorList(SessionTarget(sessionID: rig.session))) else {
            Issue.record("list"); return
        }
        #expect(devices.map(\.udid) == ["A1", "B2"])
        let device = SimulatorDeviceParams(sessionID: rig.session, udid: "B2")
        #expect(try await rig.client.request(.simulatorBoot(device)) == .accepted)
        guard case .simulatorScreenshot(let shot) = try await rig.client.request(
            .simulatorScreenshot(SimulatorScreenshotParams(sessionID: rig.session, udid: "B2", attachTo: nil))) else {
            Issue.record("shot"); return
        }
        #expect(shot.png == Self.png)
        #expect(shot.attachmentID == nil)
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func inputBeforeAttachIsUnavailableAndAfterAttachIsAccepted() async throws {
        let worker = StubWorker()
        try await Self.run(FakeSimctl(script: []), worker: worker) { rig in
        let touch = SimulatorTouch(phase: .down, x: 0.5, y: 0.5, pointer: 0)
        let input = SimulatorInputParams(sessionID: rig.session, udid: "B2", seq: 1, events: [touch])
        guard case .failure(let error) = try await rig.client.request(.simulatorInput(input)) else { Issue.record("expected failure"); return }
        #expect(error.code == .simulatorNotAttached)
        let device = SimulatorDeviceParams(sessionID: rig.session, udid: "B2")
        // No framebuffer capability: attached without a ring.
        #expect(try await rig.client.request(.simulatorAttach(device)) == .simulatorAttached(SimulatorAttached(
            udid: "B2", streamID: SimulatorWire.streamFlag | 1, width: 0, height: 0, orientationDegrees: 0, ringName: nil)))
        #expect(try await rig.client.request(.simulatorInput(input)) == .accepted)
        #expect(await worker.requests.count == 1)
        #expect(try await rig.client.request(.simulatorDetach(device)) == .accepted)
        // The daemon keeps the released worker warm (#352): alive, but no longer attached for input.
        #expect(await worker.stopped == false)
        let next = SimulatorInputParams(sessionID: rig.session, udid: "B2", seq: 2, events: [touch])
        guard case .failure(let warm) = try await rig.client.request(.simulatorInput(next)) else { Issue.record("expected failure"); return }
        #expect(warm.code == .simulatorNotAttached)
        }
    }

    /// The daemon's stream ids come from `SimulatorLanes`: stable per (connection, udid), distinct per udid.
    @Test(.timeLimit(.minutes(1)))
    func attachStreamIDsAreAllocatedPerConnectionAndUdid() async throws {
        try await Self.run(FakeSimctl(script: [])) { rig in
            func streamID(_ udid: String) async throws -> UInt32? {
                guard case .simulatorAttached(let attached) = try await rig.client.request(
                    .simulatorAttach(SimulatorDeviceParams(sessionID: rig.session, udid: udid))) else { return nil }
                return attached.streamID
            }
            let first = try await streamID("B2")
            #expect(first == SimulatorWire.streamFlag | 1)
            #expect(try await streamID("B2") == first)
            #expect(try await streamID("A1") == SimulatorWire.streamFlag | 2)
            #expect(await rig.daemon.simulatorLanes.streamCount() == 2)
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func theDaemonsDefaultValidatorRejectsShortIDs() async throws {
        let worker = StubWorker()
        try await Self.run(FakeSimctl(script: []), worker: worker, looseIDs: false) { rig in
            let device = SimulatorDeviceParams(sessionID: rig.session, udid: "A1")
            guard case .failure(let error) = try await rig.client.request(.simulatorAttach(device)) else {
                Issue.record("expected failure"); return
            }
            #expect(error.code == .invalidRequest)
            #expect(error.message == "Not a simulator id")
            #expect(await worker.requests.isEmpty)
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func aScreenshotAttachedToAnAgentIsReadableThroughAttachmentRead() async throws {
        try await Self.run(FakeSimctl(script: [.success(Self.png)])) { rig in
        guard case .simulatorScreenshot(let shot) = try await rig.client.request(
            .simulatorScreenshot(SimulatorScreenshotParams(sessionID: rig.session, udid: "B2", attachTo: rig.agent))),
            let id = shot.attachmentID else {
            Issue.record("expected an attachment id"); return
        }
        #expect(shot.attachment?.id == id)
        #expect(shot.attachment?.mimeType == "image/png")
        guard case .attachmentData(let read) = try await rig.client.request(.attachmentRead(AttachmentReadParams(agentID: rig.agent, id: id))) else {
            Issue.record("read failed"); return
        }
        #expect(read.data == Self.png)
        #expect(read.info.mimeType == "image/png")
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func anOversizedScreenshotIsReadBackInChunksAndHostileRangesAreRefused() async throws {
        let original = try await SimulatorServiceTests.noisy()
        try await Self.run(FakeSimctl(script: [.success(original)])) { rig in
        guard case .simulatorScreenshot(let shot) = try await rig.client.request(
            .simulatorScreenshot(SimulatorScreenshotParams(sessionID: rig.session, udid: "B2", attachTo: nil))),
            let full = shot.full else {
            Issue.record("expected a full capture"); return
        }
        #expect(!full.path.isEmpty)
        var out = Data()
        while out.count < full.size {
            guard case .simulatorScreenshotChunk(let chunk) = try await rig.client.request(.simulatorScreenshotRead(
                SimulatorScreenshotReadParams(sessionID: rig.session, udid: "B2", id: full.id, offset: out.count,
                                              length: SimulatorFullCapture.maxChunkBytes))) else {
                Issue.record("chunk"); return
            }
            #expect(chunk.total == full.size)
            if chunk.data.isEmpty { break }
            out.append(chunk.data)
        }
        #expect(out == original)
        for (offset, length) in [(-1, 10), (full.size + 1, 10), (0, 0), (0, SimulatorFullCapture.maxChunkBytes + 1)] {
            guard case .failure(let error) = try await rig.client.request(.simulatorScreenshotRead(
                SimulatorScreenshotReadParams(sessionID: rig.session, udid: "B2", id: full.id, offset: offset, length: length))) else {
                Issue.record("expected failure for \(offset), \(length)"); return
            }
            #expect(error.code == .invalidRequest)
        }
        guard case .failure(let missing) = try await rig.client.request(.simulatorScreenshotRead(
            SimulatorScreenshotReadParams(sessionID: rig.session, udid: "B2", id: "nope", offset: 0, length: 10))) else {
            Issue.record("expected notFound"); return
        }
        #expect(missing.code == .notFound)
        // The daemon's cache directory belongs to the rig's service, which this rig doesn't shut down.
        try? FileManager.default.removeItem(at: URL(filePath: full.path).deletingLastPathComponent())
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func aScreenshotForAnUnknownAgentIsRefusedBeforeAnythingIsCaptured() async throws {
        let simctl = FakeSimctl(script: [.success(Self.png)])
        try await Self.run(simctl) { rig in
            let stranger = AgentID(host: rig.agent.host, local: "nobody")
            guard case .failure(let error) = try await rig.client.request(
                .simulatorScreenshot(SimulatorScreenshotParams(sessionID: rig.session, udid: "B2", attachTo: stranger))) else {
                Issue.record("expected failure"); return
            }
            #expect(error.code == .notFound)
            #expect(simctl.calls.isEmpty)
        }
    }

    /// The service's change hook is wired to the state hub (#290): a boot re-reads and pushes the new list.
    @Test(.timeLimit(.minutes(1)))
    func aBootPushesTheNewDeviceListToStateSubscribers() async throws {
        let booted = SimulatorProviderTests.listJSON.replacingOccurrences(
            of: #""udid":"B2","name":"iPhone 17","state":"Shutdown""#, with: #""udid":"B2","name":"iPhone 17","state":"Booted""#)
        let simctl = FakeSimctl(script: [
            .success(Data(SimulatorProviderTests.listJSON.utf8)),
            .success(Data()),
            .success(Data(booted.utf8)),
        ])
        try await Self.run(simctl) { rig in
            let subscription = await rig.daemon.simulatorStates.subscribe(rig.session)
            #expect(subscription.state.devices.first { $0.udid == "B2" }?.state == .shutdown)
            let answer = try await rig.client.request(.simulatorBoot(SimulatorDeviceParams(sessionID: rig.session, udid: "B2")))
            #expect(answer == .accepted)
            var events = subscription.events.makeAsyncIterator()
            let pushed = await events.next()
            #expect(pushed?.sessionID == rig.session)
            #expect(pushed?.devices.first { $0.udid == "B2" }?.state == .booted)
            await rig.daemon.simulatorStates.unsubscribe(subscription.id)
        }
    }

    /// The daemon's drain stops the hub: live streams end, polling stops, a later subscribe gets a finished stream.
    @Test(.timeLimit(.minutes(1)))
    func stoppingTheDaemonStopsTheStateHub() async throws {
        let rig = try await Self.start(FakeSimctl(script: [.success(Data(SimulatorProviderTests.listJSON.utf8))]))
        let subscription = await rig.daemon.simulatorStates.subscribe(rig.session)
        #expect(await rig.daemon.simulatorStates.isPolling)
        await rig.stop()
        var events = subscription.events.makeAsyncIterator()
        #expect(await events.next() == nil)
        #expect(await rig.daemon.simulatorStates.isPolling == false)
        #expect(await rig.daemon.simulatorStates.subscriberCount == 0)
    }

    /// A tool (agent MCP) connection over the real socket (#291): drives its own session's simulator as the holder, is
    /// denied the server streams and the kinds outside the allowlist, and its hold ends with the connection.
    @Test(.timeLimit(.minutes(1)))
    func aToolConnectionDrivesItsOwnSessionsSimulatorAndReleasesItOnClose() async throws {
        let worker = StubWorker(capabilities: ["accessibility", "keyboard"])
        await worker.setReply("uiTree", result: ["width": "402", "height": "874", "elements": "[]"])
        try await Self.run(FakeSimctl(script: []), worker: worker) { rig in
            let token = await rig.daemon.toolTokens.mint(scope: ToolScope(sessionID: rig.session, agentID: rig.agent))
            let transport = try await SocketTransport.connect(unixPath: rig.socket.path)
            let tool = await DaemonClient.open(transport: transport)
            guard case .welcome = try await tool.request(.hello(Hello(protocolVersion: ProtocolVersion.current, clientKind: .tool, token: token))) else {
                Issue.record("expected welcome"); await tool.close(); return
            }
            let device = SimulatorDeviceParams(sessionID: rig.session, udid: "B2")
            guard case .simulatorAttached = try await tool.request(.simulatorAttach(device)) else {
                Issue.record("attach"); await tool.close(); return
            }
            #expect(try await tool.request(.simulatorUITree(device)) == .simulatorUITree(SimulatorUITree(width: 402, height: 874, elements: [])))
            #expect(try await tool.request(.simulatorText(SimulatorTextParams(sessionID: rig.session, udid: "B2", text: "hi"))) == .accepted)
            // The tool holds the device: another connection that never attached is refused its input.
            guard case .failure(let refused) = try await rig.client.request(.simulatorUITree(device)) else {
                Issue.record("expected the non-holder to be refused"); await tool.close(); return
            }
            #expect(refused.code == .simulatorNotAttached)
            // #1286: the tab's rotate and recover are the tool's too; erase only for a device its checkout owns (not this one).
            let left = SimulatorRotateParams(sessionID: rig.session, udid: "B2", direction: .left)
            guard case .simulatorRotated = try await tool.request(.simulatorRotate(left)) else {
                Issue.record("the tool's rotate was refused"); await tool.close(); return
            }
            #expect(try await tool.request(.simulatorRecover(device)) == .accepted)
            let stranger = SessionID(host: rig.session.host, local: "elsewhere")
            let denied: [Request] = [
                .simulatorSubscribe(SessionTarget(sessionID: rig.session)), .simulatorUnsubscribe(SessionTarget(sessionID: rig.session)),
                .simulatorErase(device),
                .simulatorUITree(SimulatorDeviceParams(sessionID: stranger, udid: "B2")),
                .simulatorList(SessionTarget(sessionID: stranger)),
            ]
            for request in denied {
                guard case .failure(let error) = try await tool.request(request) else { Issue.record("\(request.method) passed"); continue }
                #expect(error.message.contains("not allowed for this tool"), "\(request.method): \(error.message)")
            }
            #expect(await worker.stopped == false)
            await tool.close()
            // The tool's connection ending released its last hold: the worker goes warm (#352), detached for clients.
            #expect(await waitFor { await rig.daemon.simulators.isWarm(udid: "B2") })
            #expect(await worker.stopped == false)
            #expect(await rig.daemon.simulators.isAttached("B2") == false)
        }
    }

    /// A tool connection opened for `scope`.
    private static func openTool(_ rig: Rig, scope: ToolScope) async throws -> DaemonClient? {
        let token = await rig.daemon.toolTokens.mint(scope: scope)
        let tool = await DaemonClient.open(transport: try await SocketTransport.connect(unixPath: rig.socket.path))
        guard case .welcome = try await tool.request(.hello(Hello(protocolVersion: ProtocolVersion.current, clientKind: .tool, token: token))) else {
            await tool.close(); return nil
        }
        return tool
    }

    /// Devices are host-wide: a tool attaching a udid another connection already holds becomes a holder too and may
    /// then drive it (a non-holder is refused).
    @Test(.timeLimit(.minutes(1)))
    func aToolAttachingAnAlreadyHeldDeviceBecomesAHolderAndMayDriveIt() async throws {
        let worker = StubWorker(capabilities: ["accessibility", "keyboard"])
        await worker.setReply("uiTree", result: ["width": "402", "height": "874", "elements": "[]"])
        try await Self.run(FakeSimctl(script: []), worker: worker) { rig in
            let scope = ToolScope(sessionID: rig.session, agentID: rig.agent)
            guard let first = try await Self.openTool(rig, scope: scope), let second = try await Self.openTool(rig, scope: scope) else {
                Issue.record("tool connections"); return
            }
            let device = SimulatorDeviceParams(sessionID: rig.session, udid: "B2")
            let typed = Request.simulatorText(SimulatorTextParams(sessionID: rig.session, udid: "B2", text: "hi"))
            guard case .simulatorAttached = try await first.request(.simulatorAttach(device)) else { Issue.record("attach"); return }
            guard case .failure(let refused) = try await second.request(.simulatorUITree(device)) else {
                Issue.record("expected the non-holder to be refused"); return
            }
            #expect(refused.code == .simulatorNotAttached)
            guard case .simulatorAttached = try await second.request(.simulatorAttach(device)) else { Issue.record("attach 2"); return }
            #expect(try await second.request(.simulatorUITree(device)) == .simulatorUITree(SimulatorUITree(width: 402, height: 874, elements: [])))
            #expect(try await second.request(typed) == .accepted)
            let touch = SimulatorTouch(phase: .down, x: 0.5, y: 0.5, pointer: 0)
            #expect(try await second.request(.simulatorInput(SimulatorInputParams(sessionID: rig.session, udid: "B2", seq: 1, events: [touch]))) == .accepted)
            await first.close()
            await second.close()
        }
    }

    /// A successful tool screenshot with an own-session `attachTo` commits the attachment to that agent; an agent of
    /// another session is denied before anything is captured.
    @Test(.timeLimit(.minutes(1)))
    func aToolScreenshotAttachesToItsOwnSessionsAgentAndIsDeniedForAnotherSessions() async throws {
        let simctl = FakeSimctl(script: [.success(Self.png)])
        try await Self.run(simctl) { rig in
            let other = try await GitFixture.makeRepository(in: rig.temp.url, name: "other")
            guard let otherHome = try await rig.client.addProjectWithRootSession(path: other.path)?.session,
                  let otherAgent = await rig.daemon.manager.store.session(otherHome)?.agents.first?.id,
                  let tool = try await Self.openTool(rig, scope: ToolScope(sessionID: rig.session, agentID: rig.agent)) else {
                Issue.record("setup"); return
            }
            guard case .failure(let denied) = try await tool.request(
                .simulatorScreenshot(SimulatorScreenshotParams(sessionID: rig.session, udid: "B2", attachTo: otherAgent))) else {
                Issue.record("expected denial"); await tool.close(); return
            }
            #expect(denied.message.contains("not allowed for this tool"))
            #expect(simctl.calls.isEmpty)
            guard case .simulatorScreenshot(let shot) = try await tool.request(
                .simulatorScreenshot(SimulatorScreenshotParams(sessionID: rig.session, udid: "B2", attachTo: rig.agent))),
                  let id = shot.attachmentID else {
                Issue.record("expected an attachment id"); await tool.close(); return
            }
            #expect(shot.png == Self.png)
            guard case .attachmentData(let read) = try await rig.client.request(.attachmentRead(AttachmentReadParams(agentID: rig.agent, id: id))) else {
                Issue.record("attachment not committed to the agent"); await tool.close(); return
            }
            #expect(read.data == Self.png)
            await tool.close()
        }
    }
}
