import CryptoKit
import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// A remote connection's `simulator.*` requests are admitted only under the request's session topic, and a screenshot
/// is attached only to an agent of that session.
@Suite(.serialized, .timeLimit(.minutes(1))) struct RemoteSimulatorTests {
    struct Rig {
        static let host = HostID(rawValue: "t")
        static let session = SessionID(host: host, local: "s")
        static let other = SessionID(host: host, local: "other")
        static let project = ProjectID(host: host, local: "p")
        static let agent = AgentID(host: host, local: "agent")
        static let foreign = AgentID(host: host, local: "foreign")

        let f: RemoteFixture
        let temp: TempDir
        let session = Self.session
        let other = Self.other

        /// Runs `body` over a fresh rig; the rig is torn down on every path, thrown errors included.
        static func run(_ body: (Rig) async throws -> Void) async throws {
            let temp = try TempDir()
            let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
            try paths.createDirectories()
            try FileManager.default.createDirectory(at: paths.projectDirectory(project), withIntermediateDirectories: true)
            let service = AttachmentService(store: AttachmentStore(paths: paths, host: host), locate: { agent in
                switch agent {
                case Self.agent: (project, session)
                case Self.foreign: (project, other)
                default: nil
                }
            })
            let f = try await RemoteFixture(
                sessions: FakeSessions(agents: [agent: session, foreign: other]), attachments: service
            )
            let rig = Rig(f: f, temp: temp)
            do { try await body(rig) } catch {
                await f.finish()
                temp.remove()
                throw error
            }
            await f.finish()
            temp.remove()
        }

        func pairedPeer(key: Curve25519.KeyAgreement.PrivateKey = .init()) async throws -> Peer {
            try await f.pair(key)
            let (peer, _, _) = try await f.remoteClient(key: key, source: "10.0.0.1")
            try await peer.hello()
            return peer
        }

        func requests(for session: SessionID) -> [Request] {
            let device = SimulatorDeviceParams(sessionID: session, udid: "B2")
            return [
                .simulatorList(SessionTarget(sessionID: session)), .simulatorBoot(device), .simulatorShutdown(device),
                .simulatorAttach(device), .simulatorDetach(device),
                .simulatorControl(SimulatorControlParams(sessionID: session, udid: "B2", setting: .appearance, value: "dark")),
                .simulatorInput(SimulatorInputParams(sessionID: session, udid: "B2", seq: 1, events: [])),
                .simulatorPointer(SimulatorPointerParams(sessionID: session, udid: "B2", events: [.begin])),
                .simulatorScreenshot(SimulatorScreenshotParams(sessionID: session, udid: "B2", attachTo: nil)),
                .simulatorScreenshotRead(SimulatorScreenshotReadParams(sessionID: session, udid: "B2", id: "x", offset: 0, length: 1)),
                .simulatorRecover(device), .simulatorButton(SimulatorButtonParams(sessionID: session, udid: "B2", button: .home)),
                .simulatorRotate(SimulatorRotateParams(sessionID: device.sessionID, udid: device.udid)), .simulatorErase(device), .simulatorOpenTab(SimulatorOpenTabParams(sessionID: session, udid: "B2")),
                .simulatorSetTabDevice(SimulatorTabDeviceParams(sessionID: session, tabID: SimulatorTabID(host: Self.host, local: "tab"), udid: "B2")),
                .simulatorSetSound(SimulatorSoundParams(sessionID: session, udid: "B2", on: true)),
            ] + ToolScopeRoutingTests.simulatorNotesSamples(session)
        }
    }

    private func expectRefused(_ peer: Peer, _ request: Request, code: ProtocolError.Code, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        guard case .failure(let error) = try await peer.request(request) else {
            Issue.record("\(request.method) passed", sourceLocation: sourceLocation); return
        }
        #expect(error.code == code, "\(request.method)", sourceLocation: sourceLocation)
    }

    private func simulatorMethods(_ rig: Rig) async -> [String] {
        await rig.f.handler.methods.filter { $0.hasPrefix("simulator.") }
    }

    @Test func everySimulatorRequestNeedsTheSessionTopic() async throws {
        try await Rig.run { rig in
            let peer = try await rig.pairedPeer()
            for request in rig.requests(for: rig.session) { try await expectRefused(peer, request, code: .notSubscribed) }
            #expect(await simulatorMethods(rig).isEmpty)
            // Another session's topic doesn't help.
            #expect(try await peer.request(.sub(.session(rig.other))) == .accepted)
            for request in rig.requests(for: rig.session) { try await expectRefused(peer, request, code: .notSubscribed) }
            #expect(await simulatorMethods(rig).isEmpty)
            // Joined: every request reaches the handler.
            #expect(try await peer.request(.sub(.session(rig.session))) == .accepted)
            for request in rig.requests(for: rig.session) {
                #expect(try await peer.request(request) == .accepted, "\(request.method)")
            }
            #expect(await simulatorMethods(rig).count == 24)
        }
    }

    @Test func aScreenshotMayOnlyBeAttachedToAnAgentOfTheRequestsSession() async throws {
        try await Rig.run { rig in
            let peer = try await rig.pairedPeer()
            #expect(try await peer.request(.sub(.session(rig.session))) == .accepted)
            #expect(try await peer.request(.sub(.session(rig.other))) == .accepted)
            func shot(_ agent: AgentID) -> Request {
                .simulatorScreenshot(SimulatorScreenshotParams(sessionID: rig.session, udid: "B2", attachTo: agent))
            }
            // Joined to both sessions, but the agent belongs to the other one.
            try await expectRefused(peer, shot(Rig.foreign), code: .notFound)
            try await expectRefused(peer, shot(AgentID(host: Rig.host, local: "nobody")), code: .notFound)
            #expect(await simulatorMethods(rig).isEmpty)
            #expect(try await peer.request(shot(Rig.agent)) == .accepted)
            #expect(await simulatorMethods(rig) == ["simulator.screenshot"])
        }
    }

    /// A remote peer never learns the daemon's temp path (`full.path == ""`), yet the capture is still read in chunks.
    @Test func aRemoteConnectionsOversizedScreenshotCarriesNoPath() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let original = try await SimulatorServiceTests.noisy()
        let cache = ScreenshotCache()
        let service = SimulatorService(simctl: FakeSimctl(responses: [original]), workerFactory: { _ in StubWorker() },
                                       attachments: RecordingAttacher(), validator: SimulatorProvider.validateLoose,
                                       screenshotCache: cache)
        let handler = RequestHandler(manager: f.manager, store: f.store, agents: f.agents, terminals: f.terminals,
                                     hostID: ManagerFixture.host, gate: .test, simulators: service)
        let session = Rig.session
        let response = await handler.handle(
            .simulatorScreenshot(SimulatorScreenshotParams(sessionID: session, udid: "B2", attachTo: nil)),
            connection: UUID(), isRemote: true)
        guard case .simulatorScreenshot(let shot) = response, let full = shot.full else {
            Issue.record("expected a full capture: \(response)")
            await cache.removeAll()
            return
        }
        #expect(full.path.isEmpty)
        let reply = await handler.handle(
            .simulatorScreenshotRead(SimulatorScreenshotReadParams(sessionID: session, udid: "B2", id: full.id, offset: 0, length: 16)),
            connection: UUID(), isRemote: true)
        if case .simulatorScreenshotChunk(let chunk) = reply {
            #expect(chunk.data == original.prefix(16))
            #expect(chunk.total == full.size)
        } else { Issue.record("expected a chunk: \(reply)") }
        await cache.removeAll()
    }
}
