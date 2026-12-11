import Foundation
import Slots

/// A test run's `-destination name=…` values rewritten to the checkout's private simulators (#1016, ADR 0027). Fails
/// open: a value that can't be isolated stays as written, with one note. Quiet otherwise (one line per rewrite, nothing
/// on stdout, no prune). `XCSLOT_SIM_DEVICES_ROOT`, `XCSLOT_SIMCTL_TIMEOUT` and `XCSLOT_XCRUN` are test hooks.
enum SimIsolation {
    /// Default seconds to wait for another ensure of the same name (`XCSLOT_SIM_ENSURE_WAIT` overrides).
    static let defaultEnsureWait = 30
    /// Default seconds per `simctl` call: a hung one must not keep the run from starting.
    static let defaultSimctlTimeout = 60

    struct Rewrite {
        var command: [String]
        /// Taken from the registry without asking `simctl`: checked if the run fails (`checkAfterFailure`).
        var unchecked: [SimCommand.Ensured] = []
        /// Slimmed while shut down: the run may boot them, checked after it (`checkAfterBoot`).
        var slimmed: [SimAPI.PreparedServices] = []
        /// Slimmed private simulators a parallel test run may clone (#1361): their clones are slimmed while it runs.
        var clones: [SimClones.Source] = []
    }

    static func rewrite(_ command: [String], environment: [String: String]) -> Rewrite {
        let requests = SimDestination.requests(command: command)
        guard !requests.isEmpty, let checkout = SimDestination.checkout(
            environment: environment, isDirectory: SimCommand.directoryExists, gitCheckout: SimCommand.gitCheckout()
        ) else { return Rewrite(command: command) }
        let sims = SlotStore(root: SlotStore.defaultRoot(environment: environment)).sims
        let worktree = Paths.canonical(checkout.path)
        let prefix = SimDestination.prefix(environment: environment)
        // The Xcode the build gets: `DEVELOPER_DIR`, else the `.xcode-version` a nested shim applies (#1065).
        let support = SimRuntimeSupport.active(
            environment: SimCommand.withXcodeChoice(environment, directory: Paths.currentDirectory.path))
        var udids: [Int: String] = [:]
        var unchecked: [SimCommand.Ensured] = []
        var slimmed: [SimAPI.PreparedServices] = []
        var clones: [SimClones.Source] = []
        let cloning = SimClones.mayClone(command)
        let services = servicesContext(environment)
        for request in requests {
            let names = SimDestination.privateNames(prefix: prefix, label: checkout.label, name: request.name, worktree: worktree)
            // Without `OS=`, a registered private simulator of the type on a recorded runtime needs no `simctl`.
            let known = request.os == nil
                ? registered(names, worktree: worktree, sims: sims, support: support, environment: environment) : nil
            if let known { unchecked.append(known) }
            let resolved = known.map { .success($0) }
                ?? resolve(
                    request, names: names, prefix: prefix, label: checkout.label, worktree: worktree, sims: sims, support: support,
                    environment: environment)
            switch resolved {
            case .success(let simulator):
                // Fail open: the use is only bookkeeping.
                try? sims.touch(udid: simulator.udid, name: simulator.name)
                udids[request.index] = simulator.udid
                Console.error(WaitMessage.simRewritten(name: request.name, udid: simulator.udid, privateName: simulator.name))
                // Before the run boots it (ADR 0045); the slimming line (once per device, only with something off)
                // when this run is the one to boot it.
                let prepared = SimAPI.prepareServices(
                    udid: simulator.udid, context: services, note: { Console.error(WaitMessage.simNote($0)) })
                if let prepared, prepared.wasShutDown, prepared.note != nil, !slimmed.contains(where: { $0.udid == prepared.udid }) {
                    if let line = prepared.note { Console.error(WaitMessage.simNote(line)) }
                    slimmed.append(prepared)
                }
                if cloning, let prepared, !prepared.off.isEmpty, !clones.contains(where: { $0.name == prepared.name }) {
                    clones.append(SimClones.Source(name: prepared.name, off: prepared.off))
                }
            case .failure(let failure):
                Console.error(WaitMessage.simSkipped(failure.message))
            }
        }
        return Rewrite(command: SimDestination.rewritten(command, udids: udids), unchecked: unchecked, slimmed: slimmed, clones: clones)
    }

    /// After a failed run (#1030): one `simctl list`; a simulator whose runtime isn't available is marked, so the next run
    /// ensures another (it is kept: the runtime may be another Xcode's or still mounting). The note, if any, is bounded
    /// like a hang's: a stalled stderr never holds the exit.
    static func checkAfterFailure(_ simulators: [SimCommand.Ensured], environment: [String: String]) {
        guard !simulators.isEmpty else { return }
        let listed = SimCommand.run(
            SimCommand.xcrun(environment), ["simctl", "list", "-j"],
            timeout: seconds("XCSLOT_SIMCTL_TIMEOUT", environment) ?? defaultSimctlTimeout)
        guard listed.status == 0, let catalog = try? SimCatalog.parse(listed.stdout) else { return }
        let missing = catalog.onMissingRuntime(Set(simulators.map(\.udid)))
        let sims = SlotStore(root: SlotStore.defaultRoot(environment: environment)).sims
        // Fail open: unmarked, the next failed run tries again.
        guard !missing.isEmpty, (try? sims.markRuntimeMissing(udids: missing)) != nil else { return }
        for simulator in simulators where missing.contains(simulator.udid) {
            BoundedStderr(wall: 3).write(WaitMessage.simRuntimeMissing(udid: simulator.udid, privateName: simulator.name))
        }
    }

