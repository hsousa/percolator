import Darwin
import Dispatch
import Slots
import Synchronization

/// SIGINT/SIGTERM/SIGHUP/SIGQUIT (those not ignored on entry) while `run` waits or runs. Dispositions are set to
/// ignore and the signals are received by DispatchSources on their own queue, so blocking store calls on the caller's
/// thread never delay them.
/// - waiting: abandon the ticket (its place kept for a retry, #1008; none on the leased unqueued path; waits <= 1 s for
///   the pool lock), run `onWaitingExit` (the timeline's ending, bounded), exit 128+n (the kernel drops device leases).
/// - running: forward to the child's process group, then SIGCONT it (a stopped child must still see the signal).
/// Phase changes happen under the same lock as the handler, so a signal never sees a half-started child, and none is
/// forwarded after `finish()` (called before the child is reaped, so its pgid can't have been recycled).
final class SignalRelay: Sendable {
    enum Phase {
        case waiting(HeldTicket?)
        case running(pid_t)
        case done
    }

    let signals: [Int32]
    private let phase: Mutex<Phase>
    private let waitingExit = Mutex<(@Sendable (Int32) -> Void)?>(nil)
    private let sources: Mutex<[any DispatchSourceSignal]> = Mutex([])
    private let queue = DispatchQueue(label: "xcslot.signals")

    init(waiting held: HeldTicket?, signals: [Int32]) {
        self.signals = signals
        phase = Mutex(.waiting(held))
        var installed: [any DispatchSourceSignal] = []
        for sig in signals {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: queue)
            source.setEventHandler { [weak self] in self?.handle(sig) }
            source.resume()
            installed.append(source)
        }
        sources.withLock { $0 = installed }
    }

    private func handle(_ sig: Int32) {
        phase.withLock { phase in
            switch phase {
            case .waiting(let held):
                held?.abandon()
                waitingExit.withLock { $0 }?(128 + sig)
                exit(128 + sig)
            case .running(let pid):
                if kill(-pid, sig) == 0 {
                    kill(-pid, SIGCONT)
                } else {
                    kill(pid, sig)
                    kill(pid, SIGCONT)
                }
            case .done:
                break
            }
        }
    }

    /// Called with the exit status before a waiting-phase signal exits.
    func onWaitingExit(_ body: @escaping @Sendable (Int32) -> Void) { waitingExit.withLock { $0 = body } }

    /// Runs `start` (the spawn) under the phase lock and switches to `.running(pid)`.
    func start<E: Error>(_ start: () throws(E) -> pid_t) throws(E) -> pid_t {
        try phase.withLock { (phase: inout Phase) throws(E) -> pid_t in
            let pid = try start()
            phase = .running(pid)
            return pid
        }
    }

    /// No more forwarding or exiting from a signal; the caller releases and exits itself.
    func finish() { phase.withLock { $0 = .done } }

    /// Back to default dispositions (before `exec` on the fail-open path). Only signals this relay set to ignore are
    /// touched; they were at default on entry.
    func uninstall() {
        finish()
        sources.withLock { all in
            all.forEach { $0.cancel() }
            all = []
        }
        for sig in signals { signal(sig, SIG_DFL) }
    }
}
