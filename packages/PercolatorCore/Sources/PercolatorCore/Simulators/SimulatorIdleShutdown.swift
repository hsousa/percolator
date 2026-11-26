import Foundation
import os
import PercolatorProtocol
import Slots

/// Shuts a checkout's booted simulator down once it has sat unused (#1018, ADR 0027). Only devices `xcslot`'s registry
/// names; unused = no xcslot device lease, no service hold and no session tab showing it, here or in another daemon.
actor SimulatorIdleShutdown {
    static let interval = Duration.seconds(60)
    /// How stale a booted device's recorded use gets before it is written again.
    static let touchAfter: TimeInterval = 3600

    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "simulators")

    private let service: SimulatorService
    private let uses: SimulatorUses
    /// `XCSLOT_HOME`/`HOME`, as `xcslot` finds its store.
    private let environment: @Sendable () async -> [String: String]
    /// `xcslot.simIdleShutdownMinutes`, read per check; 0 = off.
    private let minutes: @Sendable () -> Int
    /// The devices any session's simulator tab shows.
    private let shownUDIDs: @Sendable () async -> Set<String>
    private let sleep: @Sendable () async throws -> Void
    private let elapsed: @Sendable () -> Duration
    /// Dates the recorded uses.
    private let now: @Sendable () -> Date
    /// Registry reads and lease probes block on files: never on the cooperative pool.
    private let io = DispatchQueue(label: "percolator.simulators.idle")
    /// Per uppercased udid: `elapsed()` when it was first seen unused, since last seen otherwise.
    private var idleSince: [String: Duration] = [:]
    private var logged: Set<String> = []

    init(
        service: SimulatorService, environment: @escaping @Sendable () async -> [String: String],
        minutes: @escaping @Sendable () -> Int, shownUDIDs: @escaping @Sendable () async -> Set<String>,
        uses: SimulatorUses = SimulatorUses(), clock: any Clock<Duration> = ContinuousClock(),
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.uses = uses
        self.now = now
        self.service = service
        self.environment = environment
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
        // Other daemons see what this one uses from the start, not a first interval later (#1029).
        _ = await resolveStore()
        while !Task.isCancelled {
            do { try await sleep() } catch { return }
            await check()
        }
    }

    /// One look at the private simulators. A failed device list read changes nothing; an unreadable registry names none.
    func check() async {
        let limit = minutes()
        let store = await resolveStore()
        let sims = store.sims
        let entries = await onIO { (try? sims.entries()) ?? [] }
        let registered = Set(entries.filter { $0.name != nil }.map { $0.udid.uppercased() })
        // A booted private device is in use, however it is driven: recorded so it never expires (#1019). Also while off.
        let date = now()
        let stale = entries.filter {
            SimulatorExpiry.isPrivate($0) && SimulatorExpiry.untouched($0, now: date) >= Self.touchAfter
        }
        guard !registered.isEmpty, limit > 0 || !stale.isEmpty else {
            idleSince = [:]
            return
        }
        let booted: Set<String>
        do { booted = try await service.bootedUDIDs() } catch {
            log("simulator list failed: \(error)")
            return
        }
        await touch(stale.filter { booted.contains($0.udid.uppercased()) }, in: sims, at: date)
        guard limit > 0 else {
            idleSince = [:]
            return
        }
        let candidates = registered.intersection(booted)
        idleSince = idleSince.filter { candidates.contains($0.key) }
        for udid in candidates.sorted() {
            guard await isUnused(udid, devices: store.devices) else {
                idleSince[udid] = nil
                continue
            }
            let now = elapsed()
            guard let since = idleSince[udid] else {
                idleSince[udid] = now
                continue
            }
            guard now - since >= .seconds(limit * 60), !Task.isCancelled else { continue }
            // A failure waits out another full period.
            idleSince[udid] = nil
            // Held until the device is down: no other daemon shuts it down or publishes a use unseen.
            guard let claim = await uses.claim(udid: udid) else { continue }
            defer {
                claim.release()
                uses.refresh()
            }
            do {
                if try await service.shutdownIfUnused(udid: udid) {
                    Self.logger.info("shut down idle simulator \(udid, privacy: .public)")
                }
            } catch {
                log("could not shut down idle simulator \(udid): \(error)")
            }
        }
    }

    /// xcslot's store, also where this daemon publishes its uses (#1029). Each call retries a use not yet published.
    private func resolveStore() async -> SlotStore {
        let values = await environment()
        let store = await SlotMonitor.resolveStore(environment: { values })
        uses.use(root: store.sims.root)
        return store
    }

    private func touch(_ entries: [SimRegistry.Entry], in sims: SimRegistry, at date: Date) async {
        guard !entries.isEmpty else { return }
        let failure = await onIO { () -> String? in
            do {
                for entry in entries { try sims.touch(udid: entry.udid, name: entry.name ?? "", now: date) }
                return nil
            } catch { return String(describing: error) }
        }
        if let failure { log("could not record a simulator's use: \(failure)") }
    }

    /// A lease that can't be probed counts as held.
    private func isUnused(_ udid: String, devices: Slots.DeviceStore) async -> Bool {
        guard await onIO({ devices.isHeld(udid: udid) }) == false else { return false }
        guard await !shownUDIDs().contains(where: { $0.uppercased() == udid }) else { return false }
        guard await !service.isInUse(udid: udid) else { return false }
        return await !uses.isUsed(udid: udid)
    }

    /// Once per distinct message.
    private func log(_ message: String) {
        guard logged.insert(message).inserted else { return }
        Self.logger.error("\(message, privacy: .public)")
    }

    private func onIO<T: Sendable>(_ body: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            io.async { continuation.resume(returning: body()) }
        }
    }
}