    /// The slimming's context: this store, `simctl` hooks, the prefix; no runtime support (nothing is created).
    static func servicesContext(_ environment: [String: String]) -> SimAPI.Context {
        SimAPI.Context(
            store: SlotStore(root: SlotStore.defaultRoot(environment: environment)), xcrun: SimCommand.xcrun(environment),
            simctlTimeout: seconds("XCSLOT_SIMCTL_TIMEOUT", environment) ?? defaultSimctlTimeout,
            defaultPrefix: SimDestination.prefix(environment: environment),
            servicePaths: SimServices.Paths(environment: environment))
    }

    /// For the life of a parallel test run (#1361): slims the clones xcodebuild makes of `sources`; nil = none to watch.
    /// The caller `start`s it before the child and `stop`s it after (stop removes the deleted clones' launchd folders).
    static func cloneWatch(_ sources: [SimClones.Source], environment: [String: String]) -> SimCloneWatch? {
        guard !sources.isEmpty else { return nil }
        return SimCloneWatch(sources: sources, paths: SimClones.paths(environment: environment)) { line in
            BoundedStderr(wall: 3).write(WaitMessage.simNote(line))
        }
    }

    /// After a run (#1321): each slimmed simulator it booted is asked which of its off services launchd runs anyway
    /// (a file CoreSimulator dropped); one note per such simulator, bounded like a hang's.
    static func checkAfterBoot(_ slimmed: [SimAPI.PreparedServices], environment: [String: String]) {
        guard !slimmed.isEmpty else { return }
        let context = servicesContext(environment)
        for prepared in slimmed where SimServices.deviceState(udid: prepared.udid, paths: context.servicePaths) == .booted {
            guard let labels = SimAPI.notApplied(udid: prepared.udid, off: prepared.off, context: context), !labels.isEmpty else { continue }
            BoundedStderr(wall: 3).write(WaitMessage.simNotSlimmed(privateName: prepared.name, udid: prepared.udid, labels: labels))
        }
    }

    /// As `sim ensure`: no usable registry hit (none, or one per runtime after `OS=` runs).
    private static func resolve(
        _ request: SimDestination.Request, names: [String], prefix: String, label: String, worktree: String, sims: SimRegistry,
        support: SimRuntimeSupport, environment: [String: String]
    ) -> Result<SimCommand.Ensured, SimCommand.EnsureFailure> {
        let wait = seconds("XCSLOT_SIM_ENSURE_WAIT", environment) ?? defaultEnsureWait
        let body = {
            SimCommand.ensureLocked(
                worktree: worktree, sims: sims, xcrun: SimCommand.xcrun(environment),
                timeout: seconds("XCSLOT_SIMCTL_TIMEOUT", environment) ?? defaultSimctlTimeout,
                check: { SimDestination.isDeviceType(request.name, in: $0) ? nil : "'\(request.name)' is not a device type" },
                plan: { catalog, registry throws(SimEnsureError) in
                    try SimEnsure.privatePlan(
                        catalog: catalog, prefix: prefix, label: label, type: request.name, runtime: request.os, registry: registry,
                        worktree: worktree, isDirectory: SimRegistry.mayBeDirectory, support: support)
                })
        }
        // One wait for both locks; `waiting` = the one being taken, for the note.
        let deadline = ContinuousClock.now + .seconds(wait)
        var waiting = names[0]
        func locked<T>(_ name: String, _ work: () throws -> T) throws -> T {
            waiting = name
            let left = max(.zero, ContinuousClock.now.duration(to: deadline))
            return try sims.withEnsureLock(name: name, timeout: left, onWait: {}, work)
        }
        do {
            return try locked(names[0]) { try locked(names[1], body) }
        } catch is SimRegistry.EnsureLockTimeout {
            return .failure(SimCommand.EnsureFailure(message: "gave up after \(wait)s waiting for another 'sim ensure' of \(waiting)"))
        } catch {
            return body()
        }
    }

    /// The registered simulator of `names` with its data folder present, not marked `runtimeMissing`, on the newest
    /// recorded runtime `support` runs (#1065), plain name first. Any usable one without a recorded runtime (older writers) = nil: `simctl`
    /// records it.
    private static func registered(
        _ names: [String], worktree: String, sims: SimRegistry, support: SimRuntimeSupport, environment: [String: String]
    ) -> SimCommand.Ensured? {
        let devices = environment["XCSLOT_SIM_DEVICES_ROOT"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Developer/CoreSimulator/Devices")
        let usable = ((try? sims.entries()) ?? []).filter { entry in
            guard entry.worktree == worktree, entry.runtimeMissing != true, let name = entry.name, names.contains(name) else { return false }
            return FileManager.default.fileExists(atPath: devices.appending(path: "\(entry.udid)/device.plist").path)
        }
        guard !usable.contains(where: { $0.runtime == nil }) else { return nil }
        // As `privatePlan`: the plain name's before the suffixed one's.
        let supported = usable.filter { support.supports(runtimeID: $0.runtime ?? "") }
        let newest = (supported.contains { $0.name == names[0] } ? supported.filter { $0.name == names[0] } : supported)
            .max { SimEnsure.versionKey($0.runtime ?? "") < SimEnsure.versionKey($1.runtime ?? "") }
        return newest.flatMap { entry in entry.name.map { SimCommand.Ensured(udid: entry.udid, name: $0, created: false) } }
    }

    static func seconds(_ variable: String, _ environment: [String: String]) -> Int? {
        environment[variable].flatMap { Int($0) }.flatMap { $0 >= 0 ? $0 : nil }
    }
}
