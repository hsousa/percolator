import Foundation
import PercolatorProtocol

/// A session's simulator feed (#290): `state` now, then `events` each time it changes (newest-only). Cancel by
/// `unsubscribe(id)`.
struct SimulatorStateSubscription: Sendable {
    let id: UUID
    let state: SimulatorState
    let events: AsyncStream<SimulatorState>
}

protocol SimulatorStateSubscribing: Sendable {
    func subscribe(_ session: SessionID) async -> SimulatorStateSubscription
    func unsubscribe(_ id: UUID) async
}

/// The `simulator` envelope's source (#290). Every session sees the host's devices and attached states; the session id
/// only labels the payload. A subscribe reads now and returns that; while anyone is subscribed a poll re-reads every
/// `interval` (picks up boots from Xcode/`simctl`), and `nudge` (the service's change hook) re-reads at once. A subscriber
/// is pushed only when its state differs from the last one it got. A failed list (`devices` nil) keeps the last devices.
actor SimulatorStateHub: SimulatorStateSubscribing {
    /// devices nil = the list failed (the last devices are kept).
    typealias Read = @Sendable () async -> (devices: [SimulatorDevice]?, attached: [SimulatorDeviceState])

    private struct Subscriber {
        let session: SessionID
        let continuation: AsyncStream<SimulatorState>.Continuation
        var last: SimulatorState
    }

    private let read: Read
    private let interval: Duration
    private let clock: any Clock<Duration>
    private var subscribers: [UUID: Subscriber] = [:]
    private var devices: [SimulatorDevice] = []
    private var attached: [SimulatorDeviceState] = []
    private var poll: Task<Void, Never>?
    private var stopped = false
    /// Reads are numbered when they start; one that completes after a later-started read was applied is dropped, so a
    /// slow read never overwrites newer state.
    private var readsStarted = 0
    private var readApplied = 0
    /// The coalescing pass running reads (`nudge`, `subscribe`); `dirty` = a nudge arrived during its current read.
    private var loading: Task<Void, Never>?
    private var dirty = false

    init(read: @escaping Read, interval: Duration = .seconds(2), clock: any Clock<Duration> = ContinuousClock()) {
        self.read = read
        self.interval = interval
        self.clock = clock
    }

    var subscriberCount: Int { subscribers.count }
    /// A poll task runs iff `subscriberCount > 0`.
    var isPolling: Bool { poll != nil }

    func subscribe(_ session: SessionID) async -> SimulatorStateSubscription {
        let (stream, continuation) = AsyncStream.makeStream(of: SimulatorState.self, bufferingPolicy: .bufferingNewest(1))
        let id = UUID()
        if !stopped { await coalescedLoad() }
        let state = SimulatorState(sessionID: session, devices: devices, attached: attached)
        // Re-checked after the read: a `stop` while it ran must not leave a live stream behind.
        guard !stopped else {
            continuation.finish()
            return SimulatorStateSubscription(id: id, state: state, events: stream)
        }
        subscribers[id] = Subscriber(session: session, continuation: continuation, last: state)
        startPolling()
        return SimulatorStateSubscription(id: id, state: state, events: stream)
    }

    func unsubscribe(_ id: UUID) {
        subscribers.removeValue(forKey: id)?.continuation.finish()
        if subscribers.isEmpty { stopPolling() }
    }

    /// Re-reads now and pushes to each subscriber whose state differs from its last. Nothing is read without subscribers.
    /// Coalesced: while a read runs, a nudge (service changes, the poll) only marks it dirty and waits; the running pass
    /// then reads once more. A burst = at most one read running plus one follow-up, never concurrent `simctl list`s.
    /// Returns once a read that started after this call was applied (or dropped).
    func nudge() async {
        guard !stopped, !subscribers.isEmpty else { return }
        await coalescedLoad()
    }

    private func coalescedLoad() async {
        if let running = loading {
            dirty = true
            joinedLoads += 1
            await running.value
            return
        }
        let task = Task { await self.drainLoads() }
        loading = task
        await task.value
    }

    /// Reads until no nudge arrived during the last read.
    private func drainLoads() async {
        repeat {
            dirty = false
            await load()
        } while dirty && !stopped
        loading = nil
    }

    /// Calls that joined a running pass instead of starting their own (test seam).
    private(set) var joinedLoads = 0

    /// Ends every stream and cancels polling; later subscribes get a finished stream.
    func stop() {
        stopped = true
        for subscriber in subscribers.values { subscriber.continuation.finish() }
        subscribers.removeAll()
        stopPolling()
    }

    private func load() async {
        readsStarted += 1
        let ticket = readsStarted
        let result = await read()
        guard ticket > readApplied, !stopped else { return }
        readApplied = ticket
        if let listed = result.devices { devices = listed }
        attached = result.attached
        for (id, subscriber) in subscribers {
            let state = SimulatorState(sessionID: subscriber.session, devices: devices, attached: attached)
            guard state != subscriber.last else { continue }
            subscribers[id]?.last = state
            subscriber.continuation.yield(state)
        }
    }

    private func startPolling() {
        guard poll == nil, !subscribers.isEmpty else { return }
        let clock = clock, interval = interval
        poll = Task { [weak self] in
            while !Task.isCancelled {
                do { try await clock.sleep(for: interval) } catch { return }
                guard let self else { return }
                await self.nudge()
            }
        }
    }

    private func stopPolling() {
        poll?.cancel()
        poll = nil
    }
}
