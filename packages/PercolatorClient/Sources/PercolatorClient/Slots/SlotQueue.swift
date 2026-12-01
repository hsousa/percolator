import Foundation
import Observation
import PercolatorProtocol

/// The machine-wide build/test queue as a view model: follows the daemon's `slots` stream, resubscribes after a lost
/// connection. `snapshot` is `.empty` whenever `isLive` is false, so the UI never shows a stale queue. Notification
/// baselines reset (to nil) when `isLive` goes false (see `SlotNotificationPolicy`).
@MainActor @Observable
public final class SlotQueue {
    public private(set) var snapshot: SlotSnapshot = .empty
    /// True from the first answer of a follow until the stream ends, fails, or `stop()`.
    public private(set) var isLive = false

    @ObservationIgnored private let provider: @MainActor () -> (any SlotSource)?
    @ObservationIgnored private let backoff: Backoff
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private var task: Task<Void, Never>?
    /// Each session's status in `snapshot`, one observable cell per session (#633): a push re-runs only the rows whose
    /// status changed.
    @ObservationIgnored private let statuses = ObservedCells<SessionID, SlotStatus?>(empty: nil)
    /// The same, among each session's agent jobs only (#1113).
    @ObservationIgnored private let agentStatuses = ObservedCells<SessionID, SlotStatus?>(empty: nil)

    public init(
        source: @escaping @MainActor () -> (any SlotSource)?,
        backoff: Backoff = .standard,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        provider = source
        self.backoff = backoff
        self.sleep = sleep
    }

    /// Between `start()` and `stop()` (live or not).
    public var isFollowing: Bool { task != nil }

    public var runningCount: Int { snapshot.jobs.count { $0.state == .running } }
    public var waitingCount: Int { snapshot.jobs.count { $0.state == .waiting } }

    public func start() {
        guard task == nil else { return }
        let backoff = backoff
        let sleep = sleep
        let box = Weak(self)
        task = Task { await Self.run(queue: box, backoff: backoff, sleep: sleep) }
    }

    /// The connection is back (the store went `.connected`): a follow that isn't live retries now instead of after its
    /// back-off. Does nothing while live or not started.
    public func retryNow() {
        guard task != nil, !isLive else { return }
        task?.cancel()
        task = nil
        start()
    }

    /// Stops following, unsubscribes (the daemon stops watching when nobody else is) and empties the snapshot. A `start()`
    /// during the stop wins: the new follow is left alone.
    public func stop() async {
        guard let running = task else { return }
        task = nil
        running.cancel()
        await running.value
        guard task == nil else { return }
        reset()
        guard let source = provider() else { return }
        try? await source.unfollowSlots()
    }

    /// Reads only `session`'s cell, never `snapshot`: another session's change or a revision-only push doesn't wake it.
    public func status(for session: SessionID) -> SlotStatus? {
        statuses[session]
    }

    /// `status(for:)` as the transcript shows it (`SlotStatus.ofAgentJobs`), from its own cell.
    public func agentStatus(for session: SessionID) -> SlotStatus? {
        agentStatuses[session]
    }

    /// Runs `session`'s waiting jobs next. Errors propagate.
    public func prioritize(_ session: SessionID) async throws {
        guard let source = provider() else { throw ClientError.connectionClosed }
        try await source.prioritizeSlot(session: session, minutes: nil)
    }

    public func cancel(_ job: SlotJob) async throws {
        guard let source = provider() else { throw ClientError.connectionClosed }
        try await source.cancelSlot(job: job.id)
    }

    /// Internal for tests.
    func apply(_ next: SlotSnapshot) {
        if snapshot != next { snapshot = next }
        updateStatuses()
        if !isLive { isLive = true }
    }

    private func reset() {
        if snapshot != .empty { snapshot = .empty }
        updateStatuses()
        if isLive { isLive = false }
    }

    private func updateStatuses() {
        update(statuses, with: SlotStatus.of)
        update(agentStatuses, with: SlotStatus.ofAgentJobs)
    }

    /// Every session with a job gets its status (a new cell if none: one made by a read starts nil); every other cell
    /// goes nil. Statuses are computed once per session with a job, never per cell.
    private func update(
        _ cells: ObservedCells<SessionID, SlotStatus?>, with status: (SessionID, SlotSnapshot) -> SlotStatus?
    ) {
        let snapshot = snapshot
        var queued: [SessionID: SlotStatus] = [:]
        for session in Set(snapshot.jobs.compactMap(\.sessionID)) { queued[session] = status(session, snapshot) }
        cells.updateAll { queued.removeValue(forKey: $0) }
        for (session, status) in queued { cells.set(session, status) }
    }

    /// Holds the queue weakly between awaits: a queue dropped without `stop()` ends its loop.
    private static func run(
        queue: Weak, backoff: Backoff, sleep: @Sendable (Duration) async throws -> Void
    ) async {
        var attempt = 0
        while !Task.isCancelled {
            guard queue.value != nil else { return }
            if let source = queue.value?.provider() {
                do {
                    let (first, events) = try await source.followSlots()
                    attempt = 0
                    // No strong binding may outlive an await: `for await` below would keep the queue alive.
                    guard !Task.isCancelled, queue.value != nil else { return }
                    queue.value?.apply(first)
                    for await next in events {
                        guard !Task.isCancelled, queue.value != nil else { return }
                        queue.value?.apply(next)
                    }
                } catch is CancellationError {
                    return
                } catch {
                    // Back off below.
                }
            }
            if Task.isCancelled { return }
            guard let after = queue.value else { return }
            after.reset()
            attempt += 1
            do { try await sleep(backoff.delay(forAttempt: attempt)) } catch { return }
        }
    }
}

/// Not a `weak` parameter: a parameter would keep the queue alive for the whole loop.
@MainActor private struct Weak {
    weak var value: SlotQueue?
    init(_ value: SlotQueue) { self.value = value }
}
