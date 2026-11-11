import Darwin
import Foundation

/// The wait status of `pid`, a child this test spawned itself (nothing else may reap it), or nil when the caller is
/// cancelled first (the test's time limit) or the child is not ours (`ECHILD`). The blocking `waitpid` runs on a thread
/// of its own (#469): a reap the kernel holds up parks that thread only, never the test's task or a cooperative-pool
/// thread, and the time limit still ends the test (the run's reap ends the child).
func reapChild(_ pid: pid_t) async -> Int32? {
    let status = await untilCancelled {
        await withCheckedContinuation { (continuation: CheckedContinuation<Int32?, Never>) in
            Thread.detachNewThread {
                var status: Int32 = 0
                var reaped: pid_t
                repeat { reaped = waitpid(pid, &status, 0) } while reaped == -1 && errno == EINTR
                continuation.resume(returning: reaped == pid ? status : nil)
            }
        }
    }
    return status ?? nil
}
