import Foundation
import os
import PercolatorProtocol

/// Keeps the Mac awake while an agent works (#714): holds one `PowerAssertion` while `host.keepAwake` is on (default)
/// and any session `isWorking` or a merge queue lands or a repository is being cloned, across every session. Event-driven: subscribes to the hub, then seeds from the sessions
/// and host settings (hub events at or below the seed's seq are dropped), like `HostNotifier`. Once nothing works it
/// keeps holding for `releaseGrace` (queued turns, child sessions), then while xcslot still holds a job, re-checked
/// every `slotRecheck`; turning the setting off releases at once, and so does `stop`.
actor KeepAwake {
    typealias Seed = @Sendable () async -> (sessions: [Session], settings: HostSettings?, seq: UInt64)

    static let releaseGrace: Duration = .seconds(60)
    static let slotRecheck: Duration = .seconds(60)
    /// How long after a refused assertion it asks again, while work goes on.
    static let holdRetry: Duration = .seconds(60)
    static let reason = "Percolator: an agent is working (Settings > Agents > Stay awake while agents work)"
    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "power")

    private let hub: EventHub
    private let seed: Seed
    private let assertion: any PowerAssertion
    private let clock: any Clock<Duration>
    /// Whether xcslot holds a job (running or queued) now; only asked once the grace has passed.
    private let liveSlotJobs: @Sendable () async -> Bool
    private let hubCapacity: Int

    /// The working sessions and their projects (a removed project drops its own).
    private var working: [SessionID: ProjectID] = [:]
    /// Projects whose merge queue is working (#1590).
    private var landing: Set<ProjectID> = []
    /// A repository is being cloned into a project (#1726).
    private var cloning = false
    private var enabled = ResolvedConfig.defaultKeepAwake
    /// Whether the assertion is held now.
    private(set) var isHolding = false
    private var warned = false
    private var task: Task<Void, Never>?
    private var releasing: Task<Void, Never>?
    private var retrying: Task<Void, Never>?
    private var appliedSeq: UInt64?
    private var settledWaiters: [(seq: UInt64, continuation: CheckedContinuation<Void, Never>)] = []

    init(
        hub: EventHub, seed: @escaping Seed, assertion: any PowerAssertion, clock: any Clock<Duration>,
        liveSlotJobs: @escaping @Sendable () async -> Bool, hubCapacity: Int = EventHub.defaultCapacity
    ) {
        self.hub = hub
        self.seed = seed
        self.assertion = assertion
        self.clock = clock
        self.liveSlotJobs = liveSlotJobs
        self.hubCapacity = hubCapacity
    }

    /// Whether `session` keeps the Mac awake: being created, or an agent with a running turn or background tasks. An
    /// agent waiting on the person doesn't count (it can wait for days); archived sessions never do.
    static func isWorking(_ session: Session) -> Bool {
        switch session.status {
        case .archived, .missing: return false
        case .creating: return true
        default: return session.agents.contains { $0.turn == .running || ($0.runningTasks ?? 0) > 0 }
        }
    }

    /// Subscribes to the hub now (before the seed is read, so no change falls in between) and follows it. Idempotent.
    func start() {
        guard task == nil else { return }
        let events = hub.subscribe(capacity: hubCapacity)
        task = Task { await self.follow(events) }
    }

    /// The project's merge queue started or stopped working (#1590): counts like a working agent.
    func setLanding(_ project: ProjectID, _ isLanding: Bool) {
        guard task != nil else { return }
        if isLanding { landing.insert(project) } else { landing.remove(project) }
        reconcile()
    }

    /// Clones started running or the last one ended (#1726): counts like a working agent.
    func setCloning(_ isCloning: Bool) {
        guard task != nil, cloning != isCloning else { return }
        cloning = isCloning
        reconcile()
    }

    /// Stops following and lets go of the assertion.
    func stop() {
        task?.cancel()
        task = nil
        landing = []
        cloning = false
        releasing?.cancel()
        releasing = nil
        retrying?.cancel()
        retrying = nil
        if isHolding { letGo() }
        for waiter in settledWaiters { waiter.continuation.resume() }
        settledWaiters = []
    }

    /// Returns once the seed and hub seq `seq` are applied (or it stopped). Test hook.
    func settled(through seq: UInt64) async {
        guard task != nil else { return }
        if let appliedSeq, appliedSeq >= seq { return }
        await withCheckedContinuation { settledWaiters.append((seq, $0)) }
    }

    private func follow(_ first: AsyncStream<SequencedEvent>) async {
        var events = first
        while !Task.isCancelled {
            let seeded = await seed()
            guard !Task.isCancelled else { return }
            working = Dictionary(seeded.sessions.filter(Self.isWorking).map { ($0.id, $0.projectID) }, uniquingKeysWith: { _, last in last })
            if let value = seeded.settings?.keepAwake { enabled = value }
            reconcile()
            markApplied(seeded.seq)
            for await sequenced in events where sequenced.seq > seeded.seq {
                // An event delivered before `stop` may run after it: never hold again once stopped.
                guard !Task.isCancelled else { return }
                apply(sequenced.event)
                markApplied(sequenced.seq)
            }
            guard !Task.isCancelled else { return }
            // The hub cut this stream off (fell behind): subscribe again before re-seeding.
            events = hub.subscribe(capacity: hubCapacity)
        }
    }

    private func apply(_ event: Event) {
        switch event {
        case .sessionUpserted(let session):
            working[session.id] = Self.isWorking(session) ? session.projectID : nil
        case .sessionRemoved(let removal):
            working[removal.sessionID] = nil
        case .projectRemoved(let removal):
            working = working.filter { $0.value != removal.projectID }
        case .hostSettingsUpdated(let settings):
            guard let value = settings.keepAwake else { return }
            enabled = value
        default:
            return
        }
        reconcile()
    }

    /// Holds while wanted (cancelling a pending release); once not, releases at once when the setting is off, else after
    /// the grace (`releaseAfterGrace`). A refused assertion is retried on the next change or every `holdRetry` while
    /// still wanted, and warned of once.
    private func reconcile() {
        if enabled && (cloning || !working.isEmpty || !landing.isEmpty) {
            releasing?.cancel()
            releasing = nil
            guard !isHolding else { return }
            isHolding = assertion.hold(reason: Self.reason)
            if isHolding {
                retrying?.cancel()
                retrying = nil
            } else {
                if !warned {
                    warned = true
                    Self.logger.warning("couldn't keep the Mac awake for working agents")
                }
                if retrying == nil { retrying = Task { await self.retryHold() } }
            }
            return
        }
        retrying?.cancel()
        retrying = nil
        guard isHolding else { return }
        guard enabled else {
            releasing?.cancel()
            releasing = nil
            letGo()
            return
        }
        guard releasing == nil else { return }
        releasing = Task { await self.releaseAfterGrace() }
    }

    /// Waits out the grace, then while xcslot holds a job; a change that wants the hold again cancels it.
    private func releaseAfterGrace() async {
        do { try await clock.sleep(for: Self.releaseGrace) } catch { return }
        while !Task.isCancelled {
            let busy = await liveSlotJobs()
            guard !Task.isCancelled else { return }
            guard busy else { break }
            do { try await clock.sleep(for: Self.slotRecheck) } catch { return }
        }
        guard !Task.isCancelled else { return }
        releasing = nil
        letGo()
    }

    /// Asks again every `holdRetry` until held, no longer wanted, or stopped.
    private func retryHold() async {
        do { try await clock.sleep(for: Self.holdRetry) } catch { return }
        guard !Task.isCancelled else { return }
        retrying = nil
        reconcile()
    }

    private func letGo() {
        assertion.release()
        isHolding = false
    }

    private func markApplied(_ seq: UInt64) {
        let applied = max(appliedSeq ?? 0, seq)
        appliedSeq = applied
        let ready = settledWaiters.filter { $0.seq <= applied }
        settledWaiters.removeAll { $0.seq <= applied }
        for waiter in ready { waiter.continuation.resume() }
    }
}
