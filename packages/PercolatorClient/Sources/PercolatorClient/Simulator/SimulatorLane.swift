import CoreGraphics
import Foundation
import PercolatorProtocol
import Synchronization

/// Decodes a lane's frames and shows them (#289). The client package stays free of AVFoundation: the Mac app supplies
/// the VideoToolbox-backed sink.
public protocol SimulatorFrameSink: Sendable {
    /// A fresh decoder for `config` (called again for every accepted `config`). `configure` and `decode` are never
    /// called concurrently (the lane awaits each before the next).
    func configure(_ config: SimulatorLaneConfig) async
    /// `false` = the frame could not be decoded.
    func decode(_ frame: SimulatorEncodedFrame) async -> Bool
    /// A browser page's lossless picture (#1521), decoded off the frames' path: may run while `configure` or `decode` does.
    /// nil = not a usable picture.
    func prepareStill(_ still: BrowserStill) async -> CGImage?
    /// A prepared still over the video / the video alone again; never while `configure` or `decode` runs.
    func showStill(_ image: CGImage) async
    func hideStill() async
}

extension SimulatorFrameSink {
    public func prepareStill(_: BrowserStill) async -> CGImage? { nil }
    public func showStill(_: CGImage) async {}
    public func hideStill() async {}
}

/// A settled page as a PNG (#1521).
public struct BrowserStill: Equatable, Sendable {
    public var width: Int
    public var height: Int
    public var png: Data

    public init(width: Int, height: Int, png: Data) {
        self.width = width
        self.height = height
        self.png = png
    }
}

public struct SimulatorLaneConfig: Equatable, Sendable {
    public var codec: SimulatorCodec
    public var pixelWidth: UInt16
    public var pixelHeight: UInt16
    /// Encoded pixel width / ring (native) pixel width (1.0 = native).
    public var displayScale: Float
    public var orientationDegrees: UInt16
    /// The start epoch this config answers.
    public var epoch: UInt32
    public var parameterSets: [Data]

    public init(codec: SimulatorCodec, pixelWidth: UInt16, pixelHeight: UInt16, displayScale: Float,
                orientationDegrees: UInt16, parameterSets: [Data], epoch: UInt32) {
        self.codec = codec
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.displayScale = displayScale
        self.orientationDegrees = orientationDegrees
        self.parameterSets = parameterSets
        self.epoch = epoch
    }
}

public struct SimulatorEncodedFrame: Sendable {
    public var seq: UInt32
    public var keyframe: Bool
    public var ptsUs: UInt64
    public var payload: Data

    public init(seq: UInt32, keyframe: Bool, ptsUs: UInt64, payload: Data) {
        self.seq = seq
        self.keyframe = keyframe
        self.ptsUs = ptsUs
        self.payload = payload
    }
}

public enum SimulatorLaneState: Equatable, Sendable {
    case idle, starting, streaming
    case stopped(SimulatorLaneStopReason)
    /// `restartOnDecodeFailure` false: the 3rd consecutive decode failure stopped the stream (`stop(.normal)` sent).
    case decodeFailed
}

