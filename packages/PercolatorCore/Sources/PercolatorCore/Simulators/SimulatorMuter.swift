import Foundation
import os
import PercolatorProtocol
import SlotsClient

/// The simulator a process runs in, as its `launchd_sim` names it.
struct SimulatorOfProcess: Sendable, Equatable {
    /// Uppercased.
    var udid: String
    /// A parallel-testing clone's (`Clone <n> of <name>`): the name of the device it was made from.
    var cloneOf: String?
}

extension SimulatorProcessSource {
    /// Each of `pids` that runs in a simulator; `unread`: those in one that couldn't be told (its folder or name unreadable
    /// just now), to be asked again. `name` reads a device folder's name (its `device.plist`).
    func simulators(of pids: [Int32], name: (URL) -> String? = SimulatorDeviceFolder.name)
        -> (found: [Int32: SimulatorOfProcess], unread: Set<Int32>) {
        guard !pids.isEmpty else { return ([:], []) }
        let tree = tree()
        var roots: [Int32: SimulatorOfProcess?] = [:]
        var found: [Int32: SimulatorOfProcess] = [:]
        var unread: Set<Int32> = []
        for pid in pids {
            guard let root = tree.ancestry(of: pid).first(where: { self.name(of: $0) == "launchd_sim" }) else { continue }
            if roots[root] == nil {
                let simulator = SimulatorDeviceFolder.find(in: arguments(of: root)).flatMap { folder in
                    name(folder).map { SimulatorOfProcess(udid: folder.lastPathComponent.uppercased(), cloneOf: SlotsSimClones.sourceName(cloneName: $0)) }
                }
                roots[root] = .some(simulator)
            }
            if let simulator = roots[root] ?? nil { found[pid] = simulator } else { unread.insert(pid) }
        }
        return (found, unread)
    }
}

/// A simulator's folder (`…/CoreSimulator/Devices/<udid>`, a clone's `…/XCTestDevices/<udid>`).
enum SimulatorDeviceFolder {
    /// The one a `launchd_sim`'s arguments lie in.
    static func find(in arguments: [String]) -> URL? {
        for argument in arguments {
            let parts = argument.split(separator: "/", omittingEmptySubsequences: false)
            guard let index = parts.indices.dropFirst().first(where: { parts[$0 - 1].hasSuffix("Devices") && UUID(uuidString: String(parts[$0])) != nil })
            else { continue }
            return URL(fileURLWithPath: parts[...index].joined(separator: "/"), isDirectory: true)
        }
        return nil
    }

    static func name(_ folder: URL) -> String? {
        guard let data = try? Data(contentsOf: folder.appending(path: "device.plist")),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return nil }
        return plist["name"] as? String
    }
}

