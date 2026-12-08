import Foundation
import os
import PercolatorProtocol

/// Keeps booted simulators at or below `xcslot.simBootCap` and frees them while xcslot holds a build for memory (ADR 0044,
/// #1305). Works on the booted inventory's lists (`BootedSimulators`): no `simctl` of its own. Only ever shuts down an
/// evictable device (owned, reason `idle`, unused for `idleGrace`), through `OwnedSimulatorShutdown`; never an outside one.
/// A pinned one (reason `kept`, #1306) never goes over the cap; memory reclaim takes it only once nothing unpinned is
/// evictable and xcslot has held a build for memory for over `pinnedHold`.
actor SimulatorEviction {
    /// How often memory reclaim looks.
    static let interval = Duration.seconds(60)
    /// How long an idle device stays protected after its last use.
    static let idleGrace: TimeInterval = 120
    /// How long a memory hold must have lasted, without a break, before reclaim takes a pinned device.
    static let pinnedHold = Duration.seconds(600)

    struct Inputs: Sendable {
        /// The resolved cap, read per check; 0 = off (no eviction, no reclaim).
        var cap: @Sendable () async -> Int
        /// Whether xcslot holds a waiting ticket for memory now (`SlotJob.memoryWait`).
        var memoryHeld: @Sendable () async -> Bool
        /// The idle shutdown's deadlines by uppercased udid (`SimulatorIdleShutdown.deadlines`).
        var idleDeadlines: @Sendable () async -> [String: Date]
        /// Whether `udid` (uppercased) is pinned now: re-checked right before each shutdown of an unpinned one, so a pin
        /// placed after the look keeps it.
        var isPinned: @Sendable (String) async -> Bool = { _ in false }
    }

    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "simulators")

    private let shutdown: OwnedSimulatorShutdown
    private let inputs: Inputs
    private let sleep: @Sendable () async throws -> Void
    private let elapsed: @Sendable () -> Duration
    private let now: @Sendable () -> Date
    /// `elapsed()` at the first reclaim check that saw the current memory hold; nil while none is seen.
    private var holdSince: Duration?
    /// The inventory's last list.
    private var latest: [BootedSimulator] = []
    /// When this eviction started: a device first seen by a restarted daemon may carry an old `lastUsedAt` (its boot)
    /// while its client hasn't reconnected yet, so nothing is evictable before `idleGrace` has passed since.
    private let startedAt: Date
    /// The eviction under way (over cap or reclaim): one at a time.
    private var pass: Task<Void, Never>?
    private var stopped = false
    private var logged: Set<String> = []

    init(
        shutdown: OwnedSimulatorShutdown, inputs: Inputs, clock: any Clock<Duration> = ContinuousClock(),
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.shutdown = shutdown
        self.inputs = inputs
        self.now = now
        startedAt = now()
        sleep = { try await clock.sleep(for: Self.interval) }
        elapsed = Self.stopwatch(clock)
    }

    private static func stopwatch<C: Clock>(_ clock: C) -> @Sendable () -> Duration where C.Duration == Duration {
        let start = clock.now
        return { start.duration(to: clock.now) }
    }

    /// Memory reclaim every `interval` until cancelled.
    func run() async {
        while !Task.isCancelled {
            do { try await sleep() } catch { return }
            await reclaim()
        }
    }

    /// Ends for good: no new pass, and the one under way is over when this returns.
    func stop() async {
        stopped = true
        pass?.cancel()
        await pass?.value
    }

    /// The inventory looked: `list` with `nextShutdownAt` filled, and the cap it was judged against (0 = off). Over the
    /// cap, an eviction starts unless one is under way (the next look tries again); never awaited, so a look never waits.
    func observe(_ list: [BootedSimulator]) async -> (list: [BootedSimulator], cap: Int) {
        latest = list
        let cap = await inputs.cap()
        let deadlines = await inputs.idleDeadlines()
        let line = cap > 0 ? Set(Self.idleOwned(list).prefix(max(0, list.count - cap)).map(\.udid)) : []
        let annotated = list.map { device in
            var device = device
            guard Self.isIdleOwned(device) || Self.isKeptOwned(device) else { return device }
            var times: [Date] = []
            if let deadline = deadlines[device.udid.uppercased()] { times.append(deadline) }
            var capTimes: [Date] = []
            if line.contains(device.udid), let used = lastUse(device) { capTimes.append(used.addingTimeInterval(Self.idleGrace)) }
            // Over the cap a pinned one is evictable once its pin ends and it is past the grace.
            if cap > 0, list.count > cap, Self.isKeptOwned(device), let until = device.keptUntil, let used = lastUse(device) {
                capTimes.append(max(until, used.addingTimeInterval(Self.idleGrace)))
            }
            device.nextShutdownAt = (times + capTimes).min()
            // A tie reads as the cap's.
            device.nextShutdownOverCap = device.nextShutdownAt.map { capTimes.min() == $0 }
            return device
        }
        if cap > 0, list.count > cap, pass == nil, !stopped, !evictable(list).isEmpty {
            pass = Task { await self.evictOverCap(cap: cap) }
        }
        return (annotated, cap)
    }

    /// One memory check: while xcslot holds a build for memory, one evictable device goes, least recently used first,
    /// even below the cap; a pinned one only when no unpinned one is left and the hold has lasted over `pinnedHold` (a
    /// check that doesn't see the hold starts it over). xcslot is asked only when something could go (each ask may run
    /// `xcslot status`).
    func reclaim() async {
        guard !stopped, await inputs.cap() > 0, !evictable(latest).isEmpty || !evictable(latest, pinned: true).isEmpty,
              await inputs.memoryHeld() else {
            holdSince = nil
            return
        }
        let since = holdSince ?? elapsed()
        holdSince = since
        let takesPinned = elapsed() - since > Self.pinnedHold
        while let running = pass { await running.value }
        guard !stopped else { return }
        let unpinned = evictable(latest)
        let devices = unpinned.isEmpty && takesPinned ? evictable(latest, pinned: true) : unpinned
        guard !devices.isEmpty else { return }
        let task = Task {
            await self.evict(devices, reason: unpinned.isEmpty ? "memory, pinned" : "memory", pinned: unpinned.isEmpty) { $0 == 0 }
        }
        pass = task
        await task.value
        pass = nil
    }

    /// Returns once no eviction is under way (tests).
    func settled() async {
        while let running = pass { await running.value }
    }

    /// Until the booted count fits, recounted before each shutdown from the newest look (a device that went down meanwhile,
    /// by the idle shutdown or the person, counts as gone), less the ones this pass shut down that it may still list.
    private func evictOverCap(cap: Int) async {
        var gone: Set<String> = []
        await evict(evictable(latest), reason: "over the cap of \(cap)", pinned: false) { _ in
            self.latest.filter { !gone.contains($0.udid) }.count > cap
        } downed: { gone.insert($0) }
        pass = nil
    }

    /// Shuts down `devices` in order while `goOn(downed so far)`; a refused one is skipped (logged) and tried again at the
    /// next check. Unless `pinned`, one pinned since the look is skipped.
    private func evict(
        _ devices: [BootedSimulator], reason: String, pinned: Bool, while goOn: (Int) -> Bool, downed: (String) -> Void = { _ in }
    ) async {
        var count = 0
        for device in devices {
            guard goOn(count), !stopped, !Task.isCancelled else { return }
            if !pinned, await inputs.isPinned(device.udid.uppercased()) { continue }
            switch await shutdown(udid: device.udid.uppercased(), registered: device.udid, droppingOwnUse: true) {
            case .down:
                count += 1
                downed(device.udid)
                Self.logger.info("shut down simulator \(device.udid, privacy: .public) (\(reason, privacy: .public))")
            case .inUse, .claimRefused: break
            case .refused: log("xcslot did not shut down simulator \(device.udid); trying again at the next check")
            }
        }
    }

    /// Owned, reason `idle` (`kept` when `pinned`) and unused for `idleGrace` (counting this eviction's start as a use),
    /// least recently used first.
    private func evictable(_ list: [BootedSimulator], pinned: Bool = false) -> [BootedSimulator] {
        let date = now()
        return Self.owned(list, pinned ? .kept : .idle).filter { device in
            lastUse(device).map { date.timeIntervalSince($0) >= Self.idleGrace } ?? false
        }
    }

    private func lastUse(_ device: BootedSimulator) -> Date? { device.lastUsedAt.map { max($0, startedAt) } }

    private static func isIdleOwned(_ device: BootedSimulator) -> Bool { !device.outside && device.reason == .idle }

    private static func isKeptOwned(_ device: BootedSimulator) -> Bool { !device.outside && device.reason == .kept }

    private static func idleOwned(_ list: [BootedSimulator]) -> [BootedSimulator] { owned(list, .idle) }

    /// Owned ones up for `reason`, least recently used first (then by udid).
    private static func owned(_ list: [BootedSimulator], _ reason: BootedSimulatorReason) -> [BootedSimulator] {
        list.filter { !$0.outside && $0.reason == reason }.sorted {
            let lhs = $0.lastUsedAt ?? .distantPast, rhs = $1.lastUsedAt ?? .distantPast
            return lhs == rhs ? $0.udid < $1.udid : lhs < rhs
        }
    }

    /// Once per distinct message.
    private func log(_ message: String) {
        guard logged.insert(message).inserted else { return }
        Self.logger.error("\(message, privacy: .public)")
    }
}
