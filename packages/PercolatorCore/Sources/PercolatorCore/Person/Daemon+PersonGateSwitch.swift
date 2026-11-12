import Foundation

#if DEBUG
extension Daemon {
    /// DEBUG daemons only (#492): `PERCOLATOR_PERSON_GATE=1` turns the person-only gate on without a rendezvous, so a
    /// UI-test daemon raises `person.approval`: no local client is the person there, a paired device (the app as a remote
    /// host) is. Release daemons never read it. Returns whether it turned the gate on.
    @discardableResult
    public func enforcePersonGateIfRequested(environment: [String: String] = ProcessInfo.processInfo.environment) async -> Bool {
        guard environment["PERCOLATOR_PERSON_GATE"] == "1" else { return false }
        await enforcePersonGate()
        return true
    }
}
#endif
