import Darwin
import Dispatch
import Foundation
import Synchronization

/// This process's ticket: owns the `O_CLOEXEC` fd holding `flock(LOCK_EX)` on the ticket file. `release()` (or deinit)
/// deletes the file and closes the fd; a crash drops the lock and the next sweep deletes the file.
public final class HeldTicket: Sendable {
    struct State {
        var fd: Int32
        var ticket: Ticket
        var released = false
        var usedAtAdmission: Int?
        var prioritizedAtAdmission = false
    }

    let store: SlotStore
    let url: URL
    private let state: Mutex<State>

    init(store: SlotStore, url: URL, fd: Int32, ticket: Ticket) {
        self.store = store
        self.url = url
        state = Mutex(State(fd: fd, ticket: ticket))
    }

    deinit { release() }

    public var ticket: Ticket { state.withLock { $0.ticket } }

    /// The weight the other holders ran with when this ticket was admitted (`JobsHint`); nil until admitted. In memory
    /// only: other readers never need it.
    public var usedAtAdmission: Int? { state.withLock { $0.usedAtAdmission } }

    /// An unexpired or lent priority covered this ticket when it was admitted (`RunQoS`: keeps default QoS); false until then.
    public var prioritizedAtAdmission: Bool { state.withLock { $0.prioritizedAtAdmission } }

    /// Sweeps stale tickets and decides under the pool `.lock`. On admission the ticket is rewritten with `admittedAt`
    /// (temp file + rename) and the new inode is locked before the old fd closes, so it never looks stale.
    /// The sweep also reaps overdue holders (`SlotStore.reapOverdue`): `terminate` gets their pid. `buildLock` probes a
    /// waiting ticket's build folder for an outside build (#1009).
    public func tryAdmit(
        budget: Int,
        now: Date,
        memory: MemoryPressure = .normal,
        terminate: @escaping Terminate = SlotStore.terminateWithSIGTERM,
        grace: TimeInterval = SlotStore.overdueGrace,
        buildLock: (String) -> Int32? = BuildLock.holder
    ) throws -> AdmissionResult {
        // Predictions (only when the line needs them) and outside build locks are read outside the lock: decoding the
        // history or probing a folder must never hold it. Each is read once, so at most three passes.
        // Other pools' tickets, so also outside this pool's lock; a lock taken or freed meanwhile shows at the next wake.
        var inputs = LineInputs(lent: PriorityLender.worktrees(store.lenders(), in: ticket.pool))
        while true {
            switch try attempt(budget: budget, now: now, memory: memory, terminate: terminate, grace: grace, inputs: inputs) {
            case .decided(let result): return result
            case .needsPredictions: inputs.predicted = store.predictions.prediction(store.history)
            case .needsProbe(let folders): inputs.outside = SlotStore.outsideHolds(folders, probe: buildLock)
            }
        }
    }

    /// What `Admission.decide` takes that is read without the pool lock; nil = not read yet.
    private struct LineInputs {
        var predicted: RunPrediction?
        /// A folder first seen after the probe counts as free (fail open; the next wake probes it).
        var outside: [String: Int32]?
        /// Worktrees a running lock ticket lends priority (#1561).
        var lent: Set<String>
    }

    private enum Attempt {
        case decided(AdmissionResult)
        /// Nothing changed: read the input and try again.
        case needsPredictions
        case needsProbe(Set<String>)
    }

    /// One `tryAdmit` pass under the lock.
    private func attempt(
        budget: Int, now: Date, memory: MemoryPressure, terminate: @escaping Terminate, grace: TimeInterval, inputs: LineInputs
    ) throws -> Attempt {
        let pool = ticket.pool
        return try FileLock.withLock(at: store.lockPath(pool)) {
            try state.withLock { state -> Attempt in
                guard !state.released else { throw SlotError.released }
                if state.ticket.admittedAt != nil { return .decided(.admitted) }
                let live = try store.scan(pool, reaping: .init(now: now, grace: grace, terminate: terminate)).live
                let priority = store.readPriority(pool)
                let waiting = live.filter { $0.admittedAt == nil }
                if inputs.predicted == nil, Admission.needsPrediction(waiting, priority: priority, now: now, lent: inputs.lent) { return .needsPredictions }
                if inputs.outside == nil {
                    let folders = SlotStore.probedFolders(waiting: waiting, running: Admission.holders(live))
                    if !folders.isEmpty { return .needsProbe(folders) }
                }
                let result = Admission.decide(
                    own: state.ticket, live: live, budget: budget, priority: priority, now: now, memory: memory,
                    predicted: inputs.predicted ?? .none, outside: inputs.outside ?? [:], lent: inputs.lent
                )
                guard result == .admitted else { return .decided(result) }
                var admitted = state.ticket
                admitted.admittedAt = now
                let (data, onDisk) = try StoreCoding.encodeRoundTrip(admitted)
                let fd = try StoreFiles.writeLocked(data, to: url)
                FileLock.close(state.fd)
                state.fd = fd
                state.ticket = onDisk
                state.usedAtAdmission = Admission.used(besides: onDisk, live: live)
                state.prioritizedAtAdmission = priority.map { $0.isActive(now: now) && $0.matches(onDisk) } ?? false
                    || Admission.isLifted(onDisk, lent: inputs.lent)
                return .decided(.admitted)
            }
        }
    }

