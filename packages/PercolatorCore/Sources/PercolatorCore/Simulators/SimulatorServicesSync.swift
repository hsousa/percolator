import Foundation
import os
import PercolatorProtocol
import SlotsClient

/// Keeps each private simulator's off-list in xcslot's registry equal to its checkout's `simulators.services` (ADR 0045,
/// #1322). The daemon is the only reader of the config layers; xcslot writes `disabled.plist` from the entry before any
/// boot it does. Pushed at `simulator.ensure`, on a config change (watcher, the tool's write, host settings) and at every
/// look (`interval`; devices a run created with `sim ensure --private` get it there). A booted device whose change only
/// turned services on gets them started live by xcslot (#1363); any other change waits for `SimulatorServicesReboot`.
actor SimulatorServicesSync {
    static let interval = Duration.seconds(60)

    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "simulators")

    private let registry: any SimulatorRegistry
    /// A checkout's settings; nil = not a checkout of this daemon's projects or sessions (left alone).
    private let settings: @Sendable (String) async -> SimulatorServiceSettings?
    let reboots: SimulatorServicesReboot
    private let sleep: @Sendable () async throws -> Void
    private var logged: Set<String> = []
    private var stopped = false
    /// Applies under way; `stop` waits for them.
    private var active = 0
    private var drained: [CheckedContinuation<Void, Never>] = []
    /// A live start a background push (`syncAll`) applied, by udid: the next `sync` reports it once (its own call then
    /// finds nothing to change).
    private var unreported: [String: (off: [String], started: [String], startsAtNextBoot: [String])] = [:]

    init(
        registry: any SimulatorRegistry, reboots: SimulatorServicesReboot, clock: any Clock<Duration> = ContinuousClock(),
        settings: @escaping @Sendable (String) async -> SimulatorServiceSettings?
    ) {
        self.registry = registry
        self.reboots = reboots
        self.settings = settings
        sleep = { try await clock.sleep(for: Self.interval) }
    }

    /// Looks now and every `interval` until cancelled.
    func run() async {
        while !Task.isCancelled {
            await syncAll()
            do { try await sleep() } catch { return }
        }
    }

    /// No xcslot call starts after this returns (before the home lock goes); waits for applies under way, then reboots.
    func stop() async {
        stopped = true
        if active > 0 { await withCheckedContinuation { drained.append($0) } }
        await reboots.stop()
    }

    /// Every registered private simulator (one registry read, no `simctl` unless something changed).
    func syncAll() async {
        guard !stopped, let list = await registry.list(registryOnly: true) else { return }
        let worktrees = Set(list.sims.filter { $0.servicesOff != nil }.map(\.worktree))
        for worktree in worktrees.sorted() {
            guard let settings = await settings(worktree) else { continue }
            let stale = list.sims.filter { $0.worktree == worktree && $0.servicesOff.map { $0 != settings.off } == true }
            if !stale.isEmpty { _ = await apply(settings, worktree: worktree, background: true) }
        }
    }

    /// `worktree`'s private simulators, each set to its checkout's list (nil settings = the checkout's own read).
    @discardableResult
    func sync(worktree: String, settings given: SimulatorServiceSettings? = nil) async -> [Device] {
        var resolved = given
        if resolved == nil { resolved = await settings(worktree) }
        guard let resolved else { return [] }
        return await apply(resolved, worktree: worktree)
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
        defer {
            active -= 1
            if active == 0 { drained.forEach { $0.resume() }; drained = [] }
        }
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
