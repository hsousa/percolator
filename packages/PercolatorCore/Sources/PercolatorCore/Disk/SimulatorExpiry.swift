import Foundation

/// The daemon's private-simulator policy (#1019, ADR 0027): xcslot judges expiry (`sim list`/`sim expire --prefix`,
/// 14 days, #1060); the daemon only names the prefix and adds its own in-use checks.
enum SimulatorExpiry {
    /// Both homes' `XcslotHome.simPrefix` (`ptr-`, `ptr-dev-`) and the names imported from before ADR 0030.
    static let privatePrefix = "ptr-"

    /// Private = named by xcslot from `XCSLOT_SIM_PREFIX`: `sim ensure` also names a project script's simulators, whose
    /// lifecycle is theirs (and `sim register` and older writers name nothing).
    static func isPrivate(_ name: String?) -> Bool {
        name?.hasPrefix(privatePrefix) == true
    }
}
