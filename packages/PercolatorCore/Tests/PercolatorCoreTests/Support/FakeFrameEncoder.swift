import Foundation
import PercolatorProtocol
import Synchronization
@testable import PercolatorCore

/// A `FrameEncoding` that records its calls. Payload = the first pixel byte (the ring snapshot's marker), so a test
/// can tell which snapshot a frame encoded. Keyframe when forced or the first encode after `configure`.
/// `blockEncodes()`: every encode parks until its task is cancelled, then lingers ~50 ms before throwing (so a `stop`
/// that doesn't wait for it lands while it runs: `stoppedDuringEncode`). `holdStop()`: `stop` parks until `releaseStop()`.
final class FakeFrameEncoder: FrameEncoding, @unchecked Sendable {
    struct Encode: Equatable {
        let marker: UInt8
        let width: Int
        let height: Int
        let forceKeyframe: Bool
    }

    private struct State {
        var configures: [(prefs: [SimulatorCodec], width: Int, height: Int)] = []
        var encodes: [Encode] = []
        var stopped = false
        var failEncodes = 0
        var failConfigure = false
        var oversizeNext = 0
        var freshConfig = true
        var parameterSets = [Data([0xAA]), Data([0xBB])]
        var blockEncodes = false
        var encoding = 0
        var stoppedDuringEncode = false
        var holdStop = false
        var stopHeld = false
        var stopWaiters: [CheckedContinuation<Void, Never>] = []
    }

    private let state = Mutex(State())

    var configures: [(prefs: [SimulatorCodec], width: Int, height: Int)] { state.withLock { $0.configures } }
    var encodes: [Encode] { state.withLock { $0.encodes } }
    var isStopped: Bool { state.withLock { $0.stopped } }
    var isEncoding: Bool { state.withLock { $0.encoding > 0 } }
    var stoppedDuringEncode: Bool { state.withLock { $0.stoppedDuringEncode } }
    /// A `stop` is parked by `holdStop()`.
    var isStopHeld: Bool { state.withLock { $0.stopHeld } }

    func blockEncodes() { state.withLock { $0.blockEncodes = true } }
    func holdStop() { state.withLock { $0.holdStop = true } }
    func releaseStop() {
        let waiters = state.withLock { state -> [CheckedContinuation<Void, Never>] in
            state.holdStop = false
            defer { state.stopWaiters = [] }
            return state.stopWaiters
        }
        waiters.forEach { $0.resume() }
    }

    /// The next `count` encodes throw.
    func failEncodes(_ count: Int) { state.withLock { $0.failEncodes = count } }
    func failConfigure() { state.withLock { $0.failConfigure = true } }
    /// What `configure` reports as the parameter sets (default `[AA], [BB]`).
    func setParameterSets(_ sets: [Data]) { state.withLock { $0.parameterSets = sets } }
    /// The next `count` encodes return a payload one byte over `SimulatorWire.maxFramePayload`.
    func oversize(_ count: Int) { state.withLock { $0.oversizeNext = count } }

    func configure(codecPrefs: [SimulatorCodec], width: Int, height: Int) async throws -> EncoderConfig {
        let (fail, sets) = state.withLock { state in
            state.configures.append((codecPrefs, width, height))
            state.freshConfig = true
            return (state.failConfigure, state.parameterSets)
        }
        if fail { throw FakeEncoderError() }
        return EncoderConfig(codec: codecPrefs.first ?? .h264, pixelWidth: width, pixelHeight: height, parameterSets: sets)
    }

