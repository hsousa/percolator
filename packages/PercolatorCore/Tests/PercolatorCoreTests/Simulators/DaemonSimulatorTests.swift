import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// `simulator.*` over a real daemon socket, with a fake simctl and worker.
@Suite struct DaemonSimulatorTests {
    private static let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x01])
    /// The state hub never polls here: a poll would take a scripted `simctl list` response meant for a later call.
    private static let noPoll: Duration = .seconds(3600)

    private struct Rig {
        let temp: TempDir
        let daemon: Daemon
        let client: DaemonClient
        let session: SessionID
        let agent: AgentID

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
        guard case .project(let project) = try await client.request(.projectAdd(ProjectAddParams(path: repo.path))),
              let home = project.homeSessionID,
              let agent = await daemon.manager.store.session(home)?.agents.first?.id else {
            throw SetupFailed()
        }
        return Rig(temp: temp, daemon: daemon, client: client, session: home, agent: agent)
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
        #expect(error.code == .simulatorUnavailable)
        let device = SimulatorDeviceParams(sessionID: rig.session, udid: "B2")
        // No framebuffer capability: attached without a ring.
        #expect(try await rig.client.request(.simulatorAttach(device)) == .simulatorAttached(SimulatorAttached(
            udid: "B2", streamID: SimulatorWire.streamFlag | 1, width: 0, height: 0, orientationDegrees: 0, ringName: nil)))
        #expect(try await rig.client.request(.simulatorInput(input)) == .accepted)
        #expect(await worker.requests.count == 1)
        #expect(try await rig.client.request(.simulatorDetach(device)) == .accepted)
        #expect(await worker.stopped)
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

    @Test(.timeLimit(.minutes(1)))
    func toolScopedConnectionsAreDeniedEverySimulatorRequest() async throws {
        let rig = try await ToolConnectionTests.rig()
        var opened: DaemonClient?
        do {
            let scope = try rig.scope(of: rig.mine)
            let token = await rig.tokens.mint(scope: scope)
            let (client, response) = try await ToolConnectionTests.hello(rig, kind: .tool, token: token)
            opened = client
            guard case .welcome = response else { Issue.record("expected welcome"); await client.close(); await rig.teardown(); return }
            let device = SimulatorDeviceParams(sessionID: rig.mine.id, udid: "B2")
            let requests: [Request] = [
                .simulatorList(SessionTarget(sessionID: rig.mine.id)), .simulatorBoot(device), .simulatorShutdown(device),
                .simulatorAttach(device), .simulatorDetach(device),
                .simulatorControl(SimulatorControlParams(sessionID: rig.mine.id, udid: "B2", setting: .appearance, value: "dark")),
                .simulatorInput(SimulatorInputParams(sessionID: rig.mine.id, udid: "B2", seq: 1, events: [])),
                .simulatorScreenshot(SimulatorScreenshotParams(sessionID: rig.mine.id, udid: "B2", attachTo: nil)),
                .simulatorSubscribe(SessionTarget(sessionID: rig.mine.id)), .simulatorUnsubscribe(SessionTarget(sessionID: rig.mine.id)),
            ]
            for request in requests {
                guard case .failure(let error) = try await client.request(request) else { Issue.record("\(request.method) passed"); continue }
                #expect(error.message.contains("not allowed for this tool"), "\(request.method): \(error.message)")
            }
        } catch {
            await opened?.close()
            await rig.teardown()
            throw error
        }
        await opened?.close()
        await rig.teardown()
    }
}
