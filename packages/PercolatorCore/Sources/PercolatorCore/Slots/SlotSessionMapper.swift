import Foundation
import PercolatorProtocol
import Slots

/// Turns the `xcslot` store into the wire `SlotSnapshot`, matching each job's worktree to a session.
enum SlotSessionMapper {
    private struct Root {
        let components: [String]
        let caseInsensitive: Bool
        let session: Session
        /// Tie-break among equally long roots: worktree session, then the project's home session, then oldest.
        let rank: Int
    }

    /// Longest canonical-path prefix (whole components) over the non-archived sessions' workspace roots; case ignored
    /// where the root's volume ignores it. Pools in store order, each running jobs then waiting ones; `position` 1-based
    /// among the pool's waiting jobs; `revision` 0 (the monitor numbers pushes).
    static func map(
        _ snapshot: StoreSnapshot, sessions: [Session], projects: [Project],
        caseInsensitive: (String) -> Bool = { URL(fileURLWithPath: $0).isOnCaseInsensitiveVolume }
    ) -> SlotSnapshot {
        let projectsByID = Dictionary(projects.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let roots: [Root] = sessions.compactMap { session in
            guard session.status != .archived, let project = projectsByID[session.projectID] else { return nil }
            let path = AgentSupervisor.workspace(of: session, in: project).canonicalized.path
            let rank: Int = switch session.workspace {
            case .worktree: 0
            case .root: project.homeSessionID == session.id ? 1 : 2
            }
            return Root(components: components(path), caseInsensitive: caseInsensitive(path), session: session, rank: rank)
        }
        var pools: [SlotPool] = []
        var jobs: [SlotJob] = []
        for pool in snapshot.pools {
            pools.append(SlotPool(name: pool.name, budget: pool.budget, used: pool.used))
            for ticket in pool.running {
                jobs.append(job(ticket, state: .running, position: nil, session: match(ticket.worktree, in: roots)))
            }
            for (index, ticket) in pool.waiting.enumerated() {
                jobs.append(job(ticket, state: .waiting, position: index + 1, session: match(ticket.worktree, in: roots)))
            }
        }
        return SlotSnapshot(revision: 0, pools: pools, jobs: jobs)
    }

    static func jobID(pool: String, seq: UInt64) -> String { "\(pool):\(seq)" }

    /// The canonical workspace roots of the non-archived sessions strictly inside `root` (whole components, case per
    /// `root`'s volume): a root session's priority leaves them out, since their jobs map to those sessions.
    static func nestedRoots(
        under root: String, sessions: [Session], projects: [Project],
        caseInsensitive: (String) -> Bool = { URL(fileURLWithPath: $0).isOnCaseInsensitiveVolume }
    ) -> [String] {
        let projectsByID = Dictionary(projects.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let outer = components(root)
        let ignoresCase = caseInsensitive(root)
        var nested: [String] = []
        for session in sessions where session.status != .archived {
            guard let project = projectsByID[session.projectID] else { continue }
            let path = AgentSupervisor.workspace(of: session, in: project).canonicalized.path
            let inner = components(path)
            guard inner.count > outer.count,
                  zip(outer, inner).allSatisfy({ URL.pathsMatch($0, $1, caseInsensitive: ignoresCase) }),
                  !nested.contains(path) else { continue }
            nested.append(path)
        }
        return nested.sorted()
    }

    private static func job(_ ticket: Ticket, state: SlotJobState, position: Int?, session: SessionID?) -> SlotJob {
        SlotJob(
            id: jobID(pool: ticket.pool, seq: ticket.seq), pool: ticket.pool, weight: ticket.weight, state: state, position: position,
            project: ticket.project, worktree: ticket.worktree, sessionID: session, label: ticket.label, command: ticket.command,
            enqueuedAt: ticket.enqueuedAt, admittedAt: state == .running ? ticket.admittedAt : nil
        )
    }

    private static func components(_ path: String) -> [String] {
        path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
    }

    private static func match(_ worktree: String, in roots: [Root]) -> SessionID? {
        guard worktree.hasPrefix("/") else { return nil }
        let path = components(worktree)
        var best: Root?
        for root in roots where root.components.count <= path.count {
            let prefix = zip(root.components, path).allSatisfy { URL.pathsMatch($0, $1, caseInsensitive: root.caseInsensitive) }
            guard prefix else { continue }
            if let current = best {
                let longer = root.components.count > current.components.count
                let tie = root.components.count == current.components.count
                let better = tie && (root.rank, root.session.createdAt, root.session.id.description)
                    < (current.rank, current.session.createdAt, current.session.id.description)
                if longer || better { best = root }
            } else {
                best = root
            }
        }
        return best?.session.id
    }
}
