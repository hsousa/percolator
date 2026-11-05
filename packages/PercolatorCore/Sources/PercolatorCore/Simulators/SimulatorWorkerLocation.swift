import Foundation
import PercolatorProtocol

/// Finds `percolator-sim-worker`, the helper that drives an attached simulator (touch, controls). It ships next to
/// `percolatord` like `PTYSpawnHelper`. Nil until the executable ships; worker-backed features then report
/// `simulatorUnavailable` (`UnavailableWorker`) while simctl-backed ones keep working.
enum SimWorkerExecutable {
    static let name = "percolator-sim-worker"
    /// Resolved once per process (`BundledExecutable`).
    static let url: URL? = BundledExecutable.locate(name)
}

/// The worker of a daemon without the worker executable: every request fails, nothing runs.
struct UnavailableWorker: SimWorking {
    func send(_ request: SimWorkerRequest) async throws -> SimWorkerReply {
        throw ProtocolError(code: .simulatorUnavailable, message: "The simulator worker isn't installed")
    }
    var status: SimWorkerStatus { .stopped }
    func stop() async {}
    func capabilities() async throws -> Set<String> { [] }
    func recover() async {}
}
