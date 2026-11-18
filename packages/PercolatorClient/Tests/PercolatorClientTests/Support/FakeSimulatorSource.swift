import Foundation
import PercolatorProtocol
@testable import PercolatorClient

/// A scripted `SimulatorSource`: each `follow` takes the next queued answer (none left: a lost connection); requests are
/// recorded and answered per method (default `.accepted`; `simulator.attach` a ring for the asked udid).
final class FakeSimulatorSource: SimulatorSource, @unchecked Sendable {
    enum Follow {
        case stream(AsyncStream<SimulatorState>)
        case failure(ProtocolError)
        case networkFailure
        /// Never answers: waits until the caller is cancelled (a follow still in flight).
        case suspended
    }

    private let lock = NSLock()
    private var follows: [Follow] = []
    private var answers: [String: Response] = [:]
    private var gated: Set<String> = []
    private var nextAnswers: [String: [Response]] = [:]
    private var holdNextCount: [String: Int] = [:]
    private var heldTickets: Set<Int> = []
    private var nextTicket = 0
    private var _requests: [Request] = []
    private var _followCalls = 0
    private var _unfollows = 0
    private var _openedLanes: [OpenedLane] = []
    private var _closedLanes = 0
    /// Routing like `DaemonClient.simulatorLanes`: a second open on an id supersedes the first.
    private var routed: [UInt32: SimulatorLane] = [:]
    private var closesGated = false

    func enqueueFollow(_ follow: Follow) { lock.withLock { follows.append(follow) } }
    /// nil: back to the default answer.
    func answer(_ method: String, with response: Response?) { lock.withLock { answers[method] = response } }
    /// Requests of `method` wait (after being recorded) until `open(_:)`.
    func gate(_ method: String) { lock.withLock { _ = gated.insert(method) } }
    func open(_ method: String) { lock.withLock { _ = gated.remove(method) } }

    var requests: [Request] { lock.withLock { _requests } }
    var methods: [String] { requests.map(\.method) }
    var followCalls: Int { lock.withLock { _followCalls } }
    var unfollows: Int { lock.withLock { _unfollows } }
    var openedLanes: [OpenedLane] { lock.withLock { _openedLanes } }
    /// `closeSimulatorLane` calls (counted on entry, before the gate).
    var closedLanes: Int { lock.withLock { _closedLanes } }
    /// `closeSimulatorLane` waits (after being counted) until `openCloses()`.
    func gateCloses() { lock.withLock { closesGated = true } }
    func openCloses() { lock.withLock { closesGated = false } }
    /// The `index`th opened lane, nil when not (yet) opened.
    func opened(_ index: Int) -> OpenedLane? { lock.withLock { _openedLanes.indices.contains(index) ? _openedLanes[index] : nil } }

    func follow(simulators session: SessionID) async throws -> SimulatorStateFollow {
        let next: Follow? = lock.withLock {
            _followCalls += 1
            return follows.isEmpty ? nil : follows.removeFirst()
        }
        switch next {
        case .stream(let states)?: return SimulatorStateFollow(id: UUID(), states: states)
        case .failure(let error)?: throw error
        case .suspended?:
            try await Task.sleep(for: .seconds(120))
            throw CancellationError()
        case .networkFailure?, nil: throw ClientError.connectionClosed
        }
    }

    func unfollow(simulators session: SessionID, id: UUID) async { lock.withLock { _unfollows += 1 } }

    /// The next request of `method` gets `response` (before `answer`'s), once.
    func answerNext(_ method: String, with response: Response) { lock.withLock { nextAnswers[method, default: []].append(response) } }
    /// Only the next request of `method` waits (after being recorded) until `releaseHeld()`.
    func holdNext(_ method: String) { lock.withLock { holdNextCount[method, default: 0] += 1 } }
    func releaseHeld() { lock.withLock { heldTickets.removeAll() } }
    /// Releases only the oldest held request.
    func releaseOldestHeld() { lock.withLock { if let first = heldTickets.min() { heldTickets.remove(first) } } }
    /// Held/gated requests of `method` keep waiting through task cancellation (a transport that ignores it).
    func ignoreCancellation(_ method: String) { lock.withLock { _ = deaf.insert(method) } }
    private var deaf: Set<String> = []

    func request(_ request: Request) async throws -> Response {
        let method = request.method
        // The answer is chosen when the request arrives, so a held request keeps the answer of its moment.
        let (answer, ticket): (Response?, Int?) = lock.withLock {
            _requests.append(request)
            var ticket: Int?
            if let count = holdNextCount[method], count > 0 {
                holdNextCount[method] = count - 1
                nextTicket += 1
                ticket = nextTicket
                heldTickets.insert(nextTicket)
            }
            if var queued = nextAnswers[method], !queued.isEmpty {
                let first = queued.removeFirst()
                nextAnswers[method] = queued
                return (first, ticket)
            }
            return (answers[method], ticket)
        }
        while lock.withLock({ gated.contains(method) || ticket.map { heldTickets.contains($0) } == true }) {
            if lock.withLock({ deaf.contains(method) }) { await pauseIgnoringCancellation(for: .milliseconds(5)) } else {
                try await Task.sleep(for: .milliseconds(5))
            }
        }
        if let answer { return answer }
        if case .simulatorAttach(let params) = request {
            return .simulatorAttached(SimulatorAttached(
                udid: params.udid, streamID: SimulatorWire.streamFlag | 1, width: 4, height: 2, orientationDegrees: 0, ringName: "/r"))
        }
        return .accepted
    }

