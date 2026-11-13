import Foundation

/// Whether a daemon with no person rendezvous (no `--person-service`) enforces the person-only gate (#490, #541).
public enum PersonGateSwitch {
    #if DEBUG
    public static let isDebugBuild = true
    #else
    public static let isDebugBuild = false
    #endif

    /// Release: always (no rendezvous = no local client is the person; paired devices still are), so a same-uid process
    /// running the signed `percolatord` by hand never gets an open gate. DEBUG (tests, `swift run`): only with
    /// `PERCOLATOR_PERSON_GATE=1` (UI tests, #492).
    public static func enforcedWithoutRendezvous(debug: Bool, environment: [String: String]) -> Bool {
        !debug || environment["PERCOLATOR_PERSON_GATE"] == "1"
    }
}

extension Daemon {
    /// For a daemon started without a person rendezvous: turns the gate on per `PersonGateSwitch`. Returns whether it did.
    @discardableResult
    public func enforcePersonGateWithoutRendezvous(
        environment: [String: String] = ProcessInfo.processInfo.environment, debug: Bool = PersonGateSwitch.isDebugBuild
    ) async -> Bool {
        guard PersonGateSwitch.enforcedWithoutRendezvous(debug: debug, environment: environment) else { return false }
        await enforcePersonGate()
        return true
    }
}
