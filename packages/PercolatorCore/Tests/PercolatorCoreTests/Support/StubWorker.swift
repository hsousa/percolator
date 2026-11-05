import Foundation
@testable import PercolatorCore

actor StubWorker: SimWorking {
    private(set) var requests: [SimWorkerRequest] = []
    private(set) var stopped = false
    var status: SimWorkerStatus { fused && !recovered ? .fused : .running }
    private var capabilitySet: Set<String>
    private var helloFails: Bool
    private let fused: Bool
    private(set) var recoverCalls = 0
    private var recovered = false
    /// Touch phases whose request throws (recorded first), to exercise failure paths.
    private let failingPhases: Set<String>
    struct Failure: Error {}

    /// When set, the first `touch` request is recorded and then suspended until `release()`.
    private let holdFirstTouch: Bool
    private var held = false
    private var released = false
    private var resume: CheckedContinuation<Void, Never>?
    private var heldWaiter: CheckedContinuation<Void, Never>?

    /// When set, `capabilities()` suspends until `releaseCapabilities()`.
    private let holdCapabilities: Bool
    private var helloHeld = false
    private var helloReleased = false
    private var helloResume: CheckedContinuation<Void, Never>?
    private var helloWaiter: CheckedContinuation<Void, Never>?

    init(failingPhases: Set<String> = [], holdFirstTouch: Bool = false, holdCapabilities: Bool = false, capabilities: Set<String> = [], helloFails: Bool = false,
         fused: Bool = false) {
        capabilitySet = capabilities
        self.helloFails = helloFails
        self.fused = fused
        self.failingPhases = failingPhases
        self.holdFirstTouch = holdFirstTouch
        self.holdCapabilities = holdCapabilities
    }

    /// Returns once the first touch is suspended (immediately if it already is).
    func waitUntilHeld() async {
        if held { return }
        await withCheckedContinuation { heldWaiter = $0 }
    }

    /// Returns once `capabilities()` is suspended (immediately if it already is).
    func waitUntilHelloHeld() async {
        if helloHeld { return }
        await withCheckedContinuation { helloWaiter = $0 }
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
        if holdFirstTouch, !held, request.op == "touch" {
            held = true
            heldWaiter?.resume()
            heldWaiter = nil
            if !released { await withCheckedContinuation { resume = $0 } }
        }
        if let phase = request.args["phase"], failingPhases.contains(phase) { throw Failure() }
        return SimWorkerReply(id: request.id, ok: true, message: nil, result: nil)
    }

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
}
