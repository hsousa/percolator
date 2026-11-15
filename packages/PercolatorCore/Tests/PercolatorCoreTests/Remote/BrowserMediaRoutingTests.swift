import CryptoKit
import Foundation
import PercolatorProtocol
import Synchronization
import Testing
@testable import PercolatorCore

/// Browser media (#317) through `DaemonServer`: the attach is gated on the tab's session topic for a remote connection,
/// lane frames on a browser id reach `BrowserMedia` (simulator ids the lanes: one shared id space, never colliding),
/// `unsub` ends that connection's streams with `browser.media.ended{unsubscribed}`, a disconnect ends them silently,
/// garbage never drops the connection.
@Suite(.serialized, .timeLimit(.minutes(1))) struct BrowserMediaRoutingTests {
    static let host = HostID(rawValue: "t")
    static let session = SessionID(host: host, local: "s")
    static let tab = BrowserTabID(host: host, local: "tab")

    /// Answers `browser.media.attach`/`detach` with `BrowserMedia` and `simulator.attach` with the lanes, for the
    /// requesting connection (as `RequestHandler` does); everything else goes to the fixture's handler.
    final class MediaHandler: RequestHandling, Sendable {
        let holder = Mutex<RemoteTestHandler?>(nil)
        let media: BrowserMedia
        let lanes: SimulatorLanes

        init(media: BrowserMedia, lanes: SimulatorLanes) {
            self.media = media
            self.lanes = lanes
        }

        private var inner: RemoteTestHandler? { holder.withLock { $0 } }

        func handle(_ request: Request) async -> Response { await inner?.handle(request) ?? .accepted }

        func handle(_ request: Request, connection: UUID, isRemote: Bool, scope: ToolScope?) async -> Response {
            switch request {
            case .browserMediaAttach(let params):
                do {
                    return .browserMedia(try await media.attach(params, connection: connection, session: BrowserMediaRoutingTests.session))
                } catch let error as ProtocolError {
                    return .failure(error)
                } catch {
                    return .failure(ProtocolError(code: .internalError, message: "\(error)"))
                }
            case .browserMediaDetach(let params):
                await media.detach(params, connection: connection)
                return .accepted
            case .simulatorAttach(let params):
                let stream = await lanes.allocateStreamID(connection: connection, udid: params.udid, sessionID: params.sessionID)
                return .simulatorAttached(SimulatorAttached(udid: params.udid, streamID: stream, width: 4, height: 2, orientationDegrees: 0, ringName: nil))
            default:
                return await inner?.handle(request, connection: connection, isRemote: isRemote, scope: scope) ?? .accepted
            }
        }

        func connectionEnded(_ connection: UUID) async { await inner?.connectionEnded(connection) }
    }

    struct Rig {
        let f: RemoteFixture
        let host: FakeMediaHost
        let media: BrowserMedia
        let ids: VideoStreamIDs
        let bank: FakeEncoderBank

        static func run(_ body: (Rig) async throws -> Void) async throws {
            let ids = VideoStreamIDs()
            let bank = FakeEncoderBank()
            let lanes = SimulatorLanes(makeLane: { udid in
                VideoEncodeLane(udid: udid, ring: FakeRing(), makeEncoder: bank.factory, clock: ContinuousClock(),
                                startInterval: .zero, tick: .milliseconds(2), watchdogInterval: .seconds(3600))
            }, ids: ids)
            let host = FakeMediaHost()
            let media = BrowserMedia(host: host, ids: ids)
            let handler = MediaHandler(media: media, lanes: lanes)
            let f = try await RemoteFixture(sessions: FakeSessions(browserTabs: [BrowserMediaRoutingTests.tab: BrowserMediaRoutingTests.session]),
                                            simulatorLanes: lanes, browserMedia: media, videoStreams: ids, serverHandler: handler)
            handler.holder.withLock { $0 = f.handler }
            let rig = Rig(f: f, host: host, media: media, ids: ids, bank: bank)
            do { try await body(rig) } catch {
                host.releaseAll()
                await media.stop()
                await f.finish()
                throw error
            }
            host.releaseAll()
            await media.stop()
            await f.finish()
        }

        func remote() async throws -> Peer {
            let key = Curve25519.KeyAgreement.PrivateKey()
            try await f.pair(key)
            let (peer, _, _) = try await f.remoteClient(key: key, source: "10.0.0.1")
            try await peer.hello()
            return peer
        }

        static let attachParams = BrowserMediaAttachParams(tabID: BrowserMediaRoutingTests.tab, maxPixels: 1280 * 720, maxFps: 30, codecs: [.h264])

        func attach(_ peer: Peer) async throws -> BrowserMediaAttached {
            let response = try await peer.request(.browserMediaAttach(Self.attachParams))
            guard case .browserMedia(let attached) = response else { throw PeerError.unexpected("\(response)") }
            return attached
        }

        func start(_ peer: Peer, _ attached: BrowserMediaAttached) async throws {
            try await peer.transport.send(SimulatorLaneMessage.start(version: 1, epoch: attached.epoch, maxLongSide: 0, codecPrefs: [.h264])
                .frame(streamID: attached.streamID))
            // Answered after the start: the read loop has routed it.
            _ = try await peer.request(.sub(.session(BrowserMediaRoutingTests.session)))
        }

        /// Host `stop`s sent. A session ends at once but its `stop` goes out through the control pump (#710:
        /// read right after `sessionCount() == 0` it was sometimes still queued), so wait for the pump first.
        func stops() async -> [HostMediaControl] {
            await media.controlsSent()
            return host.medias.flatMap(\.sent).filter { if case .stop = $0 { true } else { false } }
        }

        func encodes() async -> [HostMediaControl] {
            await media.controlsSent()
            return host.medias.flatMap(\.sent).filter { if case .encode = $0 { true } else { false } }
        }
    }

    @Test func aRemoteAttachNeedsTheTopicAndItsStartReachesTheMedia() async throws {
        try await Rig.run { rig in
            let peer = try await rig.remote()
            guard case .failure(let error) = try await peer.request(.browserMediaAttach(Rig.attachParams)) else {
                Issue.record("attached without the topic"); return
            }
            #expect(error.code == .notSubscribed)
            guard case .failure(let detachError) = try await peer.request(.browserMediaDetach(BrowserMediaDetachParams(tabID: Self.tab))) else {
                Issue.record("detached without the topic"); return
            }
            #expect(detachError.code == .notSubscribed)
            #expect(await rig.media.sessionCount() == 0)
            #expect(try await peer.request(.sub(.session(Self.session))) == .accepted)
            let attached = try await rig.attach(peer)
            #expect(SimulatorWire.isVideoStream(attached.streamID) && attached.epoch == 1)
            try await rig.start(peer, attached)
            #expect(await pollUntil { await rig.encodes().count == 1 })
        }
    }

    /// The server awaits `route` in the connection's read loop: a start whose media connect is pending must not hold the
    /// next frame (here a request) of that connection.
    @Test func aPendingMediaConnectDoesNotBlockTheReadLoop() async throws {
        try await Rig.run { rig in
            let peer = try await rig.remote()
            #expect(try await peer.request(.sub(.session(Self.session))) == .accepted)
            let attached = try await rig.attach(peer)
            rig.host.hold(.open)
            let answered = Mutex(false)
            Task {
                // Lane start, then a request on the same connection: answered only once the read loop got past the start.
                try? await rig.start(peer, attached)
                answered.withLock { $0 = true }
            }
            var bounded = 0
            while !answered.withLock({ $0 }), bounded < 500, !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(10)) } catch { break }
                bounded += 1
            }
            #expect(answered.withLock { $0 }, "the request after the start was answered while the connect was pending")
            #expect(rig.host.waiting(.open) == 1)
            rig.host.release(.open)
            #expect(await pollUntil { await rig.encodes().count == 1 })
        }
    }

    @Test func aRemoteStartAfterLeavingTheTopicIsIgnored() async throws {
        try await Rig.run { rig in
            let peer = try await rig.remote()
            #expect(try await peer.request(.sub(.session(Self.session))) == .accepted)
            let attached = try await rig.attach(peer)
            // Leaving the topic ends the (unstarted) session silently; its id is gone.
            #expect(try await peer.request(.unsub(.session(Self.session))) == .accepted)
            #expect(await rig.media.sessionCount() == 0)
            try await peer.transport.send(SimulatorLaneMessage.start(version: 1, epoch: 1, maxLongSide: 0, codecPrefs: [.h264])
                .frame(streamID: attached.streamID))
            #expect(try await peer.request(.sub(.session(Self.session))) == .accepted)
            #expect(await rig.encodes().isEmpty)
        }
    }

    /// `unsub` ends that connection's started stream with `browser.media.ended{unsubscribed}`; a second viewer of the
    /// same tab keeps streaming.
    @Test func unsubEndsOnlyThatConnectionsStream() async throws {
        try await Rig.run { rig in
            let one = try await rig.remote()
            let two = try await rig.f.local()
            #expect(try await one.request(.sub(.session(Self.session))) == .accepted)
            let first = try await rig.attach(one)
            let second = try await rig.attach(two)
            try await rig.start(one, first)
            try await rig.start(two, second)
            #expect(await pollUntil { await rig.encodes().count == 2 })
            let id = try await one.send(.unsub(.session(Self.session)))
            var answered = false
            var ended: BrowserMediaEnded?
            while !answered || ended == nil {
                guard let envelope = await one.next() else { break }
                switch envelope {
                case .response(let answer, _) where answer == id: answered = true
                case .browserMediaEnded(let value): ended = value
                default: continue
                }
            }
            #expect(ended == BrowserMediaEnded(tabID: Self.tab, streamID: first.streamID, reason: .unsubscribed))
            #expect(await rig.media.sessionCount() == 1, "the other viewer keeps its stream")
            #expect(await rig.stops().count == 1)
        }
    }

    /// One connection: a simulator lane id and a browser media id come from one counter, never collide, and each data
    /// frame routes to its owner.
    @Test func simulatorAndBrowserIdsShareTheSpaceAndRouteToTheirOwner() async throws {
        try await Rig.run { rig in
            let peer = try await rig.remote()
            #expect(try await peer.request(.sub(.session(Self.session))) == .accepted)
            let response = try await peer.request(.simulatorAttach(SimulatorDeviceParams(sessionID: Self.session, udid: "A1")))
            guard case .simulatorAttached(let simulator) = response else { throw PeerError.unexpected("\(response)") }
            let browser = try await rig.attach(peer)
            #expect(simulator.streamID != browser.streamID)
            #expect(simulator.streamID == SimulatorWire.streamFlag | 1 && browser.streamID == SimulatorWire.streamFlag | 2)
            try await rig.start(peer, browser)
            #expect(await pollUntil { await rig.encodes().count == 1 })
            #expect(rig.bank.count == 0, "the browser start never reached the lanes")
            try await peer.transport.send(SimulatorLaneMessage.start(version: 1, epoch: 1, maxLongSide: 0, codecPrefs: [.h264])
                .frame(streamID: simulator.streamID))
            #expect(await pollUntil { rig.bank.count == 1 })
            #expect(await rig.encodes().count == 1, "the simulator start never reached the browser media")
        }
    }

    /// Garbage on a browser id, a frame on an unknown video id: ignored, the connection stays; a disconnect ends the
    /// stream silently and releases the id.
    @Test func garbageIsIgnoredAndADisconnectEndsTheStream() async throws {
        try await Rig.run { rig in
            let peer = try await rig.remote()
            #expect(try await peer.request(.sub(.session(Self.session))) == .accepted)
            let attached = try await rig.attach(peer)
            try await peer.transport.send(TerminalData(streamID: attached.streamID, offset: 0, bytes: Data([0xFF, 1, 2])).frame())
            try await peer.transport.send(TerminalData(streamID: SimulatorWire.streamFlag | 77, offset: 0, bytes: Data([1])).frame())
            #expect(try await peer.request(.sub(.session(Self.session))) == .accepted, "still connected")
            try await rig.start(peer, attached)
            #expect(await pollUntil { await rig.encodes().count == 1 })
            peer.transport.cancel()
            #expect(await pollUntil { await rig.media.sessionCount() == 0 })
            #expect(await rig.stops().count == 1)
        }
    }
}
