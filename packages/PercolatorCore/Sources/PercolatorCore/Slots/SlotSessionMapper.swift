import Foundation
import PercolatorProtocol
import Slots

/// Turns the `xcslot` store into the wire `SlotSnapshot`, matching each job's worktree to a session.
enum SlotSessionMapper {
    private struct Root {
        let components: [String]
        let caseInsensitive: Bool
        let session: Session
        /// Tie-break among equally long roots: worktree session, then oldest.
        let rank: Int
    }

    /// Longest canonical-path prefix (whole components) over the non-archived sessions' workspace roots; case ignored
    /// where the root's volume ignores it. A job whose worktree is a checkout of its own (`isCheckoutRoot`: another
    /// clone or linked worktree, e.g. an outside tool's worktree under the project) matches only a session rooted exactly
    /// there, never one around it. Pools in store order, each running jobs then waiting ones; `position` 1-based among
    /// the pool's waiting jobs; `memoryWait` = `StoreSnapshot.Pool.memoryHold` at `now` (#696), `folderWait` = `folderHold`
    /// (#815), else `outsideHold` (#1009); `revision` 0 (the monitor numbers pushes). A VM run's test step (`testStepsOfVMRuns`) is no job of its own
    /// (#963); pool counts keep it.
    static func map(
        _ snapshot: StoreSnapshot, sessions: [Session], projects: [Project], now: Date = Date(),
        caseInsensitive: (String) -> Bool = { URL(fileURLWithPath: $0).isOnCaseInsensitiveVolume },
        isCheckoutRoot: (String) -> Bool = WorkspaceIdentity.isCheckoutRoot
    ) -> SlotSnapshot {
        let roots = roots(sessions: sessions, projects: projects, caseInsensitive: caseInsensitive)
        var pools: [SlotPool] = []
        var jobs: [SlotJob] = []
        let folded = testStepsOfVMRuns(snapshot)
        func isListed(_ ticket: Ticket) -> Bool { !folded.contains(jobID(pool: ticket.pool, seq: ticket.seq)) }
        for pool in snapshot.pools {
            pools.append(SlotPool(name: pool.name, budget: pool.budget, used: pool.used))
            for ticket in pool.running.filter(isListed) {
                let session = match(ticket.worktree, in: roots, isCheckoutRoot: isCheckoutRoot)
                jobs.append(job(ticket, state: .running, position: nil, session: session))
            }
            for (index, ticket) in pool.waiting.filter(isListed).enumerated() {
                let session = match(ticket.worktree, in: roots, isCheckoutRoot: isCheckoutRoot)
                var waiting = job(ticket, state: .waiting, position: index + 1, session: session)
                waiting.memoryWait = pool.memoryHold(ticket, now: now).flatMap { SlotMemoryPressure(rawValue: $0.rawValue) }
                // An outside build (#1009) has no job: `outside:<pid>` matches none, so clients say "another run".
                let holderID = pool.folderHold(ticket, now: now).map { jobID(pool: $0.pool, seq: $0.seq) }
                    ?? pool.outsideHold(ticket).map { "outside:\($0)" }
                waiting.folderWait = holderID.flatMap { id in ticket.buildFolder.map { SlotFolderWait(folder: $0, holderID: id) } }
                jobs.append(waiting)
            }
        }
        return SlotSnapshot(revision: 0, pools: pools, jobs: jobs)
    }

    static func jobID(pool: String, seq: UInt64) -> String { "\(pool):\(seq)" }