/// Client end of one simulator video stream. Messages are processed one at a time (`enqueue` feeds a serial inbox; the
/// daemon's credit window of 2 bounds it, so nothing piles up). An ack means receipt, so the window can't deadlock:
/// every frame of the current stream is acked with the lane's current start epoch after the sink handled it, decoded
/// or not (a failed decode, or a delta dropped while awaiting a keyframe, is acked and then asks for a keyframe).
/// Not acked: frames of a stale epoch or retired by a start/stop during the decode, and frames arriving before the
/// accepted config of the current epoch (the daemon sends config before any frame of a stream, so those are in-flight
/// stragglers of the previous stream; acking them could falsely credit the new one). Never restarts on its own after a
/// daemon `stop`. 3 consecutive decode failures restart it (new epoch), or with `restartOnDecodeFailure` false end it
/// `.decodeFailed` (`stop(.normal)` sent; `start()` restarts it).
public actor SimulatorLane {
    /// Consecutive decode failures that make the lane restart with a new epoch (or end `.decodeFailed`).
    static let failureLimit = 3

    public nonisolated let streamID: UInt32
    public nonisolated let states: AsyncStream<SimulatorLaneState>

    private let sink: any SimulatorFrameSink
    private let maxLongSide: UInt16
    private let codecPrefs: [SimulatorCodec]
    private let clock: @Sendable () -> UInt64
    private let send: @Sendable (SimulatorLaneMessage) async -> Void
    private nonisolated let statesContinuation: AsyncStream<SimulatorLaneState>.Continuation
    private nonisolated let inbox: AsyncStream<SimulatorLaneMessage>.Continuation
    private nonisolated let published = Mutex(SimulatorLaneState.idle)
    /// Set by `finish()`: `start`/`stop` are no-ops and no traffic is accepted (the id may belong to another lane now).
    private nonisolated let finished = Mutex(false)
    /// The epoch of the last `start` (`firstEpoch - 1` before any), readable without awaiting the actor.
    private nonisolated let publishedEpoch: Mutex<UInt32>

    private var state = SimulatorLaneState.idle
    private var epoch: UInt32 = 0
    private var configured = false
    private var awaitingKeyframe = false
    private var keyframeRequested = false
    private var failures = 0
    private let restartOnDecodeFailure: Bool

    public init(streamID: UInt32, sink: any SimulatorFrameSink, maxLongSide: UInt16, codecPrefs: [SimulatorCodec],
                clock: @escaping @Sendable () -> UInt64, send: @escaping @Sendable (SimulatorLaneMessage) async -> Void,
                restartOnDecodeFailure: Bool = true, firstEpoch: UInt32 = 1) {
        self.streamID = streamID
        epoch = firstEpoch &- 1
        publishedEpoch = Mutex(firstEpoch &- 1)
        self.restartOnDecodeFailure = restartOnDecodeFailure
        self.sink = sink
        self.maxLongSide = maxLongSide
        self.codecPrefs = codecPrefs
        self.clock = clock
        self.send = send
        let (states, statesContinuation) = AsyncStream<SimulatorLaneState>.makeStream(bufferingPolicy: .bufferingNewest(16))
        self.states = states
        self.statesContinuation = statesContinuation
        let (messages, inbox) = AsyncStream<SimulatorLaneMessage>.makeStream()
        self.inbox = inbox
        statesContinuation.yield(.idle)
        // Ends when `finish()` finishes the inbox (required: always call `finish()`, `closeSimulatorLane` and connection
        // loss do), or when the lane (and with it the inbox) is released.
        Task { [weak self] in
            for await message in messages {
                guard let self else { return }
                await self.receive(message)
            }
        }
    }

    /// The latest state (also readable without awaiting the actor).
    nonisolated var currentState: SimulatorLaneState { published.withLock { $0 } }

    /// Queues a message for `receive` (called by the connection's reader; never suspends it).
    public nonisolated func enqueue(_ message: SimulatorLaneMessage) { inbox.yield(message) }

    /// The epoch of the last `start` (a replacement lane on this id continues after it).
    nonisolated var lastEpoch: UInt32 { publishedEpoch.withLock { $0 } }

    /// Connection gone, lane closed (`.detached`) or replaced by another lane on its id (`.superseded`): the state ends
    /// `.stopped(reason)` (unless already stopped), `states` finishes, and later `start`/`stop` send nothing.
    public nonisolated func finish(reason: SimulatorLaneStopReason = .detached) {
        finished.withLock { $0 = true }
        inbox.finish()
        let alreadyStopped = published.withLock { state -> Bool in
            if case .stopped = state { return true }
            state = .stopped(reason)
            return false
        }
        if !alreadyStopped { statesContinuation.yield(.stopped(reason)) }
        statesContinuation.finish()
    }

    private var isFinished: Bool { finished.withLock { $0 } }

    /// Sends `start` with the next epoch; supersedes a running stream (the daemon restarts from a keyframe).
    public func start() async {
        await restart()
    }

    /// Local stop: `stop(.normal)` to the daemon; later frames are ignored.
    public func stop() async {
        guard !isFinished else { return }
        switch state {
        case .idle, .stopped, .decodeFailed: return
        case .starting, .streaming: break
        }
        setState(.stopped(.normal))
        configured = false
        await send(.stop(.normal))
    }

    public func receive(_ message: SimulatorLaneMessage) async {
        switch message {
        case let .config(codec, width, height, scale, orientation, configEpoch, sets):
            guard acceptsTraffic, configEpoch == epoch else { return }
            let config = SimulatorLaneConfig(codec: codec, pixelWidth: width, pixelHeight: height, displayScale: scale,
                                             orientationDegrees: orientation, parameterSets: sets, epoch: configEpoch)
            await sink.configure(config)
            guard acceptsTraffic, epoch == configEpoch else { return }
            configured = true
            awaitingKeyframe = true
            keyframeRequested = false
            setState(.streaming)
        case let .frame(seq, keyframe, ptsUs, payload, _, _, _):
            await receiveFrame(SimulatorEncodedFrame(seq: seq, keyframe: keyframe, ptsUs: ptsUs, payload: payload))
        case let .stop(reason):
            guard acceptsTraffic else { return }
            configured = false
            setState(.stopped(reason))
        case .start, .ack, .keyframeRequest, .still, .stillAck:
            break
        }
    }

    private var acceptsTraffic: Bool {
        if isFinished { return false }
        switch state {
        case .starting, .streaming: return true
        case .idle, .stopped, .decodeFailed: return false
        }
    }

    private func receiveFrame(_ frame: SimulatorEncodedFrame) async {
        guard acceptsTraffic, configured else { return }
        let frameEpoch = epoch
        if awaitingKeyframe, !frame.keyframe {
            // Dropped undecoded, but received: ack it (credit), and ask for a keyframe once.
            await sendAck(frame, epoch: frameEpoch)
            guard acceptsTraffic, epoch == frameEpoch, configured else { return }
            if !keyframeRequested {
                keyframeRequested = true
                await send(.keyframeRequest)
            }
            return
        }
        let decoded = await sink.decode(frame)
        // A start/stop/restart during the decode retired this frame's stream: no ack, no counters.
        guard acceptsTraffic, epoch == frameEpoch, configured else { return }
        // Receipt, not success: the ack returns the daemon's credit even when the decode failed.
        if decoded {
            failures = 0
            awaitingKeyframe = false
            keyframeRequested = false
            await sendAck(frame, epoch: frameEpoch)
            return
        }
        failures += 1
        await sendAck(frame, epoch: frameEpoch)
        guard acceptsTraffic, epoch == frameEpoch, configured else { return }
        if failures >= Self.failureLimit {
            if restartOnDecodeFailure {
                await restart()
            } else {
                // The owner decides what next (codec fallback): stop the daemon's stream, start nothing.
                configured = false
                setState(.decodeFailed)
                await send(.stop(.normal))
            }
        } else {
            awaitingKeyframe = true
            keyframeRequested = true
            await send(.keyframeRequest)
        }
    }

    private func sendAck(_ frame: SimulatorEncodedFrame, epoch: UInt32) async {
        await send(.ack(epoch: epoch, seq: frame.seq, receiptUs: clock()))
    }

    private func restart() async {
        guard !isFinished else { return }
        epoch = epoch &+ 1
        publishedEpoch.withLock { $0 = epoch }
        configured = false
        awaitingKeyframe = false
        keyframeRequested = false
        failures = 0
        setState(.starting)
        await send(.start(version: SimulatorLaneMessage.laneVersion, epoch: epoch, maxLongSide: maxLongSide,
                          codecPrefs: codecPrefs))
    }

    private func setState(_ new: SimulatorLaneState) {
        guard new != state else { return }
        state = new
        published.withLock { $0 = new }
        statesContinuation.yield(new)
    }
}
