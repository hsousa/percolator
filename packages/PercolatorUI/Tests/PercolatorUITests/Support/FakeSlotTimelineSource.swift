import Foundation
import PercolatorClient
import PercolatorProtocol
import Synchronization

/// A scripted `SlotTimelineSource` for the app's tests: each follow answers `snapshot(job)` (or throws `followFailure`)
/// and a stream the test pushes into with `push`/`finish`; `slots.timelines` answers `runs`. Calls are counted.
final class FakeSlotTimelineSource: SlotTimelineSource, Sendable {
    private struct State {
        var snapshots: [String: SlotTimelineSnapshot] = [:]
        var continuations: [String: AsyncStream<SlotTimelineDelta>.Continuation] = [:]
        var follows: [String] = []
        var unfollows: [String] = []
        var runs: [SlotTimelineSummary] = []
        var runLoads = 0
        var followFailure: ProtocolError?
    }

    private let state = Mutex(State())

    var follows: [String] { state.withLock { $0.follows } }
    var unfollows: [String] { state.withLock { $0.unfollows } }
    var runLoads: Int { state.withLock { $0.runLoads } }

    func setSnapshot(_ snapshot: SlotTimelineSnapshot) { state.withLock { $0.snapshots[snapshot.jobID] = snapshot } }
    func setRuns(_ runs: [SlotTimelineSummary]) { state.withLock { $0.runs = runs } }
    func failFollows(with error: ProtocolError?) { state.withLock { $0.followFailure = error } }

    func push(_ delta: SlotTimelineDelta) {
        _ = state.withLock { $0.continuations[delta.jobID] }?.yield(delta)
    }

    /// Ends the job's stream as a dropped connection does.
    func finish(job: String) {
        state.withLock { $0.continuations.removeValue(forKey: job) }?.finish()
    }

    func followSlotTimeline(job: String) async throws -> (snapshot: SlotTimelineSnapshot, events: AsyncStream<SlotTimelineDelta>) {
        let (stream, continuation) = AsyncStream.makeStream(of: SlotTimelineDelta.self)
        let answer = state.withLock { state -> Result<SlotTimelineSnapshot, ProtocolError> in
            state.follows.append(job)
            if let failure = state.followFailure { return .failure(failure) }
            state.continuations[job]?.finish()
            state.continuations[job] = continuation
            let snapshot = state.snapshots[job]
                ?? SlotTimelineSnapshot(jobID: job, followID: 1, meta: nil, events: [], samples: [], lines: [], ended: false)
            return .success(snapshot)
        }
        return (try answer.get(), stream)
    }

    func unfollowSlotTimeline(job: String) async throws {
        let continuation = state.withLock { state -> AsyncStream<SlotTimelineDelta>.Continuation? in
            state.unfollows.append(job)
            return state.continuations.removeValue(forKey: job)
        }
        continuation?.finish()
    }

    func slotTimelines() async throws -> [SlotTimelineSummary] {
        state.withLock {
            $0.runLoads += 1
            return $0.runs
        }
    }
}
