import CryptoKit
import Foundation
import PercolatorProtocol
import Synchronization
import Testing
@testable import PercolatorCore

/// Video lane data frames through `DaemonServer`: a remote connection's lane messages count only under the stream's
/// session topic; local connections need none; garbage never drops the connection; a disconnect stops the encoder;
/// terminal input still reaches terminals.
@Suite(.serialized, .timeLimit(.minutes(1))) struct SimulatorLaneRoutingTests {
    static let host = HostID(rawValue: "t")
    static let session = SessionID(host: host, local: "s")
    static let terminal = TerminalID(host: host, local: "term")

    /// Answers `simulator.attach` with a stream the lanes allocate for the requesting connection (as `RequestHandler`
    /// does); every other request goes to the fixture's handler.
    struct AttachingHandler: RequestHandling {
        let inner: RemoteTestHandler
        let lanes: SimulatorLanes

        func handle(_ request: Request) async -> Response { await inner.handle(request) }

        func handle(_ request: Request, connection: UUID, isRemote: Bool, scope: ToolScope?) async -> Response {
            guard case .simulatorAttach(let params) = request else { return await inner.handle(request) }
            let stream = await lanes.allocateStreamID(connection: connection, udid: params.udid, sessionID: params.sessionID)
            return .simulatorAttached(SimulatorAttached(udid: params.udid, streamID: stream, width: 4, height: 2, orientationDegrees: 0, ringName: nil))
        }

        func connectionEnded(_ connection: UUID) async { await inner.connectionEnded(connection) }
    }

    /// Records terminal input.
    actor RecordingTerminals: TerminalAttaching {
        private(set) var writes: [Data] = []
        private(set) var typists: [Typist] = []

        func startAttach(_ id: TerminalID, answersQueries: Bool) async throws -> TerminalAttachment {
            let info = TerminalInfo(id: id, name: "t", command: nil, cwd: "/", createdAt: Date(timeIntervalSince1970: 0))
            return TerminalAttachment(info: info, cols: 80, rows: 24, replayStart: 0, replay: Data(), replayEnd: 0, liveStart: 0, snapshot: false,
                                      subscriber: TerminalSubscriber(start: 0, limit: 1024), detach: {})
        }

        func write(_ bytes: Data, to id: TerminalID, by typist: Typist) async -> Bool {
            writes.append(bytes)
            typists.append(typist)
            return true
        }
    }

    struct Rig {
        let f: RemoteFixture
        let bank: FakeEncoderBank
        let lanes: SimulatorLanes
        let terminals: RecordingTerminals

        static func run(_ body: (Rig) async throws -> Void) async throws {
            let bank = FakeEncoderBank()
            let lanes = SimulatorLanes(makeLane: { udid in
                VideoEncodeLane(udid: udid, ring: FakeRing(), makeEncoder: bank.factory, clock: ContinuousClock(),
                                startInterval: .zero, tick: .milliseconds(2), watchdogInterval: .seconds(3600))
            })
            let terminals = RecordingTerminals()
            let late = LateHandler(lanes: lanes)
            let f = try await RemoteFixture(terminals: terminals, simulatorLanes: lanes, serverHandler: late)
            late.holder.withLock { $0 = f.handler }
            let rig = Rig(f: f, bank: bank, lanes: lanes, terminals: terminals)
            do { try await body(rig) } catch {
                await f.finish()
                throw error
            }
            await f.finish()
        }

        func remote() async throws -> Peer {
            let key = Curve25519.KeyAgreement.PrivateKey()
            try await f.pair(key)
            let (peer, _, _) = try await f.remoteClient(key: key, source: "10.0.0.1")
            try await peer.hello()
            return peer
        }

        func attach(_ peer: Peer, session: SessionID = SimulatorLaneRoutingTests.session) async throws -> UInt32 {
            let response = try await peer.request(.simulatorAttach(SimulatorDeviceParams(sessionID: session, udid: "A1")))
            guard case .simulatorAttached(let attached) = response else { throw PeerError.unexpected("\(response)") }
            return attached.streamID
        }

        func start(_ peer: Peer, stream: UInt32) async throws {
            try await peer.transport.send(SimulatorLaneMessage.start(version: 1, epoch: 1, maxLongSide: 0, codecPrefs: [.h264]).frame(streamID: stream))
        }
    }

    /// `AttachingHandler` over the fixture's own handler, which exists only once the fixture does.
    final class LateHandler: RequestHandling, Sendable {
        let holder = Mutex<RemoteTestHandler?>(nil)
        let lanes: SimulatorLanes

        init(lanes: SimulatorLanes) { self.lanes = lanes }

        private var handler: AttachingHandler? { holder.withLock { $0 }.map { AttachingHandler(inner: $0, lanes: lanes) } }

        func handle(_ request: Request) async -> Response { await handler?.handle(request) ?? .accepted }

        func handle(_ request: Request, connection: UUID, isRemote: Bool, scope: ToolScope?) async -> Response {
            await handler?.handle(request, connection: connection, isRemote: isRemote, scope: scope) ?? .accepted
        }

        func connectionEnded(_ connection: UUID) async { await handler?.connectionEnded(connection) }
    }

    @Test func aRemoteStartWithoutTheSessionTopicIsIgnored() async throws {
        try await Rig.run { rig in
            let peer = try await rig.remote()
            #expect(try await peer.request(.sub(.session(Self.session))) == .accepted)
            let stream = try await rig.attach(peer)
            #expect(try await peer.request(.unsub(.session(Self.session))) == .accepted)
            try await rig.start(peer, stream: stream)
            // Answered after the start: the read loop has handled it.
            #expect(try await peer.request(.sub(.session(Self.session))) == .accepted)
            #expect(rig.bank.count == 0)
            // Joined: the same start is admitted.
            try await rig.start(peer, stream: stream)
            #expect(await pollUntil { rig.bank.count == 1 })
        }
    }

    @Test func aRemoteDisconnectStopsItsEncoder() async throws {
        try await Rig.run { rig in
            let peer = try await rig.remote()
            #expect(try await peer.request(.sub(.session(Self.session))) == .accepted)
            let stream = try await rig.attach(peer)
            try await rig.start(peer, stream: stream)
            #expect(await pollUntil { rig.bank.count == 1 })
            peer.transport.cancel()
            #expect(await pollUntil { rig.bank.all.first?.isStopped == true })
            #expect(await pollUntil { await rig.lanes.streamCount() == 0 })
        }
    }

    @Test func leavingTheSessionTopicEndsItsLaneSubscription() async throws {
        try await Rig.run { rig in
            let peer = try await rig.remote()
            #expect(try await peer.request(.sub(.session(Self.session))) == .accepted)
            let stream = try await rig.attach(peer)
            try await rig.start(peer, stream: stream)
            #expect(await pollUntil { rig.bank.count == 1 })
            #expect(try await peer.request(.unsub(.session(Self.session))) == .accepted)
            #expect(rig.bank.all.first?.isStopped == true)
            #expect(await rig.lanes.lane(for: "A1")?.subscriberCount == 0)
        }
    }

    /// Two sessions' tabs of one device on one remote connection share a stream: leaving one session's topic keeps the
    /// stream and the lane subscription (the other topic still admits it); leaving the last one ends the subscription.
    @Test func twoSessionsSharingAStreamKeepItUntilTheLastTopicIsLeft() async throws {
        let other = SessionID(host: Self.host, local: "other")
        try await Rig.run { rig in
            let peer = try await rig.remote()
            #expect(try await peer.request(.sub(.session(Self.session))) == .accepted)
            #expect(try await peer.request(.sub(.session(other))) == .accepted)
            let stream = try await rig.attach(peer)
            #expect(try await rig.attach(peer, session: other) == stream)
            try await rig.start(peer, stream: stream)
            #expect(await pollUntil { rig.bank.count == 1 })

            #expect(try await peer.request(.unsub(.session(Self.session))) == .accepted)
            #expect(rig.bank.all.first?.isStopped == false)
            #expect(await rig.lanes.lane(for: "A1")?.subscriberCount == 1)
            #expect(await rig.lanes.streamCount() == 1)
            // Still admitted under the other session's topic: a restart reaches the lane.
            try await peer.transport.send(SimulatorLaneMessage.start(version: 1, epoch: 2, maxLongSide: 0, codecPrefs: [.h264])
                .frame(streamID: stream))
            #expect(try await peer.request(.sub(.session(Self.session))) == .accepted)   // read loop past the start
            #expect(await rig.lanes.lane(for: "A1")?.subscriberCount == 1)
            #expect(try await peer.request(.unsub(.session(Self.session))) == .accepted)

            #expect(try await peer.request(.unsub(.session(other))) == .accepted)
            #expect(rig.bank.all.allSatisfy { $0.isStopped })
            #expect(await rig.lanes.lane(for: "A1")?.subscriberCount == 0)
            #expect(await rig.lanes.streamCount() == 1, "the stream stays for a later sub + start")
        }
    }

    @Test func garbageLaneBytesLeaveTheConnectionUp() async throws {
        try await Rig.run { rig in
            let peer = try await rig.f.local()
            let stream = try await rig.attach(peer)
            try await peer.transport.send(TerminalData(streamID: stream, offset: 0, bytes: Data([0xEE, 1, 2, 3])).frame())
            try await peer.transport.send(TerminalData(streamID: SimulatorWire.streamFlag | 0x777, offset: 0, bytes: Data([1])).frame())
            #expect(try await peer.request(.sub(.session(Self.session))) == .accepted)
            #expect(rig.bank.count == 0)
            // A local connection needs no topic.
            try await rig.start(peer, stream: stream)
            #expect(await pollUntil { rig.bank.count == 1 })
        }
    }

    @Test func terminalInputStillReachesTerminals() async throws {
        try await Rig.run { rig in
            let peer = try await rig.f.local()
            let response = try await peer.request(.terminalSubscribe(TerminalSubscribeParams(terminalID: Self.terminal, streamID: 3)))
            guard case .terminalStream = response else { Issue.record("\(response)"); return }
            let stream = try await rig.attach(peer)
            try await rig.start(peer, stream: stream)
            try await peer.transport.send(TerminalData(streamID: 3, offset: 0, bytes: Data("ls\n".utf8)).frame())
            #expect(await pollUntil { await rig.terminals.writes == [Data("ls\n".utf8)] })
            #expect(await pollUntil { rig.bank.count == 1 })
        }
    }
}
