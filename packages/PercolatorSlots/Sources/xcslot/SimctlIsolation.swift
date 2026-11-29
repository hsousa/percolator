import Foundation
import Slots

/// `xcrun simctl … booted` rewritten to the checkout's booted private simulator (#1020, ADR 0027). Fails open with one
/// note. Lists with the real `xcrun`, never the shim (`XCSLOT_XCRUN`, `XCSLOT_SIMCTL_TIMEOUT`: test hooks).
enum SimctlIsolation {
    static func command(_ command: [String], environment: [String: String]) -> [String] {
        guard let index = SimctlBooted.deviceIndex(command: command), let checkout = SimDestination.checkout(
            environment: environment, isDirectory: SimCommand.directoryExists, gitCheckout: SimCommand.gitCheckout()
        ) else { return command }
        let sims = SlotStore(root: SlotStore.defaultRoot(environment: environment)).sims
        let entries = (try? sims.entries(inside: Paths.canonical(checkout.path))) ?? []
        var booted: [SimRegistry.Entry] = []
        // No private simulator, no `simctl`.
        if entries.contains(where: { $0.name != nil }) {
            let timeout = SimIsolation.seconds("XCSLOT_SIMCTL_TIMEOUT", environment) ?? SimIsolation.defaultSimctlTimeout
            let listed = SimCommand.run(SimCommand.xcrun(environment), ["simctl", "list", "devices", "-j"], timeout: timeout)
            guard listed.status == 0, let catalog = try? SimCatalog.parse(listed.stdout) else {
                Console.error(WaitMessage.simSkipped("xcrun simctl list failed (\(listed.failureDetail))"))
                return command
            }
            booted = SimctlBooted.booted(entries: entries, catalog: catalog)
        }
        guard booted.count == 1, let entry = booted.first, let name = entry.name else {
            Console.error(WaitMessage.simSkipped(SimctlBooted.skipReason(booted: booted.count)))
            return command
        }
        // A use postpones the idle delete. Fail open: only bookkeeping.
        try? sims.touch(udid: entry.udid, name: name)
        Console.error(WaitMessage.bootedRewritten(udid: entry.udid, name: name))
        var command = command
        command[index] = entry.udid
        return command
    }
}
