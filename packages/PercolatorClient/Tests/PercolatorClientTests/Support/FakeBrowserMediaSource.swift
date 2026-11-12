import Foundation
import PercolatorProtocol
@testable import PercolatorClient

/// Continuations resumed when a condition over `Value` holds; a cancelled waiter is resumed at once (a timed-out test
/// fails on its next expectation instead of hanging).
struct ConditionWaiters<Value> {
    private var waiters: [(id: Int, ready: (Value) -> Bool, continuation: CheckedContinuation<Void, Never>)] = []
    private var cancelled = Set<Int>()
    private var nextID = 0

    mutating func makeID() -> Int {
        nextID += 1
        return nextID
    }

    /// False = resume now.
    mutating func park(_ id: Int, _ ready: @escaping (Value) -> Bool, _ value: Value,
                       _ continuation: CheckedContinuation<Void, Never>) -> Bool {
        if cancelled.remove(id) != nil || ready(value) { return false }
        waiters.append((id, ready, continuation))
        return true
    }

    mutating func cancel(_ id: Int) -> CheckedContinuation<Void, Never>? {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else {
            cancelled.insert(id)
            return nil
        }
        return waiters.remove(at: index).continuation
    }

    mutating func changed(_ value: Value) -> [CheckedContinuation<Void, Never>] {
        let due = waiters.filter { $0.ready(value) }
        waiters.removeAll { $0.ready(value) }
        return due.map(\.continuation)
    }
}

/// A sink recording configures and decodes; `decodeResult` scripts every decode's outcome, `decodeGate` parks decodes
/// until `openGate()`.
actor RecordingFrameSink: SimulatorFrameSink {
    private(set) var configures: [SimulatorLaneConfig] = []
    private(set) var decodes: [SimulatorEncodedFrame] = []
    private(set) var decodesEntered = 0
    private var gateOpen: Bool
    private var gateWaiters: [CheckedContinuation<Void, Never>] = []
    private let decodeResult: Bool
    private var waiters = ConditionWaiters<RecordingFrameSink.Snapshot>()

    struct Snapshot {
        var configures: Int
        var decodes: Int
        var entered: Int
    }

    init(decodeGate: Bool = false, decodeResult: Bool = true) {
        gateOpen = !decodeGate
        self.decodeResult = decodeResult
    }

    private var snapshot: Snapshot { Snapshot(configures: configures.count, decodes: decodes.count, entered: decodesEntered) }

    func configure(_ config: SimulatorLaneConfig) async {
        configures.append(config)
        changed()
    }

    func decode(_ frame: SimulatorEncodedFrame) async -> Bool {
        decodesEntered += 1
        changed()
        if !gateOpen { await withCheckedContinuation { gateWaiters.append($0) } }
        decodes.append(frame)
        changed()
        return decodeResult
    }

    func openGate() {
        gateOpen = true
        let waiting = gateWaiters
        gateWaiters.removeAll()
        waiting.forEach { $0.resume() }
    }

    func waitFor(decodes count: Int) async { await waitUntil { $0.decodes >= count } }
    func waitFor(configures count: Int) async { await waitUntil { $0.configures >= count } }
    func waitFor(entered count: Int) async { await waitUntil { $0.entered >= count } }

    private func waitUntil(_ ready: @escaping (Snapshot) -> Bool) async {
        let id = waiters.makeID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if !waiters.park(id, ready, snapshot, continuation) { continuation.resume() }
            }
        } onCancel: {
            Task { await self.cancelWaiter(id) }
        }
    }

    private func cancelWaiter(_ id: Int) { waiters.cancel(id)?.resume() }
    private func changed() { waiters.changed(snapshot).forEach { $0.resume() } }
}

/// Every lane message a lane sent, in order.
actor SentMessages {
    private(set) var all: [SimulatorLaneMessage] = []
    private var waiters = ConditionWaiters<[SimulatorLaneMessage]>()

    func add(_ message: SimulatorLaneMessage) {
        all.append(message)
        waiters.changed(all).forEach { $0.resume() }
    }

    var keyframeRequests: Int { all.filter { $0 == .keyframeRequest }.count }
    var acks: [UInt32] { all.compactMap { if case let .ack(_, seq, _) = $0 { seq } else { nil } } }

    func waitFor(count: Int) async { await waitFor { $0.count >= count } }

    func waitFor(_ ready: @escaping @Sendable ([SimulatorLaneMessage]) -> Bool) async {
        let id = waiters.makeID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if !waiters.park(id, ready, all, continuation) { continuation.resume() }
            }
        } onCancel: {
            Task { await self.cancelWaiter(id) }
        }
    }

    private func cancelWaiter(_ id: Int) { waiters.cancel(id)?.resume() }
}

