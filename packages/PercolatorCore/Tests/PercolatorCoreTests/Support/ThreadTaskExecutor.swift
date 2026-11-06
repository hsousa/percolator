import Foundation
import Synchronization

/// Runs a task's jobs on one dedicated thread instead of the cooperative pool (`Task(executorPreference:)`). For a test
/// that must make progress while the pool may be saturated, e.g. every pool thread parked on a held `SpawnGate`.
/// `shutdown()` ends the thread once its queued jobs have run.
final class ThreadTaskExecutor: TaskExecutor, Sendable {
    private let jobs = Mutex<(queue: [UnownedJob], stopped: Bool)>(([], false))
    private let available = DispatchSemaphore(value: 0)

    init() {
        Thread.detachNewThread { [self] in run() }
    }

    func enqueue(_ job: consuming ExecutorJob) {
        let job = UnownedJob(job)
        jobs.withLock { $0.queue.append(job) }
        available.signal()
    }

    func shutdown() {
        jobs.withLock { $0.stopped = true }
        available.signal()
    }

    private func run() {
        while true {
            available.wait()
            let next = jobs.withLock { state -> UnownedJob?? in
                if !state.queue.isEmpty { return state.queue.removeFirst() }
                return state.stopped ? .some(nil) : nil
            }
            switch next {
            case let .some(.some(job)): job.runSynchronously(on: asUnownedTaskExecutor())
            case .some(.none): return
            case .none: continue
            }
        }
    }
}
