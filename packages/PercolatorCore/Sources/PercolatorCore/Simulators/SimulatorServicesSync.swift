import Foundation
import os
import PercolatorProtocol
import SlotsClient

/// Keeps each private simulator's off-list in xcslot's registry equal to its checkout's `simulators.services` (ADR 0045,
/// #1322). The daemon is the only reader of the config layers; xcslot writes `disabled.plist` from the entry before any
/// boot it does. Pushed at `simulator.ensure`, on a config change (watcher, the tool's write, host settings) and at every
/// look (`interval`; devices a run created with `sim ensure --private` get it there). A booted device whose change only
/// turned services on gets them started live by xcslot (#1363); any other change waits for `SimulatorServicesReboot`.
/// Each open checkout's off-list goes to xcslot too (#1517, ADR 0059): a simulator a run creates starts with it.
actor SimulatorServicesSync {
    static let interval = Duration.seconds(60)
    /// How long a new session waits for its checkout's list to reach xcslot (`prepare`).
    static let prepareLimit = Duration.seconds(5)
    /// How long a boot waits for xcslot to write the device's stored list (`prepareBoot`).
    static let bootLimit = Duration.seconds(10)

    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "simulators")

    private let registry: any SimulatorRegistry
    /// A checkout's settings; nil = not a checkout of this daemon's projects or sessions (left alone).
    private let settings: @Sendable (String, SimulatorEntitlements.Look) async -> SimulatorServiceSettings?
    /// Every open checkout (canonical).
    private let checkouts: @Sendable () async -> [String]
    /// Each checkout's entitlements, shared with `simulator.services`.
    let entitlements: SimulatorEntitlements
    let reboots: SimulatorServicesReboot
    private let sleep: @Sendable (Duration) async throws -> Void
    private var logged: Set<String> = []
    private var stopped = false
    /// Applies under way; `stop` waits for them.
    private var active = 0
    private var drained: [CheckedContinuation<Void, Never>] = []
    /// A live start a background push (`syncAll`) applied, by udid: the next `sync` reports it once (its own call then
    /// finds nothing to change).
    private var unreported: [String: (off: [String], started: [String], startsAtNextBoot: [String])] = [:]

    /// The list xcslot has for each checkout, as far as this daemon knows: none after a start, so each goes once.
    private var stored: [String: [String]] = [:]
    /// The last store per checkout: one at a time, in order.
    private var storing: [String: Task<Void, Never>] = [:]
    /// Callers waiting in `wait(atMost:for:)`.
    private var preparing: [UUID: CheckedContinuation<Void, Never>] = [:]

    init(
        registry: any SimulatorRegistry, reboots: SimulatorServicesReboot, clock: any Clock<Duration> = ContinuousClock(),
        entitlements: SimulatorEntitlements = SimulatorEntitlements(), checkouts: @escaping @Sendable () async -> [String] = { [] },
        settings: @escaping @Sendable (String, SimulatorEntitlements.Look) async -> SimulatorServiceSettings?
    ) {
        self.registry = registry
        self.reboots = reboots
        self.entitlements = entitlements
        self.checkouts = checkouts
        self.settings = settings
        sleep = { try await clock.sleep(for: $0) }
    }

    /// Looks now and every `interval` until cancelled.
    func run() async {
        while !Task.isCancelled {
            await syncAll()
            do { try await sleep(Self.interval) } catch { return }
        }
    }

    /// No xcslot call starts after this returns (before the home lock goes); waits for applies under way, then reboots.
    func stop() async {
        stopped = true
        if active > 0 { await withCheckedContinuation { drained.append($0) } }
        await reboots.stop()
    }

    /// Every open checkout's list, then every registered private simulator (one registry read, no `simctl` unless something
    /// changed). Entitlements: only the files known already.
    func syncAll() async {
        guard !stopped else { return }
        let open = await checkouts()
        entitlements.keep(only: Set(open))
        stored = stored.filter { open.contains($0.key) }
        for worktree in open {
            guard !stopped, let settings = await settings(worktree, .known) else { continue }
            await store(settings, for: worktree)
        }
        guard !stopped, let list = await registry.list(registryOnly: true) else { return }
        let worktrees = Set(list.sims.filter { $0.servicesOff != nil }.map(\.worktree))
        for worktree in worktrees.sorted() {
            // Read again: the stores above took time, and a change made meanwhile must not be undone.
            guard let settings = await settings(worktree, .known) else { continue }
            await applyIfStale(settings, worktree: worktree, list: list)
        }
    }

    /// `apply` in the background when `list` (registry only) shows a private simulator of `worktree` with another set.
    private func applyIfStale(_ settings: SimulatorServiceSettings, worktree: String, list: SlotsSimList) async {
        let stale = list.sims.contains { $0.worktree == worktree && $0.servicesOff.map { $0 != settings.off } == true }
        if stale { _ = await apply(settings, worktree: worktree, background: true) }
    }

    /// `worktree`'s private simulators, each set to its checkout's list (nil settings = the checkout's own read, its
    /// entitlements scanned again).
    @discardableResult
    func sync(worktree: String, settings given: SimulatorServiceSettings? = nil) async -> [Device] {
        var resolved = given
        if resolved == nil { resolved = await settings(worktree, .full) }
        guard let resolved else { return [] }
        await store(resolved, for: worktree)
        return await apply(resolved, worktree: worktree)
    }

    /// A new session's checkout (#1517): its list is in xcslot before the session's first command can create a simulator,
    /// and the simulators an earlier session left at this path (a recycled slot) follow it.
    /// Waits at most `prepareLimit`; the work goes on behind it.
    func prepare(worktree: String) async {
        guard !stopped else { return }
        // A checkout made again at the same path: xcslot may have dropped the old one's list.
        stored[worktree] = nil
        await wait(atMost: Self.prepareLimit) {
            guard let settings = await self.settings(worktree, .full) else { return }
            await self.store(settings, for: worktree)
            if await !self.stopped, let list = await self.registry.list(registryOnly: true) {
                await self.applyIfStale(settings, worktree: worktree, list: list)
            }
        }
    }

    /// `udid` is about to be booted by `simctl` (#1577): xcslot writes a private simulator's stored list into its file first
    /// (no change to the list; a booted one's file is left alone). A set changed while it was up applies only this way
    /// once it was shut down. Never fails; waits at most `bootLimit`. Another simulator is left alone.
    func prepareBoot(udid: String) async {
        await wait(atMost: Self.bootLimit) { await self.writeStored(udid: udid) }
    }

    private func writeStored(udid: String) async {
        guard !stopped else { return }
        active += 1
        defer { finishedOne() }
        // xcslot matches the udid exactly: the entry's own spelling.
        guard let sim = await registry.list(registryOnly: true)?.sims.first(where: { $0.udid.uppercased() == udid.uppercased() }),
              sim.servicesOff != nil, !stopped else { return }
        if case .failure(let error) = await registry.call(.services(udid: sim.udid, overrides: nil), as: SlotsSimServicesState.self) {
            log("simulator \(sim.udid): services not written before its boot (\(error.message))")
        }
    }

    /// Returns once `work` is done or `limit` has passed (`work` goes on behind it).
    private func wait(atMost limit: Duration, for work: @escaping @Sendable () async -> Void) async {
        let id = UUID()
        Task {
            await work()
            prepared(id)
        }
        let timer = Task {
            do { try await sleep(limit) } catch { return }
            prepared(id)
        }
        // Both tasks run on this actor only once this suspends.
        await withCheckedContinuation { preparing[id] = $0 }
        timer.cancel()
    }

    private func prepared(_ id: UUID) { preparing.removeValue(forKey: id)?.resume() }

    /// xcslot's list for `worktree` = `settings`' (nothing sent when it already is). A failure is tried again at the next look.
    private func store(_ settings: SimulatorServiceSettings, for worktree: String) async {
        let previous = storing[worktree]
        let task = Task {
            await previous?.value
            guard !stopped, stored[worktree] != settings.off else { return }
            active += 1
            defer { finishedOne() }
            switch await registry.call(
                .checkoutServices(worktree: worktree, overrides: settings.overrides), as: SlotsSimCheckoutServices.self) {
            case .success: stored[worktree] = settings.off
            case .failure(let error):
                stored[worktree] = nil
                log("checkout \(worktree): simulator services not stored (\(error.message))")
            }
        }
        storing[worktree] = task
        await task.value
        if storing[worktree] == task { storing[worktree] = nil }
    }

    private func finishedOne() {
        active -= 1
        if active == 0 { drained.forEach { $0.resume() }; drained = [] }
    }

    /// One private simulator as `sync` left it.
    struct Device: Sendable, Equatable {
        var udid: String
        var name: String
        var booted: Bool
        var off: [String]
        /// The table labels its runtime lacks (nil = unchecked).
        var unknownLabels: [String]?
        /// Booted and changed (#1363): the labels the change turned on that launchd loaded now; nil = not tried.
        var started: [String]?
        /// Booted and changed: the labels it turned on that start at the next boot.
        var startsAtNextBoot: [String]?
        var rebootPending: Bool
    }

    /// A booted device whose list changed (xcslot didn't write its file) reboots when free unless the change only turned
    /// services on and xcslot started them all (#1363). Turning off never stops a job live: it may serve a running test.
    static func needsReboot(before: [String], state: SlotsSimServicesState) -> Bool {
        guard let startsAtNextBoot = state.startsAtNextBoot, state.started != nil else { return true }
        let turnedOff = SlotsSimServices.disabledLabels(off: state.off).subtracting(SlotsSimServices.disabledLabels(off: before))
        return !turnedOff.isEmpty || !startsAtNextBoot.isEmpty
    }

    private func apply(_ settings: SimulatorServiceSettings, worktree: String, background: Bool = false) async -> [Device] {
        guard !stopped else { return [] }
        active += 1
        defer { finishedOne() }
        // With `simctl` states: a device not shut down (booted, booting, unknown) whose list changed needs a reboot.
        guard let list = await registry.list(inside: worktree) else { return [] }
        let desired = settings.off
        var devices: [Device] = []
        for sim in list.sims where sim.worktree == worktree {
            guard !stopped else { break }
            guard let before = sim.servicesOff, let name = sim.name else { continue }
            let change: [String: Bool]? = before == desired ? nil : settings.overrides
            let booted = sim.state != "Shutdown"
            var device = Device(udid: sim.udid, name: name, booted: booted, off: before, rebootPending: false)
            switch await registry.call(.services(udid: sim.udid, overrides: change), as: SlotsSimServicesState.self) {
            case .success(let state):
                device.off = state.off
                device.unknownLabels = state.unknownLabels
                device.started = state.started
                device.startsAtNextBoot = state.startsAtNextBoot
                // A live start = booted by now, whatever the list said.
                if state.started != nil { device.booted = true }
                // xcslot wrote the file: it was shut down after all.
                if change != nil, device.booted, !state.written, state.off != before, Self.needsReboot(before: before, state: state) {
                    await reboots.mark(sim.udid)
                }
                if change != nil {
                    unreported[sim.udid] = background ? state.started.flatMap { started in
                        state.startsAtNextBoot.map { (state.off, started, $0) }
                    } : nil
                } else if !background, let earlier = unreported.removeValue(forKey: sim.udid), earlier.off == state.off, device.booted {
                    device.started = earlier.started
                    device.startsAtNextBoot = earlier.startsAtNextBoot
                }
            case .failure(let error):
                log("simulator \(sim.udid): services not set (\(error.message))")
            }
            device.rebootPending = await reboots.isPending(sim.udid)
            devices.append(device)
        }
        return devices
    }

    /// Once per distinct message.
    private func log(_ message: String) {
        guard logged.insert(message).inserted else { return }
        Self.logger.error("\(message, privacy: .public)")
    }
}