/// Mutes the sessions' own simulators, and the parallel-testing clones made from them, while a test run holds them (#1612):
/// each of their processes Core Audio knows gets a `SimulatorMute`. A device counts as held by its xcslot lease, never by
/// `BootedSimulatorReason` (`live` hides a test). A mute that fails is logged and the sound stays on; nothing waits for it.
actor SimulatorMuter {
    static let interval = Duration.seconds(5)
    /// Reads of the registry in a row that may go unanswered before nothing counts as held.
    static let maxMisses = 3
    /// One read's limit, far under the registry's own: a hung xcslot must not keep a simulator silent.
    static let readTimeout = Duration.seconds(10)

    private struct Lease: Equatable {
        /// nil from an older xcslot: a lease taken again between two reads then passes for the same one.
        var id: String?
        var name: String
        /// Its checkout's `simulators.muteDuringTests`.
        var mutes: Bool
    }

    /// Core Audio's processes, and the simulator of each one not known before.
    private struct Look: Sendable {
        var all: Set<AudioProcess>
        var new: [(process: AudioProcess, simulator: SimulatorOfProcess?)]
    }

    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "simulators")

    private let audio: any SimulatorAudio
    private let processes: any SimulatorProcessSource
    private let registry: any SimulatorRegistry
    private let clock: any Clock<Duration>
    private let deviceName: @Sendable (URL) -> String?
    /// `simulators.muteDuringTests` by checkout.
    private let settings: @Sendable (Set<String>) async -> [String: Bool]
    /// `sounds()` changed. Never waited for by a read or the person: it only tells.
    private let changed: @Sendable () -> Void

    /// By uppercased udid: the owned devices a run holds.
    private var leases: [String: Lease] = [:]
    /// Devices whose sound the person turned on, with the lease it holds for.
    private var soundOn: [String: String?] = [:]
    /// Core Audio's processes at the last look, each with its simulator (nil = in none).
    private var known: [AudioProcess: SimulatorOfProcess?] = [:]
    private var mutes: [AudioProcess: any SimulatorMute] = [:]
    /// Not tried again for the lease it failed under.
    private var failed: [AudioProcess: Lease] = [:]
    /// The audio server started again: the objects known here mean nothing.
    private var restarted = false
    private var misses = 0
    private var stopped = false
    private var applying: Task<Void, Never>?
    private var applyAgain = false
    private var reading: Task<Void, Never>?
    private var readAgain = false

    init(
        audio: any SimulatorAudio, processes: any SimulatorProcessSource = LiveSimulatorProcesses(), registry: any SimulatorRegistry,
        clock: any Clock<Duration> = ContinuousClock(), deviceName: @escaping @Sendable (URL) -> String? = SimulatorDeviceFolder.name,
        settings: @escaping @Sendable (Set<String>) async -> [String: Bool], changed: @escaping @Sendable () -> Void = {}
    ) {
        self.audio = audio
        self.processes = processes
        self.registry = registry
        self.clock = clock
        self.deviceName = deviceName
        self.settings = settings
        self.changed = changed
    }

    /// Follows Core Audio's processes, and the leases every `interval` while a simulator has any, until cancelled.
    func run() async {
        let changes = audio.changes()
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                for await change in changes {
                    await self.apply(afterRestart: change == .restarted)
                }
            }
            group.addTask {
                while !Task.isCancelled {
                    await self.apply()
                    if await self.isNeeded { await self.readLeases() }
                    do { try await self.clock.sleep(for: Self.interval) } catch { return }
                }
            }
        }
    }

    /// Ends for good, every sound back.
    func stop() async {
        stopped = true
        reading?.cancel()
        await applying?.value
        await release(Array(mutes.keys))
    }

    /// Whether each device a run holds is silent, by uppercased udid; a device whose checkout doesn't mute is absent.
    func sounds() -> [String: SimulatorSound] {
        leases.filter(\.value.mutes).reduce(into: [:]) { $0[$1.key] = soundOn[$1.key] == nil ? .muted : .on }
    }

    /// The person's choice for the run that holds `udid` now; its clones keep following the setting.
    func setSound(udid: String, on: Bool) async throws {
        let udid = udid.uppercased()
        guard let lease = leases[udid], lease.mutes else {
            throw ProtocolError(code: .invalidRequest, message: "No test run is muting this simulator")
        }
        if on { soundOn[udid] = .some(lease.id) } else { soundOn[udid] = nil }
        await apply()
        changed()
    }

    private var isNeeded: Bool { !leases.isEmpty || known.values.contains { $0 != nil } }

    // MARK: Leases

    /// Returns once a read that started after this call is applied. One at a time; calls during one share the next.
    func readLeases() async {
        readAgain = true
        if reading == nil {
            reading = Task {
                while readAgain, !stopped {
                    readAgain = false
                    await readOnce()
                }
                reading = nil
            }
        }
        await reading?.value
    }

    private func readOnce() async {
        let before = sounds()
        if let sims = await list() {
            misses = 0
            // One whose lease can't be probed stays as it was. A run still waiting for its slot uses nothing yet.
            let held = sims.filter { $0.name != nil && $0.leaseQueued != true && ($0.leased ?? (leases[$0.udid.uppercased()] != nil)) }
            let mutes = await settings(Set(held.map(\.worktree)))
            let known = leases
            leases = held.reduce(into: [:]) { leases, sim in
                let udid = sim.udid.uppercased()
                let id = sim.leaseID ?? known[udid]?.id
                leases[udid] = Lease(id: id, name: sim.name ?? "", mutes: mutes[sim.worktree] ?? ResolvedConfig.defaultSimulatorsMuteDuringTests)
            }
            // The choice ends with the run it was made for.
            soundOn = soundOn.filter { udid, id in leases[udid].map { $0.id == id } ?? false }
        } else {
            misses += 1
            // Never silent for long on an answer that no longer comes.
            if misses >= Self.maxMisses { leases = [:] }
        }
        await apply()
        if sounds() != before { changed() }
    }

    /// The registry's simulators; nil when xcslot doesn't answer in time.
    private func list() async -> [SlotsSimList.Sim]? {
        let registry = registry, clock = clock
        return await withTaskGroup(of: [SlotsSimList.Sim]?.self) { group in
            group.addTask { await registry.list(registryOnly: true)?.sims }
            group.addTask {
                try? await clock.sleep(for: Self.readTimeout)
                return nil
            }
            defer { group.cancelAll() }
            return await group.next() ?? nil
        }
    }

    // MARK: Mutes

    /// Mutes and releases what the processes, leases and choices now say. One at a time; calls during one share the next.
    func apply(afterRestart: Bool = false) async {
        applyAgain = true
        if afterRestart { restarted = true }
        if applying == nil {
            applying = Task {
                while applyAgain, !stopped {
                    applyAgain = false
                    await applyOnce()
                }
                applying = nil
            }
        }
        await applying?.value
    }

    private func applyOnce() async {
        if restarted {
            // Its ids may come back for new objects.
            restarted = false
            (known, failed) = ([:], [:])
            await release(Array(mutes.keys))
        }
        let audio = audio, processes = processes, deviceName = deviceName
        let seen = known
        let look = await BlockingIO.runToCompletion { () -> Look? in
            guard let all = audio.processes() else { return nil }
            let new = all.filter { seen[$0] == nil }
            let simulators = processes.simulators(of: new.map(\.pid), name: deviceName)
            // An unread one stays unknown: the next pass asks again.
            return Look(all: Set(all), new: new.filter { !simulators.unread.contains($0.pid) }.map { ($0, simulators.found[$0.pid]) })
        }
        // Core Audio couldn't say: the processes known are still the best answer.
        let listed = look ?? Look(all: Set(seen.keys), new: [])
        known = known.filter { listed.all.contains($0.key) }
        for (process, simulator) in listed.new { known[process] = .some(simulator) }

        await release(mutes.keys.filter { !isMuted($0) })
        failed = failed.filter { isMuted($0.key) && lease(over: $0.key) == $0.value }
        // The lease may have started since the last read. Not awaited: what is known applies now.
        if listed.new.contains(where: { $0.simulator != nil && !isMuted($0.process) }), !stopped { Task { await readLeases() } }

        for process in known.keys where mutes[process] == nil && failed[process] == nil {
            // Asked again per process: a run may have ended, or the person turned the sound on, meanwhile.
            guard !stopped, isMuted(process), let lease = lease(over: process) else { continue }
            let result = await BlockingIO.runToCompletion { Result { try audio.mute(process) } }
            switch result {
            case .success(let mute): mutes[process] = mute
            case .failure(let error):
                failed[process] = lease
                Self.logger.error("simulator process \(process.pid) keeps its sound: \(String(describing: error), privacy: .public)")
            }
        }
    }

    /// The lease a process plays under: its device's own, or that of the device its clone was made from.
    private func lease(over process: AudioProcess) -> Lease? {
        guard let simulator = known[process] ?? nil else { return nil }
        return leases[simulator.udid] ?? simulator.cloneOf.flatMap { source in leases.values.first { $0.name == source } }
    }

    private func isMuted(_ process: AudioProcess) -> Bool {
        guard let lease = lease(over: process), lease.mutes, let simulator = known[process] ?? nil else { return false }
        return leases[simulator.udid] == nil || soundOn[simulator.udid] == nil
    }

    private func release(_ processes: [AudioProcess]) async {
        let released = processes.compactMap { mutes.removeValue(forKey: $0) }
        guard !released.isEmpty else { return }
        await BlockingIO.runToCompletion { released.forEach { $0.release() } }
    }
}