    /// Job ids of the `tests` tickets that belong to a running `vm` ticket: a VM run wraps its guest test step in one with
    /// the same worktree, labelled like the seat (`scripts/test-vm.sh`) or `test <label> vm` under a `vm <label>` seat
    /// (`xcslot vm test`, #1044). Each `vm` ticket takes at most one (running before waiting).
    private static func testStepsOfVMRuns(_ snapshot: StoreSnapshot) -> Set<String> {
        func pools(_ name: String) -> [StoreSnapshot.Pool] { snapshot.pools.filter { $0.name == name } }
        var steps = pools(PoolConfig.testsPool).flatMap { $0.running + $0.waiting }
        var folded: Set<String> = []
        for run in pools(PoolConfig.vmPool).flatMap(\.running) {
            let engineStep = run.label.hasPrefix("vm ") ? "test \(run.label.dropFirst(3)) vm" : nil
            guard let index = steps.firstIndex(where: { step in
                step.worktree == run.worktree && (step.label == run.label || step.label == engineStep)
            }) else { continue }
            let step = steps.remove(at: index)
            folded.insert(jobID(pool: step.pool, seq: step.seq))
        }
        return folded
    }

    /// The session each of `worktrees` maps to by `map`'s rules (unmatched ones absent); `slots.timelines` (#706).
    static func sessionIDs(
        for worktrees: Set<String>, sessions: [Session], projects: [Project],
        caseInsensitive: (String) -> Bool = { URL(fileURLWithPath: $0).isOnCaseInsensitiveVolume },
        isCheckoutRoot: (String) -> Bool = WorkspaceIdentity.isCheckoutRoot
    ) -> [String: SessionID] {
        let roots = roots(sessions: sessions, projects: projects, caseInsensitive: caseInsensitive)
        var mapped: [String: SessionID] = [:]
        for worktree in worktrees where !worktree.isEmpty {
            mapped[worktree] = match(worktree, in: roots, isCheckoutRoot: isCheckoutRoot)
        }
        return mapped
    }

    private static func roots(sessions: [Session], projects: [Project], caseInsensitive: (String) -> Bool) -> [Root] {
        let projectsByID = Dictionary(projects.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return sessions.compactMap { session in
            guard session.status != .archived, let project = projectsByID[session.projectID] else { return nil }
            let path = session.workspace(in: project).canonicalized.path
            let rank: Int = switch session.workspace {
            case .worktree: 0
            case .root: 1
            }
            return Root(components: components(path), caseInsensitive: caseInsensitive(path), session: session, rank: rank)
        }
    }

    /// What a root session's priority leaves out, strictly inside `root` (whole components, case per `root`'s volume):
    /// the canonical workspace roots of the non-archived sessions (their jobs map to those sessions) and the `queued`
    /// ticket worktrees that are checkouts of their own (`map` gives them to no enclosing session).
    static func nestedRoots(
        under root: String, sessions: [Session], projects: [Project], queued: [String] = [],
        caseInsensitive: (String) -> Bool = { URL(fileURLWithPath: $0).isOnCaseInsensitiveVolume },
        isCheckoutRoot: (String) -> Bool = WorkspaceIdentity.isCheckoutRoot
    ) -> [String] {
        let projectsByID = Dictionary(projects.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let outer = components(root)
        let ignoresCase = caseInsensitive(root)
        var nested: Set<String> = []
        func strictlyInside(_ path: String) -> Bool {
            let inner = components(path)
            return inner.count > outer.count && zip(outer, inner).allSatisfy { URL.pathsMatch($0, $1, caseInsensitive: ignoresCase) }
        }
        for session in sessions where session.status != .archived {
            guard let project = projectsByID[session.projectID] else { continue }
            let path = session.workspace(in: project).canonicalized.path
            if strictlyInside(path) { nested.insert(path) }
        }
        for path in Set(queued) where path.hasPrefix("/") && !nested.contains(path) && strictlyInside(path) && isCheckoutRoot(path) {
            nested.insert(path)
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

    private static func match(_ worktree: String, in roots: [Root], isCheckoutRoot: (String) -> Bool) -> SessionID? {
        guard worktree.hasPrefix("/") else { return nil }
        let path = components(worktree)
        lazy var ownCheckout = isCheckoutRoot(worktree)
        var best: Root?
        for root in roots where root.components.count <= path.count {
            if root.components.count < path.count, ownCheckout { continue }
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
