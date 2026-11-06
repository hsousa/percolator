import Foundation
import PercolatorClient
import PercolatorProtocol
import Synchronization
import Testing
@testable import PercolatorCore

/// A ring of 320x568 BGRA gradient frames; every `advance()` publishes a new one (marker shifts the red channel).
final class GradientRing: RingSource, @unchecked Sendable {
    static let width = 320, height = 568
    private let state = Mutex<(counter: UInt64, closed: Bool)>((0, false))

    func advance() { state.withLock { $0.counter += 1 } }
    var isClosed: Bool { state.withLock { $0.closed } }

    func latest() -> FrameRing.Snapshot? {
        guard let counter = state.withLock({ $0.closed ? nil : $0.counter }), counter > 0 else { return nil }
        var pixels = Data(count: Self.width * 4 * Self.height)
        pixels.withUnsafeMutableBytes { raw in
            let p = raw.bindMemory(to: UInt8.self)
            for y in 0..<Self.height {
                for x in 0..<Self.width {
                    let i = (y * Self.width + x) * 4
                    p[i] = UInt8(truncatingIfNeeded: x)
                    p[i + 1] = UInt8(truncatingIfNeeded: y)
                    p[i + 2] = UInt8(truncatingIfNeeded: Int(counter) * 16)
                    p[i + 3] = 255
                }
            }
        }
        let header = FrameRing.Header(width: Self.width, height: Self.height, bytesPerRow: Self.width * 4, slotCount: 3, latest: 0,
                                      orientationDegrees: 0, epoch: 1, frameCounter: counter)
        return FrameRing.Snapshot(header: header, pixels: pixels)
    }

    var frameCounter: UInt64 { state.withLock { $0.counter } }
    var epoch: UInt32 { 1 }
    func refresh() async -> Bool { false }
    func workerRunning() async -> Bool { true }
    func remap() async -> Bool { false }
    func close() { state.withLock { $0.closed = true } }
}

/// Forwards to a real `VideoToolboxEncoder`, recording `stop()`.
private final class RecordingEncoder: FrameEncoding, @unchecked Sendable {
    private let inner = VideoToolboxEncoder()
    private let stopped = Mutex(false)
    var isStopped: Bool { stopped.withLock { $0 } }

    func configure(codecPrefs: [SimulatorCodec], width: Int, height: Int) async throws -> EncoderConfig {
        try await inner.configure(codecPrefs: codecPrefs, width: width, height: height)
    }

    func encode(_ pixels: Data, width: Int, height: Int, bytesPerRow: Int, ptsUs: UInt64, forceKeyframe: Bool) async throws -> EncodedFrame? {
        try await inner.encode(pixels, width: width, height: height, bytesPerRow: bytesPerRow, ptsUs: ptsUs, forceKeyframe: forceKeyframe)
    }

    func stop() async {
        stopped.withLock { $0 = true }
        await inner.stop()
    }
}

/// Decodes every group of pictures from its keyframe with VideoToolbox (`RoundTrip`): `decode` is true only when the
/// whole GOP so far decodes to the configured size.
private actor GOPDecodingSink: SimulatorFrameSink {
    private var config: EncoderConfig?
    private var gop: [EncodedFrame] = []
    private(set) var decoded = 0
    private(set) var deltasDecoded = 0
    private(set) var failed = 0

    func configure(_ lane: SimulatorLaneConfig) async {
        config = EncoderConfig(codec: lane.codec, pixelWidth: Int(lane.pixelWidth), pixelHeight: Int(lane.pixelHeight),
                               parameterSets: lane.parameterSets)
        gop = []
    }

    func decode(_ frame: SimulatorEncodedFrame) async -> Bool {
        guard let config else { failed += 1; return false }
        if frame.keyframe { gop = [] }
        gop.append(EncodedFrame(payload: frame.payload, keyframe: frame.keyframe))
        // Off the cooperative pool (the decode blocks until VideoToolbox emits every frame), bounded.
        guard let pictures = try? await RoundTrip.decodeOffPool(gop, config: config), pictures.count == gop.count,
              pictures.last.map({ $0.width == config.pixelWidth && $0.height == config.pixelHeight }) == true else {
            failed += 1
            return false
        }
        decoded += 1
        if !frame.keyframe { deltasDecoded += 1 }
        return true
    }
}

/// Answers hello and allocates the attach's stream on the lanes, as `RequestHandler` does.
private struct LaneAttachHandler: RequestHandling {
    let lanes: SimulatorLanes

