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
/// only labels the payload. While anyone is subscribed a poll re-reads every `interval` (picks up boots from
/// Xcode/`simctl`), and `nudge` (the service's change hook) re-reads at once. A subscriber is pushed only when its state
/// differs from the last one it got. A failed list (`devices` nil) keeps the last devices and sets `listProblem` until a
/// list succeeds.
///
/// #1477, a hung `simctl list` (each read then takes the runner's 30 s) never holds a subscribe for long: one arriving
/// while others are subscribed (the poll keeps the state fresh) answers the last state at once and re-reads behind it;
/// one with nothing fresh to answer (no read yet, or nobody subscribed since) waits for a read, joining one already
/// running, for at most `waitLimit`; past it, it answers what is known with `listProblem` and the read pushes the rest.
actor SimulatorStateHub: SimulatorStateSubscribing {
    /// devices nil = the list failed (the last devices are kept).
    typealias Read = @Sendable () async -> (devices: [SimulatorDevice]?, attached: [SimulatorDeviceState])

    /// `SimulatorState.listProblem` while the device list fails or is late.
    static let listProblem = "Couldn't list simulators: the list may be out of date."

    private struct Subscriber {
        let session: SessionID
        let continuation: AsyncStream<SimulatorState>.Continuation
        var last: SimulatorState
    }

    /// A caller waiting for the read numbered `ticket` (or a later one); resumed true once it finished, false past its
    /// limit.
    private struct Waiter {
        let id: UUID
        let ticket: Int
        let continuation: CheckedContinuation<Bool, Never>
    }

    private let read: Read
    private let interval: Duration
    private let clock: any Clock<Duration>
    private let waitLimit: Duration
    private let waitClock: any Clock<Duration>
    private var subscribers: [UUID: Subscriber] = [:]
    private var devices: [SimulatorDevice] = []
    private var attached: [SimulatorDeviceState] = []
    private var listFailed = false
    private var poll: Task<Void, Never>?
    private var stopped = false
    /// The sound of each device a test run holds, by uppercased udid (#1612).
    private var sounds: (@Sendable () async -> [String: SimulatorSound])?
    /// Reads are numbered when they start; one that completes after a later-started read was applied is dropped, so a
    /// slow read never overwrites newer state.
    private var readsStarted = 0
    private var readApplied = 0
    /// The pass running reads one after another; `dirty` = someone asked for a read during its current one.
    private var loading: Task<Void, Never>?
    private var dirty = false
    private var readWaiters: [Waiter] = []

    /// `waitLimit` on `waitClock`: how long a subscribe with nothing fresh to answer waits for a read.
    init(read: @escaping Read, interval: Duration = .seconds(2), clock: any Clock<Duration> = ContinuousClock(),
         waitLimit: Duration = .seconds(3), waitClock: any Clock<Duration> = ContinuousClock()) {
        self.read = read
        self.interval = interval
        self.clock = clock
        self.waitLimit = waitLimit
        self.waitClock = waitClock
    }

    func setSounds(_ sounds: @escaping @Sendable () async -> [String: SimulatorSound]) { self.sounds = sounds }

    var subscriberCount: Int { subscribers.count }
    /// A poll task runs iff `subscriberCount > 0`.
    var isPolling: Bool { poll != nil }

    func subscribe(_ session: SessionID) async -> SimulatorStateSubscription {
        let (stream, continuation) = AsyncStream.makeStream(of: SimulatorState.self, bufferingPolicy: .bufferingNewest(1))
        let id = UUID()
        // Fresh only while someone is subscribed (the poll runs) and a read has landed.
        let waits = !stopped && (readApplied == 0 || subscribers.isEmpty)
        let late = waits ? !(await awaitRead(joiningRunning: true, limit: waitLimit)) : false
        var state = state(for: session)
        if late { state.listProblem = Self.listProblem }
        // Re-checked after the read: a `stop` while it ran must not leave a live stream behind.
        guard !stopped else {
            continuation.finish()
            return SimulatorStateSubscription(id: id, state: state, events: stream)
        }
        subscribers[id] = Subscriber(session: session, continuation: continuation, last: state)
        startPolling()
        // Registered before the refresh runs (no suspension in between), so its result reaches this subscriber.
        if !waits { Task { _ = await self.awaitRead(joiningRunning: false, limit: nil) } }
        return SimulatorStateSubscription(id: id, state: state, events: stream)
    }

    func unsubscribe(_ id: UUID) {
        subscribers.removeValue(forKey: id)?.continuation.finish()
        if subscribers.isEmpty { stopPolling() }
    }

    /// Re-reads now and pushes to each subscriber whose state differs from its last. Nothing is read without subscribers.
    /// Returns once a read that started after this call finished (or the hub stopped).
    func nudge() async {
        guard !stopped, !subscribers.isEmpty else { return }
        _ = await awaitRead(joiningRunning: false, limit: nil)
    }

    /// Waits for one read: a new one (started after this call), or with `joiningRunning` the one already running.
    /// Coalesced: while a read runs, asking for a new one only marks the pass dirty (it reads once more after the running
    /// one) and waits for that next read, never for the pass to end: polls and nudges keep a pass of slow reads going for
    /// as long as they arrive. A burst = at most one read running plus one follow-up, never concurrent `simctl list`s.
    /// False = `limit` passed first.
    private func awaitRead(joiningRunning: Bool, limit: Duration?) async -> Bool {
        guard !stopped else { return true }
        let ticket: Int
        if loading == nil {
            ticket = readsStarted + 1
            loading = Task { await self.drainLoads() }
        } else if joiningRunning {
            // A pass whose first read hasn't started yet: that read (`readsStarted + 1` then) also resumes this ticket.
            ticket = readsStarted
        } else {
            ticket = readsStarted + 1
            dirty = true
            joinedLoads += 1
        }
        let waiterID = UUID()
        // Started before the waiter is added, but runs on this actor only once the wait below suspends.
        let timer = limit.map { limit in
            Task { [weak self, waitClock] in
                do { try await waitClock.sleep(for: limit) } catch { return }
                await self?.timeOut(waiterID)
            }
        }
        let finished = await withCheckedContinuation { continuation in
            readWaiters.append(Waiter(id: waiterID, ticket: ticket, continuation: continuation))
        }
        timer?.cancel()
        return finished
    }

    private func timeOut(_ id: UUID) {
        guard let index = readWaiters.firstIndex(where: { $0.id == id }) else { return }
        readWaiters.remove(at: index).continuation.resume(returning: false)
    }

    /// Reads until no read was asked for during the last one.
    private func drainLoads() async {
        repeat {
            dirty = false
            await load()
        } while dirty && !stopped
        loading = nil
        // Stopped mid-pass: nothing reads for the ones still waiting.
        resumeWaiters(upTo: .max)
    }

    /// Calls that joined a running pass instead of starting their own (test seam).
    private(set) var joinedLoads = 0

    /// Ends every stream and cancels polling; later subscribes get a finished stream.
    func stop() {
        stopped = true
        for subscriber in subscribers.values { subscriber.continuation.finish() }
        subscribers.removeAll()
        stopPolling()
        resumeWaiters(upTo: .max)
    }

    private func state(for session: SessionID) -> SimulatorState {
        SimulatorState(sessionID: session, devices: devices, attached: attached,
                       listProblem: listFailed ? Self.listProblem : nil)
    }

    private func load() async {
        readsStarted += 1
        let ticket = readsStarted
        var result = await read()
        if let sounds, !result.attached.isEmpty {
            let sounds = await sounds()
            for index in result.attached.indices { result.attached[index].sound = sounds[result.attached[index].udid.uppercased()] }
        }
        defer { resumeWaiters(upTo: ticket) }
        guard ticket > readApplied, !stopped else { return }
        readApplied = ticket
        if let listed = result.devices { devices = listed }
        listFailed = result.devices == nil
        attached = result.attached
        for (id, subscriber) in subscribers {
            let state = state(for: subscriber.session)
            guard state != subscriber.last else { continue }
            subscribers[id]?.last = state
            subscriber.continuation.yield(state)
        }
    }

    private func resumeWaiters(upTo ticket: Int) {
        let done = readWaiters.filter { $0.ticket <= ticket }
        readWaiters.removeAll { $0.ticket <= ticket }
        for waiter in done { waiter.continuation.resume(returning: true) }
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
