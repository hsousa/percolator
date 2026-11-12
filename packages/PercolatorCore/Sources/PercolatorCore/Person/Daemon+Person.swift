import Foundation
import PercolatorProtocol

extension Daemon {
    /// Turns on the person-only gate (ADR 0005, #490): approvals go to every connection (`publishNotice`) and a paired
    /// device counts as someone to ask. Once on, it stays on. Each approval names where its asker runs (#500: the peer
    /// pid read at accept, placed among `roots`, by default every session's terminal and agent processes as for ports)
    /// and who last typed into that terminal (#491). The browser's site prompts name an unverified caller the same way
    /// (#547).
    func enforcePersonGate(
        clock: any Clock<Duration> = ContinuousClock(), roots: (@Sendable () async -> [SessionID: [SessionRoot]])? = nil
    ) async {
        let store = manager.store, devices = remote.devices, typists = terminals.typists, server = server
        let roots = roots ?? Self.sessionRoots(agents: agents, terminals: terminals)
        let approvals = PersonApprovals(publish: { await store.publishNotice($0) }, clock: clock)
        let asker: @Sendable (UUID) async -> PersonAsker = { connection in
            let place = await Self.place(of: server.peer(of: connection), roots: roots)
            let session = if let id = place.session { await store.session(id) } else { Session?.none }
            return PersonAsker(origin: PersonOrigin.text(place, session: session), provenance: place.terminal.flatMap(typists.provenance(for:)))
        }
        await persons.enforce(approvals: approvals, paired: { await !devices.all().isEmpty }, asker: asker)
        await browser.setAskerOrigin { await asker($0).origin }
    }

    /// Where the live process `peer` runs. `.unknown` when it is gone or its pid now names another process (checked
    /// after the tree is read too: it may exit meanwhile).
    static func place(of peer: PeerProcess?, roots: @Sendable () async -> [SessionID: [SessionRoot]]) async -> PersonOrigin.Place {
        guard let peer, peer.isCurrent else { return .unknown }
        let roots = await roots()
        let place = PersonOrigin.place(of: peer.pid, tree: .live(), roots: roots, program: PeerProcess.program(of:))
        return peer.isCurrent ? place : .unknown
    }
}
