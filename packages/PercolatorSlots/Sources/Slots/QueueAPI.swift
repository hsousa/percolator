import Darwin
import Foundation
import SlotsClient

/// The logic behind `xcslot status|prioritize|cancel|budget|cores --json` (ADR 0030). Blocks (flocks).
public enum QueueAPI {
    /// The `status` document of `store`; `xcode` listed even without a directory. No device leases.
    public static func status(store: SlotStore, environment: [String: String]) throws -> SlotsStatus {
        let snapshot = try store.snapshot(environment: environment)
        return StatusDocument.make(store.listing(PoolConfig.xcodePool, in: snapshot, environment: environment))
    }

    /// Writes every pool's `priority` for `worktree` (canonical), minus `exclude`, for `duration` from `now`.
    public static func prioritize(
        worktree: String, duration: Duration, exclude: [String], store: SlotStore, now: Date = Date()
    ) -> Result<SlotsPrioritized, SlotsQueueError> {
        let until = now.addingTimeInterval(TimeInterval(duration.components.seconds))
        do {
            try store.setPriority(worktree: worktree, until: until, exclude: exclude)
        } catch {
            return .failure(SlotsQueueError(code: .failed, message: "queue unavailable (\(error.reason))"))
        }
        return .success(SlotsPrioritized(worktree: worktree, until: until, exclude: exclude.isEmpty ? nil : exclude))
    }

    /// Writes `pool`'s budget to the store's `config.json` (`PoolConfig.setBudget`: its lock, other keys kept).
    public static func setBudget(pool: String, budget: Int, store: SlotStore) -> Result<SlotsBudgetSet, SlotsQueueError> {
        do {
            try store.setBudget(pool: pool, budget: budget)
        } catch SlotError.invalidConfig(let reason) {
            return .failure(SlotsQueueError(code: .invalidConfig, message: reason))
        } catch {
            return .failure(SlotsQueueError(code: .failed, message: "queue unavailable (\(error.reason))"))
        }
        return .success(SlotsBudgetSet(pool: pool, budget: budget))
    }

    /// Writes "cores per build" to the store's `config.json` (`PoolConfig.setCoresPerBuild`).
    public static func setCoresPerBuild(_ setting: SlotsCoresPerBuild, store: SlotStore) -> Result<SlotsCoresSet, SlotsQueueError> {
        do {
            try store.setCoresPerBuild(setting)
        } catch SlotError.invalidConfig(let reason) {
            return .failure(SlotsQueueError(code: .invalidConfig, message: reason))
        } catch {
            return .failure(SlotsQueueError(code: .failed, message: "queue unavailable (\(error.reason))"))
        }
        return .success(SlotsCoresSet(value: setting.text))
    }

    /// How far a process's start may be from its ticket's `writerStartedAt` (stored to the millisecond).
    static let startTolerance: TimeInterval = 0.01

    /// SIGTERMs the run holding job `<pool>:<seq>`. The ticket is re-read right before the signal, so a released one is
    /// never signalled; pid <= 1 never; and its process must be the one that queued it: started when the ticket says its
    /// writer did, with the same start time before and after that read (a recycled pid is `notFound`).
    /// - Parameter signal: `kill(2)`-like: 0 or the errno.
    public static func cancel(
        pool: String, seq: UInt64, store: SlotStore,
        processStart: (Int32) -> Date? = QueueAPI.processStart,
        signal: (Int32, Int32) -> Int32 = { Darwin.kill($0, $1) == 0 ? 0 : errno }
    ) -> Result<SlotsCancelled, SlotsQueueError> {
        let id = "\(pool):\(seq)"
        let gone = SlotsQueueError(code: .notFound, message: "No live job \(id)")
        func live() throws -> Ticket? {
            try store.snapshot().pools.first { $0.name == pool }.flatMap { ($0.running + $0.waiting).first { $0.seq == seq } }
        }
        do {
            guard let first = try live(), first.pid > 1 else { return .failure(gone) }
            let started = processStart(first.pid)
            guard let ticket = try live(), ticket.pid == first.pid else { return .failure(gone) }
            // An unreadable start time (another user's process, a zombie) proves nothing: the held lock stands.
            if let started, let writer = ticket.writerStartedAt, abs(started.timeIntervalSince(writer)) > startTolerance {
                return .failure(gone)
            }
            guard processStart(ticket.pid) == started else { return .failure(gone) }
            switch signal(ticket.pid, SIGTERM) {
            case 0: return .success(SlotsCancelled(id: id))
            case ESRCH: return .failure(gone)
            case let code:
                return .failure(SlotsQueueError(code: .failed, message: "Couldn't signal job \(id): \(String(cString: strerror(code)))"))
            }
        } catch {
            return .failure(SlotsQueueError(code: .failed, message: "queue unavailable (\(error.reason))"))
        }
    }

    /// When `pid` started; nil = gone or unreadable.
    public static func processStart(_ pid: Int32) -> Date? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(info.pbi_start_tvsec) + TimeInterval(info.pbi_start_tvusec) / 1e6)
    }
}