    func encode(_ pixels: Data, width: Int, height: Int, bytesPerRow: Int, ptsUs: UInt64,
                forceKeyframe: Bool) async throws -> EncodedFrame? {
        let marker = pixels.first ?? 0
        let blocks = state.withLock { state -> Bool in
            guard state.blockEncodes else { return false }
            state.encoding += 1
            return true
        }
        if blocks {
            await Self.parkUntilCancelled()
            // Lingers after cancellation, like a real encoder finishing its frame.
            await withCheckedContinuation { continuation in
                DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(50)) { continuation.resume() }
            }
            state.withLock { $0.encoding -= 1 }
            throw CancellationError()
        }
        return try state.withLock { state -> EncodedFrame? in
            state.encodes.append(Encode(marker: marker, width: width, height: height, forceKeyframe: forceKeyframe))
            if state.failEncodes > 0 {
                state.failEncodes -= 1
                throw FakeEncoderError()
            }
            let keyframe = forceKeyframe || state.freshConfig
            state.freshConfig = false
            if state.oversizeNext > 0 {
                state.oversizeNext -= 1
                return EncodedFrame(payload: Data(count: SimulatorWire.maxFramePayload + 1), keyframe: keyframe)
            }
            return EncodedFrame(payload: Data([marker]), keyframe: keyframe)
        }
    }

    func stop() async {
        let hold = state.withLock { state -> Bool in
            if state.encoding > 0 { state.stoppedDuringEncode = true }
            state.stopped = true
            if state.holdStop { state.stopHeld = true }
            return state.holdStop
        }
        guard hold else { return }
        await withCheckedContinuation { continuation in
            let parked = state.withLock { state -> Bool in
                guard state.holdStop else { return false }
                state.stopWaiters.append(continuation)
                return true
            }
            if !parked { continuation.resume() }
        }
        state.withLock { $0.stopHeld = false }
    }

    private static func parkUntilCancelled() async {
        let gate = CancelGate()
        await withTaskCancellationHandler {
            await gate.wait()
        } onCancel: {
            gate.open()
        }
    }
}

/// Resumes its waiter once `open()` runs (before or after `wait`).
private final class CancelGate: Sendable {
    private struct State {
        var open = false
        var waiter: CheckedContinuation<Void, Never>?
    }

    private let state = Mutex(State())

    func wait() async {
        await withCheckedContinuation { continuation in
            let ready = state.withLock { state -> Bool in
                if state.open { return true }
                state.waiter = continuation
                return false
            }
            if ready { continuation.resume() }
        }
    }

    func open() {
        let waiter = state.withLock { state -> CheckedContinuation<Void, Never>? in
            state.open = true
            defer { state.waiter = nil }
            return state.waiter
        }
        waiter?.resume()
    }
}

struct FakeEncoderError: Error {}

/// Every encoder a lane made, in order (the lane's `makeEncoder`).
final class FakeEncoderBank: Sendable {
    private let made = Mutex<[FakeFrameEncoder]>([])
    /// Runs on each new encoder before the lane sees it (scripting failures).
    private let prepare: @Sendable (FakeFrameEncoder) -> Void

    init(prepare: @escaping @Sendable (FakeFrameEncoder) -> Void = { _ in }) { self.prepare = prepare }

    var all: [FakeFrameEncoder] { made.withLock { $0 } }
    var count: Int { all.count }

    var factory: FrameEncoderFactory {
        { [self] in
            let encoder = FakeFrameEncoder()
            prepare(encoder)
            made.withLock { $0.append(encoder) }
            return encoder
        }
    }
}

/// A `RingSource` whose frames a test publishes: each `advance(marker:)` bumps the counter and fills the pixels with the
/// marker byte. `replace(width:height:)` makes the next `refresh()` report a new ring (epoch + 1); `record(...)` stages a ring that only `followRecorded()` maps (the mapped one stays frozen until then). Watchdog seams:
/// `remapCalls`, `setRemapResult`, `setWorkerRunning` (what `workerRunning()` answers).
final class FakeRing: RingSource, @unchecked Sendable {
    private struct State {
        var width = 4
        var height = 2
        var counter: UInt64 = 0
        var marker: UInt8 = 0
        var orientation = 0
        var epoch: UInt32 = 1
        var replaced = false
        var recorded: (width: Int, height: Int, marker: UInt8)?
        var closed = false
        var published = false
        var remapCalls = 0
        var remapResult = false
        var workerRunning = true
    }

    private let state = Mutex(State())

    init(published marker: UInt8? = 1) {
        if let marker { advance(marker: marker) }
    }

    var isClosed: Bool { state.withLock { $0.closed } }
    var remapCalls: Int { state.withLock { $0.remapCalls } }
    func setRemapResult(_ result: Bool) { state.withLock { $0.remapResult = result } }
    func setWorkerRunning(_ running: Bool) { state.withLock { $0.workerRunning = running } }