    func openSimulatorLane(
        streamID: UInt32, sink: any SimulatorFrameSink, maxLongSide: UInt16, codecPrefs: [SimulatorCodec],
        clock: @escaping @Sendable () -> UInt64, restartOnDecodeFailure: Bool
    ) async -> SimulatorLane {
        let failing = SwitchableSink(sink)
        let sent = Locked<[SimulatorLaneMessage]>([])
        let lane = SimulatorLane(streamID: streamID, sink: failing, maxLongSide: maxLongSide, codecPrefs: codecPrefs, clock: clock,
                                 send: { message in sent.withLock { $0.append(message) } },
                                 restartOnDecodeFailure: restartOnDecodeFailure)
        let replaced: SimulatorLane? = lock.withLock {
            _openedLanes.append(OpenedLane(streamID: streamID, codecPrefs: codecPrefs, restartOnDecodeFailure: restartOnDecodeFailure,
                                           lane: FakeLaneHandle(lane: lane, sink: failing, sent: sent)))
            defer { routed[streamID] = lane }
            return routed[streamID]
        }
        replaced?.finish(reason: .superseded)
        return lane
    }

    func closeSimulatorLane(_ lane: SimulatorLane) async {
        lock.withLock { _closedLanes += 1 }
        // The gate holds through cancellation, as a non-throwing close would (`stop()` may run from a cancelled task).
        while lock.withLock({ closesGated }) { await pauseIgnoringCancellation(for: .milliseconds(5)) }
        let owned: Bool = lock.withLock {
            guard routed[lane.streamID] === lane else { return false }
            routed[lane.streamID] = nil
            return true
        }
        if owned { await lane.stop() }
        lane.finish()
    }
}

/// A lane `FakeSimulatorSource` opened.
struct OpenedLane: Sendable {
    let streamID: UInt32
    let codecPrefs: [SimulatorCodec]
    let restartOnDecodeFailure: Bool
    let lane: FakeLaneHandle
}

/// The caller's sink, made to fail every decode once `failing` is set.
final class SwitchableSink: SimulatorFrameSink, Sendable {
    private let wrapped: any SimulatorFrameSink
    let failing = Locked(false)
    init(_ wrapped: any SimulatorFrameSink) { self.wrapped = wrapped }
    func configure(_ config: SimulatorLaneConfig) async { await wrapped.configure(config) }
    func decode(_ frame: SimulatorEncodedFrame) async -> Bool {
        if failing.withLock({ $0 }) { return false }
        return await wrapped.decode(frame)
    }
}

/// Drives a fake-opened lane through the real lane code.
final class FakeLaneHandle: Sendable {
    let lane: SimulatorLane
    private let sink: SwitchableSink
    private let sentLog: Locked<[SimulatorLaneMessage]>
    init(lane: SimulatorLane, sink: SwitchableSink, sent: Locked<[SimulatorLaneMessage]>) {
        self.lane = lane
        self.sink = sink
        sentLog = sent
    }

    /// The `finishWith` tasks still waiting for the lane to start: cancelled with the handle, so one on a lane that is
    /// never started or closed doesn't poll for the rest of the test process (no time limit reaches an unstructured task).
    private let waiting = Locked<[Task<Void, Never>]>([])
    deinit { waiting.withLock { $0 }.forEach { $0.cancel() } }

    /// What the lane sent to the "daemon".
    var sent: [SimulatorLaneMessage] { sentLog.withLock { $0 } }

    /// Once the owner started the lane: `.streaming` = the daemon's config; `.decodeFailed` = config + 3 frames that
    /// fail to decode; `.stopped(reason)` = the daemon's `stop(reason)`.
    func finishWith(_ state: SimulatorLaneState) {
        let lane = lane
        let sink = sink
        let task = Task {
            // Ends once the owner starts the lane, once it is closed (`finish` leaves it `.stopped`), or with the handle.
            guard await waitFor({ lane.currentState != .idle }) else { return }
            let config = SimulatorLaneMessage.config(codec: .hevc, pixelWidth: 4, pixelHeight: 2, displayScale: 1,
                                                     orientationDegrees: 0, epoch: 1, parameterSets: [])
            switch state {
            case .streaming:
                lane.enqueue(config)
            case .decodeFailed:
                sink.failing.withLock { $0 = true }
                lane.enqueue(config)
                for seq in UInt32(0)..<3 { lane.enqueue(.frame(seq: seq, keyframe: true, ptsUs: 0, payload: Data([1]))) }
            case .stopped(let reason):
                lane.enqueue(.stop(reason))
            case .idle, .starting:
                break
            }
        }
        waiting.withLock { $0.append(task) }
    }
}

/// Decodes everything, shows nothing.
struct NullSink: SimulatorFrameSink {
    func configure(_ config: SimulatorLaneConfig) async {}
    func decode(_ frame: SimulatorEncodedFrame) async -> Bool { true }
}