    /// Publishes activity: sets the mtime of the held ticket file to `date` (`futimens` on the held fd, so it follows the
    /// admission rewrite and changes no directory entry: `changes` stays quiet). No-op once released.
    public func touchActivity(at date: Date = Date()) throws {
        try state.withLock { state in
            guard !state.released else { return }
            let seconds = date.timeIntervalSince1970
            var whole = seconds.rounded(.down)
            var nanos = ((seconds - whole) * 1e9).rounded()
            if nanos >= 1e9 {
                whole += 1
                nanos = 0
            }
            let times = [timespec(tv_sec: 0, tv_nsec: Int(UTIME_OMIT)), timespec(tv_sec: Int(whole), tv_nsec: Int(nanos))]
            guard futimens(state.fd, times) == 0 else { throw SlotError.system("futimens", errno) }
        }
    }

    /// Liveness heartbeat: bumps the held ticket file's ctime (`fchmod` to its own mode; ctime cannot be set and reading
    /// never changes it, unlike atime) without touching the mtime (= activity). Overdue reaping spares a holder whose
    /// ctime is recent. No-op once released.
    public func heartbeat() throws {
        try state.withLock { state in
            guard !state.released else { return }
            var info = stat()
            guard fstat(state.fd, &info) == 0 else { throw SlotError.system("fstat", errno) }
            guard fchmod(state.fd, info.st_mode & 0o7777) == 0 else { throw SlotError.system("fchmod", errno) }
        }
    }

    /// Deletes the ticket file and closes the fd. Idempotent.
    public func release() {
        state.withLock { state in
            guard !state.released else { return }
            state.released = true
            _ = Darwin.unlink(url.path)
            FileLock.close(state.fd)
        }
    }

    /// How long `abandon` waits for the pool lock before leaving the ticket to the next sweep.
    static let abandonLockWait: TimeInterval = 1

    /// A waiter's end without admission by a signal (#1008: a tool timeout killing a queued run): records its place for
    /// a retry (`AbandonedWait`) and deletes the ticket under the pool lock. Lock busy past `abandonLockWait`, or an
    /// error: only the fd closes, as a crash would, and the next sweep records the place. Admitted: plain `release`.
    /// Idempotent.
    public func abandon(now: Date = Date()) {
        let pool = ticket.pool
        // Pool lock before `state`, as in `tryAdmit` (the main thread may be in one when a signal arrives).
        let locked: Bool = (try? FileLock.withLock(at: store.lockPath(pool), waitingAtMost: Self.abandonLockWait) {
            state.withLock { state in
                guard !state.released else { return }
                state.released = true
                if state.ticket.admittedAt == nil { store.recordAbandoned(state.ticket, pool: pool, now: now) }
                _ = Darwin.unlink(url.path)
                FileLock.close(state.fd)
            }
            return true
        }) ?? false
        guard !locked else { return }
        state.withLock { state in
            guard !state.released else { return }
            state.released = true
            if state.ticket.admittedAt != nil { _ = Darwin.unlink(url.path) }
            FileLock.close(state.fd)
        }
    }

    /// Fires when the pool's tickets or priority change, when a store-root entry changes (`config.json`'s atomic rename =
    /// a budget write), and every 2 s (a crashed holder changes no directory entry).
    public var changes: AsyncStream<Void> { changes(tick: .seconds(2)) }

    /// `onCancel` runs once per source's cancel handler (after its fd closes) when the stream ends; tests use it to
    /// prove the watchers are torn down.
    func changes(tick: Duration, onCancel: (@Sendable () -> Void)? = nil) -> AsyncStream<Void> {
        let pool = ticket.pool
        let watched = [store.ticketsDir(pool), store.poolDir(pool), store.root]
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let queue = DispatchQueue(label: "xcslot.changes")
            var sources: [any DispatchSourceProtocol] = []
            for dir in watched {
                let fd = Darwin.open(dir.path, O_EVTONLY | O_CLOEXEC)
                guard fd >= 0 else { continue }
                let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: queue)
                source.setEventHandler { continuation.yield() }
                source.setCancelHandler {
                    _ = Darwin.close(fd)
                    onCancel?()
                }
                source.resume()
                sources.append(source)
            }
            let timer = DispatchSource.makeTimerSource(queue: queue)
            let interval = DispatchTimeInterval.milliseconds(max(1, Int(tick / .milliseconds(1))))
            timer.schedule(deadline: .now() + interval, repeating: interval)
            timer.setEventHandler { continuation.yield() }
            timer.setCancelHandler { onCancel?() }
            timer.resume()
            sources.append(timer)
            let bag = SourceBag(sources)
            continuation.onTermination = { _ in bag.cancel() }
        }
    }

    #if DEBUG
    /// Test hook: closes the fd without deleting the file, as a crash would.
    func abandonForTesting() {
        state.withLock { state in
            guard !state.released else { return }
            state.released = true
            FileLock.close(state.fd)
        }
    }
    #endif
}

/// Dispatch sources to cancel when a `changes` stream ends.
private final class SourceBag: Sendable {
    private let sources: Mutex<[any DispatchSourceProtocol]>

    init(_ sources: sending [any DispatchSourceProtocol]) { self.sources = Mutex(sources) }

    func cancel() {
        let all = sources.withLock { all in
            defer { all = [] }
            return all
        }
        all.forEach { $0.cancel() }
    }
}