    func advance(marker: UInt8) {
        state.withLock {
            $0.counter += 1
            $0.marker = marker
            $0.published = true
        }
    }

    /// The device rotated: same ring, new header orientation, counter bumped.
    func rotate(to degrees: Int, marker: UInt8) {
        state.withLock {
            $0.orientation = degrees
            $0.counter += 1
            $0.marker = marker
        }
    }

    func replace(width: Int, height: Int, marker: UInt8) {
        state.withLock {
            $0.width = width
            $0.height = height
            $0.epoch += 1
            $0.replaced = true
            $0.counter += 1
            $0.marker = marker
        }
    }

    /// The service records another ring behind the mapped one: the next `followRecorded()` reports it (epoch + 1).
    func record(width: Int, height: Int, marker: UInt8) {
        state.withLock { $0.recorded = (width, height, marker) }
    }

    func latest() -> FrameRing.Snapshot? {
        state.withLock { state in
            guard state.published, !state.closed else { return nil }
            let header = FrameRing.Header(width: state.width, height: state.height, bytesPerRow: state.width * 4, slotCount: 3,
                                          latest: 0, orientationDegrees: state.orientation, epoch: state.epoch, frameCounter: state.counter)
            return FrameRing.Snapshot(header: header, pixels: Data(repeating: state.marker, count: state.width * 4 * state.height))
        }
    }

    var frameCounter: UInt64 { state.withLock { $0.counter } }
    var epoch: UInt32 { state.withLock { $0.epoch } }

    func refresh() async -> Bool {
        state.withLock { state in
            defer { state.replaced = false }
            return state.replaced
        }
    }

    func workerRunning() async -> Bool { state.withLock { $0.workerRunning } }

    func followRecorded() async -> Bool {
        state.withLock { state in
            guard let next = state.recorded else { return false }
            state.recorded = nil
            state.width = next.width
            state.height = next.height
            state.epoch += 1
            state.counter += 1
            state.marker = next.marker
            return true
        }
    }

    func remap() async -> Bool {
        state.withLock { state in
            state.remapCalls += 1
            return state.remapResult
        }
    }

    func close() { state.withLock { $0.closed = true } }
}

/// The lane messages one subscriber received, decoded. `hang` parks every send until `release()`; `autoAck` acks each
/// frame back to the lane as it arrives.
final class LaneInbox: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [SimulatorLaneMessage] = []
    private var hanging = false
    private var parked: [CheckedContinuation<Void, Never>] = []
    private var acker: (@Sendable (UInt32) async -> Void)?

    init(hang: Bool = false) { hanging = hang }

    var messages: [SimulatorLaneMessage] { lock.withLock { items } }
    var frames: [(seq: UInt32, keyframe: Bool, payload: Data)] {
        messages.compactMap { if case let .frame(seq, key, _, payload, _, _, _) = $0 { (seq, key, payload) } else { nil } }
    }
    var configs: [SimulatorLaneMessage] { messages.filter { if case .config = $0 { true } else { false } } }
    var stops: [SimulatorLaneStopReason] { messages.compactMap { if case .stop(let reason) = $0 { reason } else { nil } } }

    func autoAck(_ ack: @escaping @Sendable (UInt32) async -> Void) { lock.withLock { acker = ack } }

    func release() {
        let waiting = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            hanging = false
            defer { parked = [] }
            return parked
        }
        waiting.forEach { $0.resume() }
    }

    var send: @Sendable (Frame) async throws -> Void {
        { [self] frame in
            let hang = lock.withLock { hanging }
            if hang {
                await withCheckedContinuation { continuation in
                    let parkedNow = lock.withLock { () -> Bool in
                        guard hanging else { return false }
                        parked.append(continuation)
                        return true
                    }
                    if !parkedNow { continuation.resume() }
                }
            }
            guard let data = TerminalData(frame: frame), let message = SimulatorLaneMessage(data: data) else { return }
            let ack = lock.withLock { () -> (@Sendable (UInt32) async -> Void)? in
                items.append(message)
                return acker
            }
            if case let .frame(seq, _, _, _, _, _, _) = message, let ack { Task { await ack(seq) } }
        }
    }
}
