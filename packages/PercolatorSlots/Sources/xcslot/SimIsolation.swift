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
            let name = SimDestination.privateName(label: checkout.label, name: request.name)
            switch resolve(request, name: name, worktree: worktree, sims: sims, environment: environment) {
            case .success(let udid):
                // Fail open: the use is only bookkeeping.
                try? sims.touch(udid: udid, name: name)
                udids[request.index] = udid
                Console.error(WaitMessage.simRewritten(name: request.name, udid: udid, privateName: name))
            case .failure(let failure):
                Console.error(WaitMessage.simSkipped(failure.message))
            }
        }
        return SimDestination.rewritten(command, udids: udids)
    }

    /// Without `OS=`, the one registered simulator of the name, its data folder present, needs no `simctl`; else (none, or
    /// one per runtime after `OS=` runs) as `sim ensure`.
    private static func resolve(
        _ request: SimDestination.Request, name: String, worktree: String, sims: SimRegistry, environment: [String: String]
    ) -> Result<String, SimCommand.EnsureFailure> {
        if request.os == nil, let udid = registered(name, worktree: worktree, sims: sims, environment: environment) {
            return .success(udid)
        }
        let wait = seconds("XCSLOT_SIM_ENSURE_WAIT", environment) ?? defaultEnsureWait
        let body = {
            SimCommand.ensureLocked(
                name: name, type: request.name, runtime: request.os, worktree: worktree, sims: sims,
                xcrun: SimCommand.xcrun(environment),
                timeout: seconds("XCSLOT_SIMCTL_TIMEOUT", environment) ?? defaultSimctlTimeout,
                check: { SimDestination.isDeviceType(request.name, in: $0) ? nil : "'\(request.name)' is not a device type" }
            ).map(\.udid)
        }
        do {
            return try sims.withEnsureLock(name: name, timeout: .seconds(wait), onWait: {}, body)
        } catch is SimRegistry.EnsureLockTimeout {
            return .failure(SimCommand.EnsureFailure(message: "gave up after \(wait)s waiting for another 'sim ensure' of \(name)"))
        } catch {
            return body()
        }
    }

    private static func registered(_ name: String, worktree: String, sims: SimRegistry, environment: [String: String]) -> String? {
        let devices = environment["XCSLOT_SIM_DEVICES_ROOT"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Developer/CoreSimulator/Devices")
        let usable = ((try? sims.entries(inside: worktree)) ?? []).filter {
            $0.name == name && FileManager.default.fileExists(atPath: devices.appending(path: "\($0.udid)/device.plist").path)
        }
        return usable.count == 1 ? usable[0].udid : nil
    }

    private static func seconds(_ variable: String, _ environment: [String: String]) -> Int? {
        environment[variable].flatMap { Int($0) }.flatMap { $0 >= 0 ? $0 : nil }
    }
}
