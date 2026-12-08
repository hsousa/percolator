import Foundation
import os
import PercolatorProtocol
import SlotsClient

/// Shuts a checkout's booted simulator down once it has sat unused (#1018, ADR 0027). Only devices `xcslot`'s registry
/// names; unused = no xcslot device lease, no service hold and no session tab showing it, here or in another daemon.
/// The registry, leases and the shutdown itself go through `xcslot sim` (#1060).
actor SimulatorIdleShutdown {
    static let interval = Duration.seconds(60)
    /// How stale a booted device's recorded use gets before it is written again (xcslot's `SimAPI.touchAfter`).
    static let touchAfter: TimeInterval = 3600

    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "simulators")

    private let service: SimulatorService
    private let uses: SimulatorUses
    private let registry: any SimulatorRegistry
    /// `xcslot.simIdleShutdownMinutes`, read per check; 0 = off.
    private let minutes: @Sendable () -> Int
    /// The devices any session's simulator tab shows.
    private let shownUDIDs: @Sendable () async -> Set<String>
    /// When a pin on the uppercased udid ends (#1306); nil = not pinned. A pinned device is not idle.
    private let keptUntil: @Sendable (String) async -> Date?
    /// Per uppercased udid seen unused but pinned at the last check: when the pin ends.
    private var kept: [String: Date] = [:]
    private let sleep: @Sendable () async throws -> Void
    private let elapsed: @Sendable () -> Duration
    /// Dates the recorded uses.
    private let now: @Sendable () -> Date
    /// Per uppercased udid: `elapsed()` when it was first seen unused, since last seen otherwise.
    private var idleSince: [String: Duration] = [:]
    /// The minutes the last check read (`deadlines` reads no config).
    private var limit = 0
    private var logged: Set<String> = []

    init(
        service: SimulatorService, registry: any SimulatorRegistry,
        minutes: @escaping @Sendable () -> Int, shownUDIDs: @escaping @Sendable () async -> Set<String>,
        uses: SimulatorUses = SimulatorUses(), clock: any Clock<Duration> = ContinuousClock(),
        now: @escaping @Sendable () -> Date = { Date() }, keptUntil: @escaping @Sendable (String) async -> Date? = { _ in nil }
    ) {
        self.keptUntil = keptUntil
        self.uses = uses
        self.now = now
        self.service = service
        self.registry = registry
        self.minutes = minutes
        self.shownUDIDs = shownUDIDs
        sleep = { try await clock.sleep(for: Self.interval) }
        elapsed = Self.stopwatch(clock)
    }

    private static func stopwatch<C: Clock>(_ clock: C) -> @Sendable () -> Duration where C.Duration == Duration {
        let start = clock.now
        return { start.duration(to: clock.now) }
    }

    /// Checks every `interval` until cancelled.
    func run() async {
        while !Task.isCancelled {
            do { try await sleep() } catch { return }
            await check()
        }
    }

    /// One look at the private simulators. A failed device list read changes nothing; an unreadable registry names none.
    func check() async {
        // A use lock another daemon's claim refused is taken again now (#1029).
        uses.refresh()
        let limit = minutes()
        self.limit = limit
        // The registry and leases only: the service lists the booted devices itself (no second `simctl` per check).
        let entries = await registry.list(prefix: SimulatorExpiry.privatePrefix, registryOnly: true)?.sims ?? []
        let named = Dictionary(entries.filter { $0.name != nil }.map { ($0.udid.uppercased(), $0) }, uniquingKeysWith: { first, _ in first })
        // A booted private device is in use, however it is driven: recorded so it never expires (#1019). Also while off.
        let date = now()
        let stale = entries.filter {
            SimulatorExpiry.isPrivate($0.name) && date.timeIntervalSince($0.lastUsed ?? $0.registeredAt) >= Self.touchAfter
        }
        guard !named.isEmpty, limit > 0 || !stale.isEmpty else {
            idleSince = [:]
            kept = [:]
            return
        }
        let booted: Set<String>
        do { booted = try await service.bootedUDIDs() } catch {
            log("simulator list failed: \(error)")
            return
        }
        // xcslot records each booted private one past `touchAfter` itself.
        if stale.contains(where: { booted.contains($0.udid.uppercased()) }) {
            _ = await registry.changes(.expire(prefix: SimulatorExpiry.privatePrefix, delete: .none, shutdown: []))
        }
        guard limit > 0 else {
            idleSince = [:]
            kept = [:]
            return
        }
        let candidates = Set(named.keys).intersection(booted)
        idleSince = idleSince.filter { candidates.contains($0.key) }
        kept = [:]
        for udid in candidates.sorted() {
            guard let entry = named[udid], await isUnused(entry) else {
                idleSince[udid] = nil
                continue
            }
            // Pinned: kept, and idle only from the first check after the pin ends.
            if let until = await keptUntil(udid) {
                idleSince[udid] = nil
                kept[udid] = until
                continue
            }
            let now = elapsed()
            guard let since = idleSince[udid] else {
                idleSince[udid] = now
                continue
            }
            guard now - since >= .seconds(limit * 60), !Task.isCancelled else { continue }
            // xcslot's refusal (after the teardown) tries the next check.
            idleSince[udid] = nil
            let shutdown = OwnedSimulatorShutdown(service: service, registry: registry, uses: uses)
            switch await shutdown(udid: udid, registered: entry.udid) {
            case .down: Self.logger.info("shut down idle simulator \(udid, privacy: .public)")
            case .inUse, .claimRefused: break
            case .refused:
                idleSince[udid] = since
                log("xcslot did not shut down idle simulator \(udid); trying again at the next check")
            }
        }
    }

    /// When each device seen unused will be shut down if it stays so (`BootedSimulator.nextShutdownAt`), by uppercased
    /// udid; a pinned one's counts from its pin's end. Empty while off.
    func deadlines() -> [String: Date] {
        guard limit > 0 else { return [:] }
        let now = elapsed(), date = self.now()
        let idle = idleSince.mapValues { since in
            let left = since + .seconds(limit * 60) - now
            return date.addingTimeInterval(max(0, left / .seconds(1)))
        }
        return idle.merging(kept.mapValues { $0.addingTimeInterval(TimeInterval(limit * 60)) }) { first, _ in first }
    }

    /// A lease that can't be probed counts as held.
    private func isUnused(_ entry: SlotsSimList.Sim) async -> Bool {
        let udid = entry.udid.uppercased()
        guard entry.leased == false else { return false }
        guard await !shownUDIDs().contains(where: { $0.uppercased() == udid }) else { return false }
        guard await !service.isInUse(udid: udid) else { return false }
        return await !uses.isUsed(udid: udid)
    }

    /// Once per distinct message.
    private func log(_ message: String) {
        guard logged.insert(message).inserted else { return }
        Self.logger.error("\(message, privacy: .public)")
    }
}
