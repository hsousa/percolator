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
    }

    static func rewrite(_ command: [String], environment: [String: String]) -> Rewrite {
        guard let checkout = SimDestination.checkout(environment: environment, isDirectory: SimCommand.directoryExists) else {
            return Rewrite(command: command)
        }
        let requests = SimDestination.requests(command: command)
        guard !requests.isEmpty else { return Rewrite(command: command) }
        let sims = SlotStore(root: SlotStore.defaultRoot(environment: environment)).sims
        let worktree = Paths.canonical(checkout.path)
        let prefix = SimDestination.prefix(environment: environment)
        var udids: [Int: String] = [:]
        var unchecked: [SimCommand.Ensured] = []
        for request in requests {
            let names = SimDestination.privateNames(prefix: prefix, label: checkout.label, name: request.name, worktree: worktree)
            // Without `OS=`, the checkout's one registered private simulator of the type needs no `simctl`.
            let known = request.os == nil ? registered(names, worktree: worktree, sims: sims, environment: environment) : nil
            if let known { unchecked.append(known) }
            let resolved = known.map { .success($0) }
                ?? resolve(request, names: names, prefix: prefix, label: checkout.label, worktree: worktree, sims: sims, environment: environment)
            switch resolved {
            case .success(let simulator):
                // Fail open: the use is only bookkeeping.
                try? sims.touch(udid: simulator.udid, name: simulator.name)
                udids[request.index] = simulator.udid
                Console.error(WaitMessage.simRewritten(name: request.name, udid: simulator.udid, privateName: simulator.name))
            case .failure(let failure):
                Console.error(WaitMessage.simSkipped(failure.message))
            }
        }
        return Rewrite(command: SimDestination.rewritten(command, udids: udids), unchecked: unchecked)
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

    /// As `sim ensure`: no usable registry hit (none, or one per runtime after `OS=` runs).
    private static func resolve(
        _ request: SimDestination.Request, names: [String], prefix: String, label: String, worktree: String, sims: SimRegistry,
        environment: [String: String]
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
                        worktree: worktree, isDirectory: SimRegistry.mayBeDirectory)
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

    /// The one registered simulator of `names` with its data folder present and not marked `runtimeMissing`.
    private static func registered(
        _ names: [String], worktree: String, sims: SimRegistry, environment: [String: String]
    ) -> SimCommand.Ensured? {
        let devices = environment["XCSLOT_SIM_DEVICES_ROOT"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Developer/CoreSimulator/Devices")
        let usable = ((try? sims.entries()) ?? []).compactMap { entry -> SimCommand.Ensured? in
            guard entry.worktree == worktree, entry.runtimeMissing != true, let name = entry.name, names.contains(name),
                  FileManager.default.fileExists(atPath: devices.appending(path: "\(entry.udid)/device.plist").path) else { return nil }
            return SimCommand.Ensured(udid: entry.udid, name: name, created: false)
        }
        return usable.count == 1 ? usable[0] : nil
    }

    static func seconds(_ variable: String, _ environment: [String: String]) -> Int? {
        environment[variable].flatMap { Int($0) }.flatMap { $0 >= 0 ? $0 : nil }
    }
}
