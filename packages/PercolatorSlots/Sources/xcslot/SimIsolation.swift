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

    static func command(_ command: [String], environment: [String: String]) -> [String] {
        guard let checkout = SimDestination.checkout(environment: environment, isDirectory: SimCommand.directoryExists) else {
            return command
        }
        let requests = SimDestination.requests(command: command)
        guard !requests.isEmpty else { return command }
        let sims = SlotStore(root: SlotStore.defaultRoot(environment: environment)).sims
        let worktree = Paths.canonical(checkout.path)
        var udids: [Int: String] = [:]
        for request in requests {
            switch resolve(request, label: checkout.label, worktree: worktree, sims: sims, environment: environment) {
            case .success(let simulator):
                // Fail open: the use is only bookkeeping.
                try? sims.touch(udid: simulator.udid, name: simulator.name)
                udids[request.index] = simulator.udid
                Console.error(WaitMessage.simRewritten(name: request.name, udid: simulator.udid, privateName: simulator.name))
            case .failure(let failure):
                Console.error(WaitMessage.simSkipped(failure.message))
            }
        }
        return SimDestination.rewritten(command, udids: udids)
    }

    /// Without `OS=`, the checkout's one registered private simulator of the type, its data folder present, needs no
    /// `simctl`; else (none, or one per runtime after `OS=` runs) as `sim ensure`.
    private static func resolve(
        _ request: SimDestination.Request, label: String, worktree: String, sims: SimRegistry, environment: [String: String]
    ) -> Result<SimCommand.Ensured, SimCommand.EnsureFailure> {
        let names = SimDestination.privateNames(label: label, name: request.name, worktree: worktree)
        if request.os == nil, let found = registered(names, worktree: worktree, sims: sims, environment: environment) {
            return .success(found)
        }
        let wait = seconds("XCSLOT_SIM_ENSURE_WAIT", environment) ?? defaultEnsureWait
        let body = {
            SimCommand.ensureLocked(
                worktree: worktree, sims: sims, xcrun: SimCommand.xcrun(environment),
                timeout: seconds("XCSLOT_SIMCTL_TIMEOUT", environment) ?? defaultSimctlTimeout,
                check: { SimDestination.isDeviceType(request.name, in: $0) ? nil : "'\(request.name)' is not a device type" },
                plan: { catalog, registry throws(SimEnsureError) in
                    try SimEnsure.privatePlan(
                        catalog: catalog, label: label, type: request.name, runtime: request.os, registry: registry,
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

    private static func registered(
        _ names: [String], worktree: String, sims: SimRegistry, environment: [String: String]
    ) -> SimCommand.Ensured? {
        let devices = environment["XCSLOT_SIM_DEVICES_ROOT"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Developer/CoreSimulator/Devices")
        let usable = ((try? sims.entries()) ?? []).compactMap { entry -> SimCommand.Ensured? in
            guard entry.worktree == worktree, let name = entry.name, names.contains(name),
                  FileManager.default.fileExists(atPath: devices.appending(path: "\(entry.udid)/device.plist").path) else { return nil }
            return SimCommand.Ensured(udid: entry.udid, name: name, created: false)
        }
        return usable.count == 1 ? usable[0] : nil
    }

    static func seconds(_ variable: String, _ environment: [String: String]) -> Int? {
        environment[variable].flatMap { Int($0) }.flatMap { $0 >= 0 ? $0 : nil }
    }
}
