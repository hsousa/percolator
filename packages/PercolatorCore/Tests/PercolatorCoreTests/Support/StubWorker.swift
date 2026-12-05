import Foundation
@testable import PercolatorCore

actor StubWorker: SimWorking {
    private(set) var requests: [SimWorkerRequest] = []
    private(set) var stopped = false
    var status: SimWorkerStatus { statusOverride ?? (fused && !recovered ? .fused : .running) }
    private var capabilitySet: Set<String>
    private var helloFails: Bool
    private let fused: Bool
    private(set) var recoverCalls = 0
    private var recovered = false
    /// Touch phases whose request throws (recorded first), to exercise failure paths.
    private let failingPhases: Set<String>
    struct Failure: Error {}

    private var eventHandler: (@Sendable (SimWorkerEvent) -> Void)?
    func setEventHandler(_ handler: (@Sendable (SimWorkerEvent) -> Void)?) { eventHandler = handler }
    /// What the worker would send unsolicited: delivered to the handler the service registered.
    func emit(_ event: SimWorkerEvent) { eventHandler?(event) }

    /// When set, the first `touch` request is recorded and then suspended until `release()`.
    private let holdFirstTouch: Bool
    private var held = false
    private var released = false
    private var resume: CheckedContinuation<Void, Never>?
    private var heldWaiter: CheckedContinuation<Void, Never>?

    /// When set, `capabilities()` suspends until `releaseCapabilities()`.
    private var holdCapabilities: Bool
    private var helloHeld = false
    private var helloReleased = false
    private var helloResume: CheckedContinuation<Void, Never>?
    private var helloWaiter: CheckedContinuation<Void, Never>?

    /// When set, the first `ringStart` is recorded (its reply fixed then) and suspended until `releaseRingStart()`; a
    /// cancelled task then throws `CancellationError`.
    private let holdRingStart: Bool
    private var ringStartHeld = false
    private var ringStartReleased = false
    private var ringStartResume: CheckedContinuation<Void, Never>?
    private var ringStartWaiter: CheckedContinuation<Void, Never>?
    /// When set, `ringStop` never replies (until its task is cancelled).
    private let hangRingStop: Bool
    /// Ops that don't reply until `unhang(op)` (then answer as scripted) or their task is cancelled (recorded in
    /// `cancelledOps`).
    private let hangOps: Set<String>
    private var unhung: Set<String> = []
    private(set) var cancelledOps: [String] = []
    /// Hung sends parked by op (continuation-based: nothing polls, so a test that never unhangs leaves no timer
    /// spinning; cancellation resumes the parked send at once).
    private var hung: [Int: (op: String, continuation: CheckedContinuation<Void, any Error>)] = [:]
    private var cancelledHangs: Set<Int> = []
    private var nextHang = 0
    func unhang(_ op: String) {
        unhung.insert(op)
        for (id, entry) in hung where entry.op == op {
            hung[id] = nil
            entry.continuation.resume()
        }
    }

    private func parkHung(_ op: String) async throws {
        nextHang += 1
        let id = nextHang
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                if cancelledHangs.remove(id) != nil || Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else if unhung.contains(op) {
                    continuation.resume()
                } else {
                    hung[id] = (op, continuation)
                }
            }
        } onCancel: {
            Task { await self.cancelHang(id) }
        }
    }

    private func cancelHang(_ id: Int) {
        guard let entry = hung.removeValue(forKey: id) else {
            cancelledHangs.insert(id)
            return
        }
        entry.continuation.resume(throwing: CancellationError())
    }

    init(failingPhases: Set<String> = [], holdFirstTouch: Bool = false, holdCapabilities: Bool = false, holdRingStart: Bool = false, hangRingStop: Bool = false,
         capabilities: Set<String> = [], helloFails: Bool = false,
         fused: Bool = false, hangOps: Set<String> = []) {
        self.hangOps = hangOps
        capabilitySet = capabilities
        self.helloFails = helloFails
        self.fused = fused
        self.failingPhases = failingPhases
        self.holdFirstTouch = holdFirstTouch
        self.holdCapabilities = holdCapabilities
        self.holdRingStart = holdRingStart
        self.hangRingStop = hangRingStop
    }

    /// Ends the `waitUntil…` waits of a cancelled test (#496); the holds themselves stay.
    private func wakeWaiters() {
        for waiter in [heldWaiter, helloWaiter, ringStartWaiter] { waiter?.resume() }
        (heldWaiter, helloWaiter, ringStartWaiter) = (nil, nil, nil)
    }

    /// Returns once the first touch is suspended (immediately if it already is).
    func waitUntilHeld() async {
        if held { return }
        await withTaskCancellationHandler {
            await withCheckedContinuation { heldWaiter = $0 }
        } onCancel: {
            Task { await self.wakeWaiters() }
        }
    }

    /// Returns once `capabilities()` is suspended (immediately if it already is).
    func waitUntilHelloHeld() async {
        if helloHeld { return }
        await withTaskCancellationHandler {
            await withCheckedContinuation { helloWaiter = $0 }
        } onCancel: {
            Task { await self.wakeWaiters() }
        }
    }

    /// Returns once `ringStart` is suspended (immediately if it already is).
    func waitUntilRingStartHeld() async {
        if ringStartHeld { return }
        await withTaskCancellationHandler {
            await withCheckedContinuation { ringStartWaiter = $0 }
        } onCancel: {
            Task { await self.wakeWaiters() }
        }
    }

    func releaseRingStart() {
        ringStartReleased = true
        ringStartResume?.resume()
        ringStartResume = nil
    }

    /// Suspends the next `capabilities()` (after earlier hellos) until `releaseCapabilities()`.
    func holdNextCapabilities() {
        holdCapabilities = true
        helloHeld = false
        helloReleased = false
    }

    func releaseCapabilities() {
        helloReleased = true
        helloResume?.resume()
        helloResume = nil
    }

    func release() {
        released = true
        resume?.resume()
        resume = nil
    }

    func send(_ request: SimWorkerRequest) async throws -> SimWorkerReply {
        requests.append(request)
        // The reply is what the worker would answer now (a serial worker answers in arrival order), even if held.
        let scripted = replies[request.op]
        if holdFirstTouch, !held, request.op == "touch" {
            held = true
            heldWaiter?.resume()
            heldWaiter = nil
            if !released { await withCheckedContinuation { resume = $0 } }
        }
        if holdRingStart, !ringStartHeld, request.op == "ringStart" {
            ringStartHeld = true
            ringStartWaiter?.resume()
            ringStartWaiter = nil
            if !ringStartReleased { await withCheckedContinuation { ringStartResume = $0 } }
            try Task.checkCancellation()
        }
        if hangRingStop, request.op == "ringStop" { try await Task.sleep(for: .seconds(3600)) }
        if hangOps.contains(request.op), !unhung.contains(request.op) {
            do {
                try await parkHung(request.op)
            } catch {
                cancelledOps.append(request.op)
                throw error
            }
        }
        if let phase = request.args["phase"], failingPhases.contains(phase) { throw Failure() }
        if let error = throwingOps[request.op] { throw error }
        if let scripted {
            return SimWorkerReply(id: request.id, ok: scripted.ok, message: scripted.message, result: scripted.result)
        }
        if tracksRotation, request.op == "rotate" {
            rotationDegrees = (rotationDegrees + (request.args["direction"] == "left" ? 270 : 90)) % 360
            return SimWorkerReply(id: request.id, ok: true, message: nil, result: ["degrees": String(rotationDegrees)])
        }
        if tracksRotation, request.op == "orientationSet", let value = request.args["value"] {
            rotationDegrees = ["landscapeRight": 90, "portraitUpsideDown": 180, "landscapeLeft": 270][value] ?? 0
            return SimWorkerReply(id: request.id, ok: true, message: nil, result: ["degrees": String(rotationDegrees)])
        }
        return SimWorkerReply(id: request.id, ok: true, message: nil, result: nil)
    }

    /// `rotate` (unscripted) answers like a device: its own `degrees`, turned 90 by each `direction` (right = clockwise);
    /// `orientationSet` sets them.
    private var tracksRotation = false
    private var rotationDegrees = 0
    func trackRotation() { tracksRotation = true }
    var rotateDirections: [String] { requests.filter { $0.op == "rotate" }.compactMap { $0.args["direction"] } }
    var orientationSets: [String] { requests.filter { $0.op == "orientationSet" }.compactMap { $0.args["value"] } }

    /// Scripted replies by op (later calls replace earlier ones); unscripted ops reply ok with no result.
    private var replies: [String: (ok: Bool, message: String?, result: [String: String]?)] = [:]
    private var throwingOps: [String: any Error] = [:]
    func setReply(_ op: String, ok: Bool = true, message: String? = nil, result: [String: String]? = nil) {
        replies[op] = (ok, message, result)
    }
    /// Every later `send` of `op` throws `error` (after being recorded).
    func setThrowing(_ op: String, error: any Error = Failure()) { throwingOps[op] = error }
    private var statusOverride: SimWorkerStatus?
    /// What `status` reports from now on (a crashed worker is `restarting`).
    func setStatus(_ status: SimWorkerStatus) { statusOverride = status }

    func stop() async { stopped = true }
    func capabilities() async throws -> Set<String> {
        if holdCapabilities, !helloHeld {
            helloHeld = true
            helloWaiter?.resume()
            helloWaiter = nil
            if !helloReleased { await withCheckedContinuation { helloResume = $0 } }
        }
        if helloFails { throw Failure() }
        return capabilitySet
    }
    /// What the next `capabilities()` returns (a relaunched worker re-hellos with a different set).
    func setCapabilities(_ capabilities: Set<String>) { capabilitySet = capabilities }
    /// Every later `capabilities()` throws (a fused or unreachable worker).
    func setFailingHello() { helloFails = true }
    func recover() async {
        recoverCalls += 1
        recovered = true
    }
    /// `invalidateCapabilities()` calls (the AX helper Retry re-hello).
    private(set) var invalidations = 0
    func invalidateCapabilities() { invalidations += 1 }
    private var reasons: [String: String] = [:]
    func setReasons(_ value: [String: String]) { reasons = value }
    func helloReasons() -> [String: String] { reasons }
}
