import Foundation
import PercolatorProtocol

extension SlotJob {
    /// The session that names the job to people: its own, else the one the merge queue is landing (#1609).
    public var namingSessionID: SessionID? { sessionID ?? mergeQueue?.sessionID }

    /// `project/<last path component of the worktree>`; the project alone when the worktree path has no component, `project
    /// merge queue` for one of the merge queue's.
    public var displayName: String {
        if mergeQueue != nil { return "\(project) merge queue" }
        return hasFolder ? "\(project)/\(folderName)" : project
    }

    /// The worktree's last path component; the project when the path has none (`/`, empty).
    public var folderName: String { hasFolder ? (worktree as NSString).lastPathComponent : project }

    private var hasFolder: Bool {
        let name = (worktree as NSString).lastPathComponent
        return !name.isEmpty && name != "/"
    }

    /// What the job runs for people: the label, else the command.
    public var lane: String { label.isEmpty ? command : label }

    /// `lane`, shortened for a chip.
    public var shortLabel: String {
        lane.count > 40 ? String(lane.prefix(39)) + "…" : lane
    }
}

/// One session's place in the queue, for its row and tab chips.
public struct SlotStatus: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        case running(since: Date)
        /// `behind`: the pool's first running holder (by `admittedAt`), nil when nothing runs; for a `folderWait` job the
        /// folder's holder (running or waiting ahead), nil when not listed (#815). Ages are formatted at render.
        case waiting(position: Int, behind: SlotJob?)
    }

    public var job: SlotJob
    public var phase: Phase

    public init(job: SlotJob, phase: Phase) {
        self.job = job
        self.phase = phase
    }

    /// `session`'s status in `snapshot`: a running job over a waiting one, then the lowest position. nil when it has none.
    public static func of(_ session: SessionID, in snapshot: SlotSnapshot) -> SlotStatus? {
        pick(snapshot.jobs.filter { $0.sessionID == session }, in: snapshot)
    }

    /// What the transcript shows (#1113, #1140): each of `session`'s jobs, in `of`'s order (running by admission, then
    /// waiting by position), without the jobs outside every agent (`SlotJob.outsideAgents`, a terminal's), which no call
    /// shows. Such a job may still be the holder an agent's job waits behind. Empty when it has none.
    public static func ofAgentJobs(_ session: SessionID, in snapshot: SlotSnapshot) -> [SlotStatus] {
        ordered(snapshot.jobs.filter { $0.sessionID == session && $0.outsideAgents != true })
            .map { status(of: $0, in: snapshot) }
    }

    private static func pick(_ mine: [SlotJob], in snapshot: SlotSnapshot) -> SlotStatus? {
        ordered(mine).first.map { status(of: $0, in: snapshot) }
    }

    /// Running jobs first, earliest admitted first; then the rest by position. Ties by enqueue time, then id: never the
    /// snapshot's order.
    private static func ordered(_ jobs: [SlotJob]) -> [SlotJob] {
        func tie(_ a: SlotJob, _ b: SlotJob) -> Bool { (a.enqueuedAt, a.id) < (b.enqueuedAt, b.id) }
        let running = jobs.filter { $0.state == .running }.sorted {
            let (a, b) = ($0.admittedAt ?? $0.enqueuedAt, $1.admittedAt ?? $1.enqueuedAt)
            return a == b ? tie($0, $1) : a < b
        }
        let waiting = jobs.filter { $0.state != .running }.sorted {
            let (a, b) = ($0.position ?? .max, $1.position ?? .max)
            return a == b ? tie($0, $1) : a < b
        }
        return running + waiting
    }

    /// `job`'s own status: running since its admission, or waiting behind what holds it.
    private static func status(of job: SlotJob, in snapshot: SlotSnapshot) -> SlotStatus {
        if job.state == .running { return SlotStatus(job: job, phase: .running(since: job.admittedAt ?? job.enqueuedAt)) }
        let waiting = job
        // Held by its build folder (#815): the job holding it, when the snapshot still lists it.
        if let folder = waiting.folderWait {
            let holder = snapshot.jobs.first { $0.id == folder.holderID }
            return SlotStatus(job: waiting, phase: .waiting(position: waiting.position ?? 1, behind: holder))
        }
        let holder = snapshot.jobs
            .filter { $0.pool == waiting.pool && $0.state == .running }
            .min { ($0.admittedAt ?? $0.enqueuedAt) < ($1.admittedAt ?? $1.enqueuedAt) }
        return SlotStatus(job: waiting, phase: .waiting(position: waiting.position ?? 1, behind: holder))
    }

    /// `Queued · 2nd, behind snout/snt-2 (test --ui, 6m)`, `Running build · 3m`, or for a job only the memory gate holds
    /// (#696) `Waiting for memory (pressure warn) while snout/snt-2 runs (test --ui, 6m)`, for one its build folder holds
    /// (#815) `Waiting for its build folder while snout/snt-2 runs (build, 6m)` (`, next for snout/snt-2 (build)` when the
    /// holder waits ahead of it).
    public func chipText(now: Date) -> String {
        switch phase {
        case .running(let since):
            return "Running \(job.shortLabel) · \(Self.age(now.timeIntervalSince(since)))"
        case .waiting(_, let behind) where job.folderWait != nil:
            let waiting = "Waiting for its build folder"
            guard let behind else { return waiting }
            guard behind.state == .running else { return "\(waiting), next for \(behind.displayName) (\(behind.shortLabel))" }
            let age = Self.age(now.timeIntervalSince(behind.admittedAt ?? behind.enqueuedAt))
            return "\(waiting) while \(behind.displayName) runs (\(behind.shortLabel), \(age))"
        case .waiting(let position, let behind):
            let waiting = job.memoryWait.map { "Waiting for memory (pressure \($0.rawValue))" }
            guard let behind else { return waiting ?? "Queued · \(Self.ordinal(position))" }
            let detail = "(\(behind.shortLabel), \(Self.age(now.timeIntervalSince(behind.admittedAt ?? behind.enqueuedAt))))"
            if let waiting { return "\(waiting) while \(behind.displayName) runs \(detail)" }
            return "Queued · \(Self.ordinal(position)), behind \(behind.displayName) \(detail)"
        }
    }

    /// `Queued · 2nd`, `Running · 3m`, `Waiting for memory` or `Waiting for build folder`: what a narrow chip shows (the
    /// full `chipText` goes in its help).
    public func compactText(now: Date) -> String {
        switch phase {
        case .running(let since): "Running · \(Self.age(now.timeIntervalSince(since)))"
        case .waiting where job.folderWait != nil: "Waiting for build folder"
        case .waiting(let position, _): job.memoryWait == nil ? "Queued · \(Self.ordinal(position))" : "Waiting for memory"
        }
    }

    /// Not admitted yet.
    public var isWaiting: Bool { if case .waiting = phase { true } else { false } }

    /// What a running call's own status reads while its job waits (#1100): `Queued · 1st`, `Waiting for memory`,
    /// `Waiting for folder`; nil while the job runs (the call keeps its own `Running… 6m`).
    public var callStatusText: String? {
        switch phase {
        case .running: nil
        case .waiting where job.folderWait != nil: "Waiting for folder"
        case .waiting(let position, _): job.memoryWait == nil ? "Queued · \(Self.ordinal(position))" : "Waiting for memory"
        }
    }

    /// The job line under the running call (#1100), never shortened (it wraps): running `swift test X · 4m` (the job's
    /// age); waiting, the whole reason then how long it has waited: `<lane>, behind wt/x (test --ui, running 2m) in
    /// <pool> · 1m`, `<lane>, 2nd in <pool> · 1m`, `<lane>, held at memory pressure warn while wt/x runs (build, 6m) · 1m`,
    /// `<lane>, its build folder is held by wt/x (build, running 6m) · 1m` (`goes to wt/x (build) first` when the holder
    /// waits ahead, `held by a build outside the queue` for an `outside:` holder).
    public func jobLineText(now: Date) -> String {
        switch phase {
        case .running(let since):
            return "\(job.lane) · \(Self.age(now.timeIntervalSince(since)))"
        case .waiting(let position, let behind):
            let waited = " · \(Self.age(now.timeIntervalSince(job.enqueuedAt)))"
            func held(_ holder: SlotJob) -> String { Self.age(now.timeIntervalSince(holder.admittedAt ?? holder.enqueuedAt)) }
            if let folder = job.folderWait {
                guard let behind else {
                    let outside = folder.holderID.hasPrefix("outside:")
                    return "\(job.lane), its build folder is held\(outside ? " by a build outside the queue" : "")" + waited
                }
                guard behind.state == .running else {
                    return "\(job.lane), its build folder goes to \(behind.displayName) (\(behind.shortLabel)) first" + waited
                }
                return "\(job.lane), its build folder is held by \(behind.displayName) (\(behind.shortLabel), running \(held(behind)))"
                    + waited
            }
            if let pressure = job.memoryWait {
                let reason = "\(job.lane), held at memory pressure \(pressure.rawValue)"
                guard let behind else { return reason + waited }
                return "\(reason) while \(behind.displayName) runs (\(behind.shortLabel), \(held(behind)))" + waited
            }
            guard let behind else { return "\(job.lane), \(Self.ordinal(position)) in \(job.pool)" + waited }
            return "\(job.lane), behind \(behind.displayName) (\(behind.shortLabel), running \(held(behind))) in \(job.pool)" + waited
        }
    }

    public static func ordinal(_ n: Int) -> String {
        let suffix = switch (n % 100, n % 10) {
        case (11 ... 13, _): "th"
        case (_, 1): "st"
        case (_, 2): "nd"
        case (_, 3): "rd"
        default: "th"
        }
        return "\(n)\(suffix)"
    }

    /// `<1m`, `6m`, `1h05m`.
    public static func age(_ interval: TimeInterval) -> String {
        let minutes = Int(max(0, interval) / 60)
        if minutes < 1 { return "<1m" }
        if minutes < 60 { return "\(minutes)m" }
        return "\(minutes / 60)h" + String(format: "%02dm", minutes % 60)
    }
}