/// A scripted `BrowserMediaSource`: attach answers chosen at arrival (`attachAnswers`, then a default stream with
/// epochs from 1), `holdAttaches` parks attaches until `releaseAttach()`, real lanes whose sends are recorded per lane,
/// inputs recorded with an optional gate (`holdInputs` + `releaseInput()`) and scripted answers.
@MainActor
final class FakeBrowserMediaSource: BrowserMediaSource {
    struct Opened {
        let lane: BrowserMediaLane
        let sent: SentMessages
    }

    var attachAnswers: [Result<BrowserMediaAttached, any Error>] = []
    var holdAttaches = false
    var holdInputs = false
    var inputAnswer: (BrowserRemoteInput) -> Result<BrowserSelection?, any Error> = { _ in .success(nil) }
    let streamID: UInt32 = 0x4000_0001

    private(set) var attaches: [BrowserMediaAttachParams] = []
    private(set) var detaches: [BrowserMediaDetachParams] = []
    private(set) var opened: [Opened] = []
    private(set) var closed: [BrowserMediaLane] = []
    private(set) var inputs: [BrowserRemoteInput] = []
    /// Each input's `surface` (nil = the page), in order.
    private(set) var inputSurfaces: [BrowserSurface?] = []
    private var heldAttaches: [CheckedContinuation<Void, Never>] = []
    private var heldInputs: [CheckedContinuation<Void, Never>] = []
    private var epoch: UInt32 = 0

    var heldAttachCount: Int { heldAttaches.count }
    var heldInputCount: Int { heldInputs.count }

    func attachBrowserMedia(_ params: BrowserMediaAttachParams) async throws -> BrowserMediaAttached {
        attaches.append(params)
        let answer: Result<BrowserMediaAttached, any Error>
        if attachAnswers.isEmpty {
            epoch += 1
            answer = .success(BrowserMediaAttached(streamID: streamID, epoch: epoch))
        } else {
            answer = attachAnswers.removeFirst()
        }
        if holdAttaches { await withCheckedContinuation { heldAttaches.append($0) } }
        return try answer.get()
    }

    func releaseAttach() {
        guard !heldAttaches.isEmpty else { return }
        heldAttaches.removeFirst().resume()
    }

    func detachBrowserMedia(_ params: BrowserMediaDetachParams) async throws { detaches.append(params) }

    var holdGeometry = false
    var geometryRefusal: ProtocolError?
    private(set) var geometries: [BrowserGeometryParams] = []
    private var heldGeometry: [CheckedContinuation<Void, Never>] = []
    var heldGeometryCount: Int { heldGeometry.count }

    func setBrowserGeometry(_ params: BrowserGeometryParams) async throws -> BrowserViewport {
        geometries.append(params)
        if holdGeometry { await withCheckedContinuation { heldGeometry.append($0) } }
        if let geometryRefusal { throw geometryRefusal }
        return BrowserViewport(w: params.w, h: params.h, scale: params.scale ?? 1)
    }

    func releaseGeometry() {
        guard !heldGeometry.isEmpty else { return }
        heldGeometry.removeFirst().resume()
    }

    func openBrowserMediaLane(streamID: UInt32, epoch: UInt32, sink: any SimulatorFrameSink) async -> BrowserMediaLane {
        let sent = SentMessages()
        let lane = BrowserMediaLane(streamID: streamID, epoch: epoch, sink: sink, receiptClock: { 0 }, send: { await sent.add($0) })
        opened.append(Opened(lane: lane, sent: sent))
        return lane
    }

    func closeBrowserMediaLane(_ lane: BrowserMediaLane) async {
        closed.append(lane)
        await lane.sendStop()
        lane.end(.detached)
    }

    func sendRemoteInput(_ params: BrowserInputParams) async throws -> BrowserSelection? {
        guard let remote = params.remote else { throw ClientError.unexpectedResponse }
        inputs.append(remote)
        inputSurfaces.append(params.surface)
        if holdInputs { await withCheckedContinuation { heldInputs.append($0) } }
        return try inputAnswer(remote).get()
    }

    func releaseInput() {
        guard !heldInputs.isEmpty else { return }
        heldInputs.removeFirst().resume()
    }
}
