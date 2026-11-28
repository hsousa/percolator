import Foundation
import Slots

/// Which of the checkouts' private simulators have expired (#1019, ADR 0027): deleted so a reused worktree's device
/// data doesn't grow for ever. A candidate only: whoever deletes also asks for its lease and the service's holds.
enum SimulatorExpiry {
    /// A private simulator untouched this long is deleted.
    static let retention: TimeInterval = 14 * 86_400

    /// Both homes' `XcslotHome.simPrefix` (`ptr-`, `ptr-dev-`) and the names imported from before ADR 0030.
    private static let privatePrefix = "ptr-"

    /// What `simctl list` says of a device.
    struct Listed: Sendable, Equatable {
        var state: String
        /// Its device folder (`…/Devices/<udid>`).
        var directory: URL?
    }

    /// Private = named by `SimDestination.privateName`: `sim ensure` also names a project script's simulators, whose
    /// lifecycle is theirs (and `sim register` and older writers name nothing).
    static func isPrivate(_ entry: SimRegistry.Entry) -> Bool {
        entry.name?.hasPrefix(privatePrefix) == true
    }

    static func untouched(_ entry: SimRegistry.Entry, now: Date) -> TimeInterval {
        now.timeIntervalSince(entry.lastUsed ?? entry.registeredAt)
    }

    /// `listing` = the whole device list. Shut down (or not listed: deleted behind the registry's back) and untouched
    /// past `retention`.
    static func isExpired(_ entry: SimRegistry.Entry, listing: [String: Listed], now: Date) -> Bool {
        guard isPrivate(entry) else { return false }
        let listed = listing[entry.udid]
        if let listed, listed.state != "Shutdown" { return false }
        return untouched(entry, now: now) > retention
    }
}
