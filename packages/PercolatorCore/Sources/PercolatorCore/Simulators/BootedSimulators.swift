import Foundation
import os
import PercolatorProtocol
import SlotsClient

/// Whether the daemon executable keeps the booted inventory (#1304). Always on in Release; a DEBUG daemon turns it off with
/// `PERCOLATOR_BOOTED_SIMULATORS=0`, so UI-test daemons on the real `simctl` never look at this Mac's devices. The
/// variable is ignored in Release.
public enum BootedSimulatorsSwitch {
    public static func isEnabled(environment: [String: String] = ProcessInfo.processInfo.environment, debug: Bool = PercolatorHome.isDebugBuild) -> Bool {
        guard debug else { return true }
        return environment["PERCOLATOR_BOOTED_SIMULATORS"] != "0"
    }
}

/// Every booted simulator on the host, why it is up and what it costs (ADR 0044, #1304). Shuts nothing down.
actor BootedSimulators {
    static let interval = Duration.seconds(5)
    /// 15 minutes at `interval`.
    static let maxSamples = 180

    /// Who holds a device in this daemon's `SimulatorService` (holds and attaches under way).
    struct Holds: Sendable, Equatable {
        /// A client's connection: it streams the device.
        var client = false
        /// An agent's tool connection.
        var tool = false
        /// Anything else.
        var other = false
    }

    /// What the daemon knows beyond `simctl`, the registry and the process table.
    struct Context: Sendable {
        /// By uppercased udid.
        var holds: @Sendable () async -> [String: Holds]
        var usedByAnotherDaemon: @Sendable (String) async -> Bool
        var sessions: @Sendable () async -> (sessions: [Session], projects: [Project])
        /// The pins in force by uppercased udid (#1306).
        var pins: @Sendable () async -> [String: SimulatorPins.Pin] = { [:] }
    }

    private struct Device: Decodable {
        var udid: String
        var name: String?
        var state: String
        var deviceTypeIdentifier: String?
        var lastBootedAt: String?
    }

    /// What is remembered of a device while it stays booted.
    private struct Track {
        var bootedAt: Date?
        var lastUsedAt: Date
        var samples: [SlotTimelineSample] = []
        var latest: (footprintBytes: UInt64, processes: Int, cpuPercent: Double?)?
        /// The CPU times of the last sample and when it was taken: the next one's baseline.
        var baseline: (at: Duration, cpu: [Int32: UInt64])?
        var highCPU = SimulatorHighCPUEpisode()
    }

    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "simulators")

    private let simctl: any SimctlRunning
    private let registry: any SimulatorRegistry
    private let context: Context
    private let processes: any SimulatorProcessSource
    private let publish: @Sendable ([BootedSimulator]) async -> Void
    /// Hears each high-CPU episode once, after the list that shows it is published (#1573).
    private let warn: @Sendable (SimulatorHighCPU) async -> Void
    private let cores: Int
    private let sleep: @Sendable () async throws -> Void
    private let elapsed: @Sendable () -> Duration
    private let now: @Sendable () -> Date

    /// By uppercased udid; only booted devices.
    private var tracks: [String: Track] = [:]
    private var typeNames: [String: String] = [:]
    /// Identifiers `simctl list devicetypes` was already asked about.
    private var askedTypes: Set<String> = []
    private var running = false
    private var stopped = false
    /// Test seam.
    var isStopped: Bool { stopped }
    /// Calls waiting on a look already under way (tests).
    private(set) var joined = 0
    private var pass: Task<Void, Never>?
    private var pending = false
    private var pendingSample = false
    private var logged: Set<String> = []

    init(
        simctl: any SimctlRunning, registry: any SimulatorRegistry, context: Context,
        processes: any SimulatorProcessSource = LiveSimulatorProcesses(), clock: any Clock<Duration> = ContinuousClock(),
        now: @escaping @Sendable () -> Date = { Date() }, cores: Int = ProcessInfo.processInfo.activeProcessorCount,
        warn: @escaping @Sendable (SimulatorHighCPU) async -> Void = { _ in }, publish: @escaping @Sendable ([BootedSimulator]) async -> Void
    ) {
        self.simctl = simctl
        self.registry = registry
        self.context = context
        self.processes = processes
        self.now = now
        self.cores = cores
        self.warn = warn
        self.publish = publish
        sleep = { try await clock.sleep(for: Self.interval) }
        elapsed = Self.stopwatch(clock)
    }

    private static func stopwatch<C: Clock>(_ clock: C) -> @Sendable () -> Duration where C.Duration == Duration {
        let start = clock.now
        return { start.duration(to: clock.now) }
    }

    /// Looks and samples now and every `interval` until cancelled.
    func run() async {
        running = true
        defer { running = false }
        while !Task.isCancelled {
            await refresh(sample: true)
            do { try await sleep() } catch { return }
        }
    }

    /// The daemon booted, shut down or held something: look again without waiting (no sample: those stay evenly
    /// spaced). Nothing while `run` isn't.
    func nudge() async {
        guard running else { return }
        await refresh(sample: false)
    }

    /// Ends for good: cancels the look under way and returns once it is over, so none outlives the daemon.
    func stop() async {
        stopped = true
        pass?.cancel()
        await pass?.value
    }

    /// `udid`'s samples, oldest first; empty for a device that isn't booted.
    func samples(udid: String) -> [SlotTimelineSample] { tracks[udid.uppercased()]?.samples ?? [] }

    /// Returns once a look that started after this call is published. One look at a time; calls during one share the next.
    func refresh(sample: Bool) async {
        guard !stopped else { return }
        pending = true
        pendingSample = pendingSample || sample
        if let pass {
            joined += 1
            await pass.value
            return
        }
        let task = Task {
            while pending, !stopped {
                let sample = pendingSample
                pending = false
                pendingSample = false
                await look(sample: sample)
            }
            pass = nil
        }
        pass = task
        await task.value
    }

    /// A failed device list changes nothing.
    private func look(sample: Bool) async {
        let booted: [(runtime: String, device: Device)]
        do {
            booted = try await bootedDevices()
        } catch {
            log("simulator list failed: \(error)")
            return
        }
        let udids = Set(booted.map { $0.device.udid.uppercased() })
        tracks = tracks.filter { udids.contains($0.key) }
        for (_, device) in booted { track(device) }
        // An unreadable registry names none: every device is then outside.
        let entries = booted.isEmpty ? [] : await registry.list(registryOnly: true)?.sims ?? []
        let registered = Dictionary(entries.map { ($0.udid.uppercased(), $0) }, uniquingKeysWith: { first, _ in first })
        let owners = await owners(of: Set(registered.filter { udids.contains($0.key) && $0.value.name != nil }.map(\.value.worktree)))
        let holds = await context.holds()
        let pins = booted.isEmpty ? [:] : await context.pins()
        let started = sample ? await takeSample(udids) : []
        await nameTypes(booted.compactMap(\.device.deviceTypeIdentifier))

        var list: [BootedSimulator] = []
        for (runtime, device) in booted {
            let udid = device.udid.uppercased()
            let entry = registered[udid]
            let owned = entry?.name != nil
            let pin = pins[udid]
            let reason = await reason(udid: udid, holds: holds[udid] ?? Holds(), entry: entry, pinned: pin != nil)
            guard var track = tracks[udid] else { continue }
            // A pin is not a use: the eviction orders pinned devices by their real last use.
            if reason != .idle, reason != .outside, reason != .kept { track.lastUsedAt = now() }
            tracks[udid] = track
            list.append(BootedSimulator(
                udid: device.udid, name: device.name ?? "", deviceType: device.deviceTypeIdentifier.map(typeName),
                runtime: SimulatorProvider.runtimeName(runtime), sessionID: owned ? entry.flatMap { owners[$0.worktree] } : nil,
                checkout: owned ? entry.map { URL(fileURLWithPath: $0.worktree).lastPathComponent } : nil, outside: !owned,
                reason: reason, bootedAt: track.bootedAt, lastUsedAt: track.lastUsedAt, keptUntil: pin?.keptUntil,
                keptBySessionID: pin?.bySessionID,
                footprintBytes: track.latest?.footprintBytes, processes: track.latest?.processes, cpuPercent: track.latest?.cpuPercent, keptAt: pin?.keptAt,
                highCPUSince: track.highCPU.since))
        }
        guard !stopped else { return }
        await publish(list.sorted { $0.udid < $1.udid })
        for simulator in list where started.contains(simulator.udid.uppercased()) {
            await warn(SimulatorHighCPU(simulator: simulator, cores: cores))
        }
    }

    /// Remembers a device from its first listing, dated by its boot when `simctl` says it.
    private func track(_ device: Device) {
        let udid = device.udid.uppercased()
        let bootedAt = device.lastBootedAt.flatMap { try? Date($0, strategy: .iso8601) }
        // Booted again between two looks: nothing remembered of the earlier run holds.
        if let known = tracks[udid]?.bootedAt, let bootedAt, known != bootedAt { tracks[udid] = nil }
        var track = tracks[udid] ?? Track(bootedAt: bootedAt, lastUsedAt: bootedAt ?? now())
        track.bootedAt = bootedAt ?? track.bootedAt
        tracks[udid] = track
    }

    private func bootedDevices() async throws -> [(runtime: String, device: Device)] {
        struct Listing: Decodable { let devices: [String: [Device]] }
        let listing = try JSONDecoder().decode(Listing.self, from: try await simctl.run(["list", "devices", "-j"]))
        return listing.devices.flatMap { runtime, devices in
            devices.filter { $0.state == "Booted" }.map { (runtime, $0) }
        }
    }

    /// The first that applies. A registered device whose lease can't be probed counts as held.
    private func reason(udid: String, holds: Holds, entry: SlotsSimList.Sim?, pinned: Bool) async -> BootedSimulatorReason {
        if holds.client { return .live }
        if entry?.leased == true { return .test }
        if holds.tool { return .agent }
        if holds.other || (entry != nil && entry?.leased == nil) { return .held }
        if await context.usedByAnotherDaemon(udid) { return .held }
        if pinned { return .kept }
        return entry?.name != nil ? .idle : .outside
    }

    /// The most recently active unarchived session of each of `worktrees` that has one.
    private func owners(of worktrees: Set<String>) async -> [String: SessionID] {
        guard !worktrees.isEmpty else { return [:] }
        let state = await context.sessions()
        // Off the cooperative pool: a checkout's canonical path is a `realpath`.
        return await BlockingIO.runToCompletion {
            let projects = Dictionary(state.projects.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            var owners: [String: Session] = [:]
            let workspaces = Set(state.projects.compactMap(\.workspaceSessionID))
            // Oldest first, so the newest activity (then the lowest id) is the one left; a project's workspace, which shows no
            // row, only without another.
            let sessions = state.sessions.filter { $0.status != .archived }.sorted {
                let (first, second) = (workspaces.contains($0.id), workspaces.contains($1.id))
                if first != second { return first }
                return $0.lastActivityAt == $1.lastActivityAt ? $0.id.description > $1.id.description : $0.lastActivityAt < $1.lastActivityAt
            }
            for session in sessions {
                guard let project = projects[session.projectID] else { continue }
                let worktree = CheckoutEnvironment.checkout(session: session, project: project).worktree
                if worktrees.contains(worktree) { owners[worktree] = session }
            }
            return owners.mapValues(\.id)
        }
    }

    /// The devices whose high-CPU episode starts with this sample.
    private func takeSample(_ udids: Set<String>) async -> Set<String> {
        let processes = processes
        let found = await BlockingIO.runToCompletion { processes.simulatorProcesses(udids: udids) }
        let at = elapsed()
        let date = now()
        var started: Set<String> = []
        for udid in udids {
            guard var track = tracks[udid] else { continue }
            guard let usages = found[udid], !usages.isEmpty else {
                track.highCPU.calm(from: track.baseline?.at ?? at, to: at)
                track.latest = nil
                track.baseline = nil
                tracks[udid] = track
                continue
            }
            let footprint = usages.values.reduce(0) { $0 &+ $1.footprintBytes }
            var percent: Double?
            if let baseline = track.baseline, at > baseline.at {
                // A process born since the baseline spent all its time inside the interval.
                let spent = usages.reduce(UInt64(0)) { total, entry in
                    let before = baseline.cpu[entry.key] ?? 0
                    return total &+ (entry.value.cpuNanoseconds > before ? entry.value.cpuNanoseconds - before : 0)
                }
                percent = Double(spent) / 1e9 / ((at - baseline.at) / .seconds(1)) * 100
                if let percent, track.highCPU.observe(percent: percent, from: baseline.at, to: at, date: date, cores: cores) {
                    started.insert(udid)
                }
            }
            track.baseline = (at, usages.mapValues(\.cpuNanoseconds))
            track.latest = (footprint, usages.count, percent)
            // The first look has no CPU figure: it is no point on a chart.
            if let percent {
                track.samples.append(SlotTimelineSample(at: date, cpuPercent: percent, footprintBytes: footprint, processes: usages.count))
                track.samples.removeFirst(max(0, track.samples.count - Self.maxSamples))
            }
            tracks[udid] = track
        }
        return started
    }

    /// Asks `simctl` for the device types' names, once per identifier it hasn't seen.
    private func nameTypes(_ identifiers: [String]) async {
        let unknown = Set(identifiers).subtracting(askedTypes)
        guard !unknown.isEmpty else { return }
        struct Listing: Decodable {
            struct Entry: Decodable { let identifier: String; let name: String }
            let devicetypes: [Entry]
        }
        guard let data = try? await simctl.run(["list", "devicetypes", "-j"]),
              let listing = try? JSONDecoder().decode(Listing.self, from: data) else { return }
        for entry in listing.devicetypes { typeNames[entry.identifier] = entry.name }
        askedTypes.formUnion(unknown)
    }

    /// `…SimDeviceType.iPhone-17-Pro` reads "iPhone 17 Pro" when `simctl` didn't name it.
    private func typeName(_ identifier: String) -> String {
        typeNames[identifier]
            ?? (identifier.split(separator: ".").last.map { $0.replacingOccurrences(of: "-", with: " ") } ?? identifier)
    }

    /// Once per distinct message.
    private func log(_ message: String) {
        guard logged.insert(message).inserted else { return }
        Self.logger.error("\(message, privacy: .public)")
    }
}
