import Foundation
import PercolatorProtocol

extension Daemon {
    /// Turns on the person-only gate (ADR 0005, #490): approvals go to every connection (`publishNotice`) and a paired
    /// device counts as someone to ask. Once on, it stays on. `originTerminal` maps an asking connection to the terminal its
    /// process runs in, for the typing provenance note (#491); nil for every connection until the peer pid is known (#500).
    func enforcePersonGate(
        clock: any Clock<Duration> = ContinuousClock(), originTerminal: @escaping @Sendable (UUID) async -> TerminalID? = { _ in nil }
    ) async {
        let store = manager.store, devices = remote.devices
        let approvals = PersonApprovals(publish: { await store.publishNotice($0) }, clock: clock)
        await persons.enforce(
            approvals: approvals, paired: { await !devices.all().isEmpty }, provenance: terminals.typists.note(origin: originTerminal)
        )
    }
}
