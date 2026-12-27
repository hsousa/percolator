import Foundation
import PercolatorProtocol
import SlotsClient

/// Turns `xcslot`'s status (`watch --json`) into the wire `SlotSnapshot`, matching each job's worktree to a session.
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
    /// there, never one around it. Pools in xcslot's order, each running jobs then waiting ones (xcslot's admission
    /// order); `position` 1-based among the pool's listed waiting jobs; `memoryWait`/`folderWait` = xcslot's `hold`
    /// (`memory`; `folder` -> the holder's job id, `outside` -> `outside:<pid>`; other kinds: none), never a client
    /// guess; `revision` 0 (the monitor numbers pushes). A VM run's test step (`testStepsOfVMRuns`) is no job of its own
    /// (#963); pool counts keep it. `toolUseIDs` (`SlotCallMatcher`, by job id) names each job's tool call (#1101);
    /// `outsideAgents` the jobs no agent runs (#1110); `mergeQueue` marks the jobs of the merge queue's worktrees, by
    /// path (`mergeQueueCheck`, #1609): such a job has no session.
    static func map(
        _ status: SlotsStatus, sessions: [Session], projects: [Project], toolUseIDs: [String: String] = [:],
        outsideAgents: Set<String> = [], mergeQueue: (String) -> SlotMergeQueueCheck? = { _ in nil },
        caseInsensitive: (String) -> Bool = { URL(fileURLWithPath: $0).isOnCaseInsensitiveVolume },
        isCheckoutRoot: (String) -> Bool = WorkspaceIdentity.isCheckoutRoot
    ) -> SlotSnapshot {
        let roots = roots(sessions: sessions, projects: projects, caseInsensitive: caseInsensitive)
        var pools: [SlotPool] = []
        var jobs: [SlotJob] = []
        let folded = testStepsOfVMRuns(status)
        func isListed(_ job: SlotsStatus.Job) -> Bool { !folded.contains(jobID(pool: job.pool, seq: job.seq)) }
        for pool in status.pools {
            pools.append(SlotPool(
                name: pool.name, budget: pool.budget, used: pool.used, coresPerBuild: pool.coresPerBuild, cores: pool.cores))
            for running in pool.running.filter(isListed) {
                let session = match(running.worktree, in: roots, isCheckoutRoot: isCheckoutRoot)
                var job = job(running, state: .running, position: nil, session: session)
                job.toolUseID = toolUseIDs[job.id]
                job.outsideAgents = outsideAgents.contains(job.id) ? true : nil
                job.mergeQueue = session == nil ? mergeQueue(running.worktree) : nil
                jobs.append(job)
            }
            for (index, queued) in pool.waiting.filter(isListed).enumerated() {
                let session = match(queued.worktree, in: roots, isCheckoutRoot: isCheckoutRoot)
                var waiting = job(queued, state: .waiting, position: index + 1, session: session)
                (waiting.memoryWait, waiting.folderWait) = waits(queued.hold, pool: pool.name)
                waiting.toolUseID = toolUseIDs[waiting.id]
                waiting.outsideAgents = outsideAgents.contains(waiting.id) ? true : nil
                waiting.mergeQueue = session == nil ? mergeQueue(queued.worktree) : nil
                jobs.append(waiting)
            }
        }
        return SlotSnapshot(revision: 0, pools: pools, jobs: jobs)
    }

    /// The mark of a job in `worktree`, nil outside the merge queues' worktrees (under `root`). Its session is the one being
    /// landed now, none for a check of the target branch alone. Blocking.
    static func mergeQueueCheck(_ worktree: String, queues: [ProjectMergeQueue], root: URL) -> SlotMergeQueueCheck? {
        guard let queue = queues.first(where: { MergeQueue.isCheckout(worktree, in: root, of: $0.projectID) }) else { return nil }
        let landing = queue.entries.first { [.rebasing, .verifying, .pushing].contains($0.state) }
        return SlotMergeQueueCheck(projectID: queue.projectID, sessionID: landing?.sessionID)
    }

    /// The mark of a run, over or not, that began at `date` (never its `enqueuedAt`, which a retry inherits from an abandoned
    /// wait, maybe another session's): the landing under way then, the one that began last when a paused one encloses it.
    /// Blocking.
    static func mergeQueueCheck(
        _ worktree: String, startedAt date: Date?, landings: [MergeQueueLandingSpan], queues: [ProjectMergeQueue], root: URL
    ) -> SlotMergeQueueCheck? {
        guard let queue = queues.first(where: { MergeQueue.isCheckout(worktree, in: root, of: $0.projectID) }) else { return nil }
        let landing = date.flatMap { date in
            landings.filter { $0.projectID == queue.projectID && $0.start <= date && date <= $0.end ?? .distantFuture }
                .max { $0.start < $1.start }
        }
        return SlotMergeQueueCheck(projectID: queue.projectID, sessionID: landing?.sessionID)
    }

    /// The wire waits for xcslot's `hold`. An outside build (#1009) has no job: `outside:<pid>` matches none, so clients
    /// say "another run".
    private static func waits(_ hold: SlotsStatus.Hold?, pool: String) -> (SlotMemoryPressure?, SlotFolderWait?) {
        guard let hold else { return (nil, nil) }
        switch hold.kind {
        // A newer level is still a memory wait.
        case SlotsStatus.Hold.memoryKind: return (hold.level.map { SlotMemoryPressure(rawValue: $0) ?? .warn }, nil)
        case SlotsStatus.Hold.folderKind:
            guard let folder = hold.folder, let holder = hold.holder else { return (nil, nil) }
            return (nil, SlotFolderWait(folder: folder, holderID: jobID(pool: pool, seq: holder)))
        case SlotsStatus.Hold.outsideKind:
            guard let folder = hold.folder, let pid = hold.pid else { return (nil, nil) }
            return (nil, SlotFolderWait(folder: folder, holderID: "outside:\(pid)"))
        default: return (nil, nil)
        }
    }

    static func jobID(pool: String, seq: UInt64) -> String { "\(pool):\(seq)" }

    /// Job ids of the `vm-tests` jobs (`tests` from an older `xcslot`, #1562) that belong to a running `vm` job: a VM run wraps its guest test step in one with
    /// the same worktree, labelled like the seat (`scripts/test-vm.sh`) or `test <label> vm` under a `vm <label>` seat
    /// (`xcslot vm test`, #1044). Each `vm` job takes at most one (running before waiting).
    private static func testStepsOfVMRuns(_ status: SlotsStatus) -> Set<String> {
        func pools(_ name: String) -> [SlotsStatus.Pool] { status.pools.filter { $0.name == name } }
        var steps = (pools(SlotsPools.vmTests) + pools(SlotsPools.tests)).flatMap { $0.running + $0.waiting }
        var folded: Set<String> = []
        for run in pools(SlotsPools.vm).flatMap(\.running) {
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
            // A workspace (ADR 0067) shows no row: another root session's job is never credited to it.
            case .root: session.id == project.workspaceSessionID ? 2 : 1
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

    private static func job(_ job: SlotsStatus.Job, state: SlotJobState, position: Int?, session: SessionID?) -> SlotJob {
        SlotJob(
            id: jobID(pool: job.pool, seq: job.seq), pool: job.pool, weight: job.weight, state: state, position: position,
            project: job.project, worktree: job.worktree, sessionID: session, label: job.label, command: job.command,
            enqueuedAt: job.enqueuedAt, admittedAt: state == .running ? job.admittedAt : nil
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