    func handle(_ request: Request) async -> Response {
        .welcome(Welcome(protocolVersion: ProtocolVersion.current, daemonVersion: "test", hostID: HostID(rawValue: "t"),
                         snapshot: Snapshot(projects: [], sessions: []), seq: 0))
    }

    func handle(_ request: Request, connection: UUID, isRemote: Bool, scope: ToolScope?) async -> Response {
        guard case .simulatorAttach(let params) = request else { return await handle(request) }
        let stream = await lanes.allocateStreamID(connection: connection, udid: params.udid, sessionID: params.sessionID)
        return .simulatorAttached(SimulatorAttached(udid: params.udid, streamID: stream, width: GradientRing.width,
                                                    height: GradientRing.height, orientationDegrees: 0, ringName: nil))
    }
}

/// `.videoToolboxExclusive`: never alongside `VideoToolboxEncoderTests` (shared hardware coder). The lane is detached on
/// every exit (its encoders stopped, so no compression session outlives the test).
@Suite(.serialized, .videoToolboxExclusive, .timeLimit(.minutes(2)),
       .enabled(if: VideoToolboxProbe.canEncode, "no VideoToolbox encoder on this machine"))
struct SimulatorLaneEndToEndTests {
    static let session = SessionID(host: HostID(rawValue: "t"), local: "s")

    /// The encoders the lane made.
    private final class EncoderLog: Sendable {
        private let made = Mutex<[RecordingEncoder]>([])
        func append(_ encoder: RecordingEncoder) { made.withLock { $0.append(encoder) } }
        var all: [RecordingEncoder] { made.withLock { $0 } }
    }

    @Test func framesFlowDecodeAndAckThroughTheRealChainAndTheEncoderStopsOnDisconnect() async throws {
        let ring = GradientRing()
        ring.advance()
        let encoders = EncoderLog()
        let lanes = SimulatorLanes(makeLane: { udid in
            VideoEncodeLane(udid: udid, ring: ring, makeEncoder: {
                let encoder = RecordingEncoder()
                encoders.append(encoder)
                return encoder
            }, clock: ContinuousClock(), startInterval: .zero, tick: .milliseconds(4), watchdogInterval: .seconds(3600))
        })
        do {
            try await run(lanes: lanes, ring: ring, encoders: encoders)
        } catch {
            await lanes.detach(udid: "A1")
            throw error
        }
        // Every exit: the lane's encoders stop (idempotent after the disconnect already stopped them).
        await lanes.detach(udid: "A1")
        #expect(encoders.all.allSatisfy { $0.isStopped })
    }

    private func run(lanes: SimulatorLanes, ring: GradientRing, encoders: EncoderLog) async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let socket = temp.url.appending(path: "d.sock")
        let server = DaemonServer(socketPath: socket, handler: LaneAttachHandler(lanes: lanes), hub: EventHub(), simulatorLanes: lanes)
        try await server.start()
        let client: DaemonClient
        let response: Response
        do {
            client = try await DaemonClient.connect(socketPath: socket, clientKind: .test).0
            response = try await client.request(.simulatorAttach(SimulatorDeviceParams(sessionID: Self.session, udid: "A1")))
        } catch {
            await server.stop()
            throw error
        }
        guard case .simulatorAttached(let attached) = response else {
            Issue.record("\(response)")
            await client.close()
            await server.stop()
            return
        }
        #expect(SimulatorWire.isVideoStream(attached.streamID))

        let sink = GOPDecodingSink()
        let lane = await client.openSimulatorLane(streamID: attached.streamID, sink: sink, maxLongSide: 0, codecPrefs: [.hevc, .h264])
        await lane.start()
        // Frames keep flowing past the credit window (2): only acks return credit, so > 2 decoded proves acks arrive.
        // Keep publishing frames while polling (bounded by pollUntil and the suite time limit).
        #expect(await pollUntil {
            ring.advance()
            try? await Task.sleep(for: .milliseconds(30))
            return await sink.decoded >= 6
        })
        #expect(await sink.deltasDecoded >= 1)
        #expect(await sink.failed == 0)
        #expect(encoders.all.count == 1)

        await client.close()
        #expect(await pollUntil { encoders.all.first?.isStopped == true })
        #expect(await pollUntil { await lanes.streamCount() == 0 })
        await server.stop()
    }
}
