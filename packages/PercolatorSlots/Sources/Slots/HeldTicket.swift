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

    /// Sweeps stale tickets and decides under the pool `.lock`. On admission the ticket is rewritten with `admittedAt`
    /// (temp file + rename) and the new inode is locked before the old fd closes, so it never looks stale.
    public func tryAdmit(budget: Int, now: Date) throws -> AdmissionResult {
        let pool = ticket.pool
        return try FileLock.withLock(at: store.lockPath(pool)) {
            try state.withLock { state in
                guard !state.released else { throw SlotError.released }
                if state.ticket.admittedAt != nil { return .admitted }
                let live = try store.scan(pool)
                let result = Admission.decide(own: state.ticket, live: live, budget: budget, priority: store.readPriority(pool), now: now)
                guard result == .admitted else { return result }
                var admitted = state.ticket
                admitted.admittedAt = now
                let (data, onDisk) = try StoreCoding.encodeRoundTrip(admitted)
                let fd = try StoreFiles.writeLocked(data, to: url)
                FileLock.close(state.fd)
                state.fd = fd
                state.ticket = onDisk
                return .admitted
            }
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

    /// Fires when the pool's tickets or priority change, and every 2 s (a crashed holder changes no directory entry).
    public var changes: AsyncStream<Void> { changes(tick: .seconds(2)) }

    /// `onCancel` runs once per source's cancel handler (after its fd closes) when the stream ends; tests use it to
    /// prove the watchers are torn down.
    func changes(tick: Duration, onCancel: (@Sendable () -> Void)? = nil) -> AsyncStream<Void> {
        let pool = ticket.pool
        let watched = [store.ticketsDir(pool), store.poolDir(pool)]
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
