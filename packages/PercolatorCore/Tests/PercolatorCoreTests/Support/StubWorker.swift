import Foundation
@testable import PercolatorCore

actor StubWorker: SimWorking {
    private(set) var requests: [SimWorkerRequest] = []
    private(set) var stopped = false
    var status: SimWorkerStatus { .running }
    /// Touch phases whose request throws (recorded first), to exercise failure paths.
    private let failingPhases: Set<String>
    struct Failure: Error {}

    /// When set, the first `touch` request is recorded and then suspended until `release()`.
    private let holdFirstTouch: Bool
    private var held = false
    private var released = false
    private var resume: CheckedContinuation<Void, Never>?
    private var heldWaiter: CheckedContinuation<Void, Never>?

    init(failingPhases: Set<String> = [], holdFirstTouch: Bool = false) {
        self.failingPhases = failingPhases
        self.holdFirstTouch = holdFirstTouch
    }

    /// Returns once the first touch is suspended (immediately if it already is).
    func waitUntilHeld() async {
        if held { return }
        await withCheckedContinuation { heldWaiter = $0 }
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
}
