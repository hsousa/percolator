import Foundation
import PercolatorClient
import PercolatorProtocol

/// What a session's queue chip says (sidebar row, project header). Pure. The chip shows the compact text; the full
/// `chipText` (who it waits behind) is its help and accessibility label. Quiet: only "waiting on you" is loud.
public struct SlotChipPresentation: Equatable, Sendable {
    /// `Queued · 2nd`, `Running · 3m`.
    public let text: String
    /// `Queued · 2nd, behind snout/snt-2 (test --ui, 6m)`, `Running build · 3m`.
    public let label: String
    public let isRunning: Bool
    public let symbol: String

    public init(status: SlotStatus, now: Date) {
        text = status.compactText(now: now)
        label = status.chipText(now: now)
        if case .running = status.phase {
            isRunning = true
            symbol = "hammer"
        } else {
            isRunning = false
            symbol = Self.waitSymbol(status.job) ?? "hourglass"
        }
    }

    /// A job only the memory gate holds (#696): chip and queue row.
    static let memorySymbol = "memorychip"
    /// A job its build folder holds (#815).
    static let folderSymbol = "folder.badge.gearshape"

    /// The glyph of a waiting job's reason (folder, memory); nil for a plain budget wait.
    static func waitSymbol(_ job: SlotJob) -> String? { SlotWaitReason(job: job, holder: nil)?.symbol }
}

/// Why a waiting job waits besides its place in line, for its popover and window (read from the live queue snapshot).
public enum SlotWaitReason: Hashable, Sendable {
    /// It fits, but the memory gate holds it (#696).
    case memory(SlotMemoryPressure)
    /// Its build folder is held (#815); `holder` = `project/worktree (lane)` of the holding job, nil when not listed;
    /// `running`: the holder runs (else it waits ahead and gets in first).
    case folder(holder: String?, running: Bool)

    /// `job`'s reason (folder over memory: the daemon never sets both); `holder` = the folder's holding job, if listed.
    /// nil when it runs or waits only for budget.
    public init?(job: SlotJob, holder: SlotJob?) {
        guard job.state == .waiting else { return nil }
        if job.folderWait != nil {
            self = .folder(holder: holder.map { "\($0.displayName) (\($0.shortLabel))" }, running: holder?.state == .running)
        } else if let level = job.memoryWait {
            self = .memory(level)
        } else {
            return nil
        }
    }

    /// The reason of `jobID` in `snapshot`; nil when it runs, is gone, or waits only for budget.
    public static func of(jobID: String, in snapshot: SlotSnapshot) -> SlotWaitReason? {
        guard let job = snapshot.jobs.first(where: { $0.id == jobID }) else { return nil }
        let holder = job.folderWait.flatMap { folder in snapshot.jobs.first { $0.id == folder.holderID } }
        return SlotWaitReason(job: job, holder: holder)
    }

    /// The reason's glyph: chip, queue row, job window status and notice.
    public var symbol: String {
        switch self {
        case .memory: SlotChipPresentation.memorySymbol
        case .folder: SlotChipPresentation.folderSymbol
        }
    }
}

/// The queue's counts: the toolbar button's and the menu bar helper's line. Pure.
public struct SlotQueueSummary: Equatable, Sendable {
    public let running: Int
    public let waiting: Int

    public init(snapshot: SlotSnapshot) {
        running = snapshot.jobs.count { $0.state == .running }
        waiting = snapshot.jobs.count { $0.state == .waiting }
    }

    public var isEmpty: Bool { running == 0 && waiting == 0 }

    /// The iOS queue button's badge (#708): every job in the queue; 0 shows none.
    public var badgeCount: Int { running + waiting }

    /// `2 running · 3 waiting`; nil while nothing is queued.
    public var line: String? {
        isEmpty ? nil : String(localized: "\(running) running · \(waiting) waiting", bundle: #bundle)
    }
}

/// One row of a queue list (#746): a job in the daemon's snapshot, or one that just finished and lingers
/// (`SlotQueueLinger`) with how it ended.
public struct SlotQueueEntry: Equatable, Sendable, Identifiable {
    public enum Finish: Equatable, Sendable {
        /// Its exit isn't known yet (or couldn't be read).
        case pending
        /// The run's exit status; nil: it ended without one (yielded, unqueued, writer gone).
        case exit(Int32?)
    }

    public let job: SlotJob
    /// nil while the job is in the snapshot.
    public let finish: Finish?
    /// When this client saw it leave the snapshot.
    public let finishedAt: Date?

    public var id: String { job.id }

    public init(job: SlotJob, finish: Finish? = nil, finishedAt: Date? = nil) {
        self.job = job
        self.finish = finish
        self.finishedAt = finishedAt
    }

    /// The snapshot's jobs as rows, nothing lingering (the menu bar helper).
    public static func live(_ jobs: [SlotJob]) -> [SlotQueueEntry] { jobs.map { SlotQueueEntry(job: $0) } }
}

/// One job's row in the queue list (#746). Line 1: the session's name with the age trailing; line 2: the lane
/// (`SlotLaneText`). Project, pool and weight are only spoken (the row draws the project's tile). Pure.
public struct SlotJobPresentation: Equatable, Sendable, Identifiable {
    public enum State: Equatable, Sendable {
        case running, waiting, succeeded
        case failed(Int32)
        /// Finished, how unknown (no exit status, or not read yet).
        case ended

        /// The state glyph; nil for running (the session spinner, muted).
        public var symbol: String? {
            switch self {
            case .running: nil
            case .waiting: "circle.dotted"
            case .succeeded: "checkmark.circle"
            case .failed: "xmark.circle"
            case .ended: "circle"
            }
        }

        /// Drawn in the error colour; every other state is muted.
        public var isFailure: Bool { if case .failed = self { true } else { false } }
    }

    public let id: String
    /// The session's name; without one (a CLI run in a checkout, a session this client doesn't know) the worktree's
    /// folder name, else the project. The merge queue's: the name of the session being landed, else "Merge queue" (#1609).
    public let title: String
    /// `11m`: running since admission, waiting since enqueue, finished: how long it ran (frozen).
    public let elapsed: String
    /// The label (else the command) with the project's package prefix stripped (`test Core (scoped)`); after `Merge queue ·`
    /// when the title is the session being landed.
    public let lane: String
    public let state: State
    /// The row's glyph: `State.symbol`, a memory chip for a job only the memory gate holds (#696).
    public let symbol: String?
    /// Run next applies to a waiting job whose worktree maps to a session.
    public let canRunNext: Bool
    /// `<title>, <project>, <full lane>, <pool>[, ×N], <state and age>`.
    public let accessibilityLabel: String

    /// A job in the snapshot.
    public init(job: SlotJob, sessionName: String?, now: Date) {
        self.init(entry: SlotQueueEntry(job: job), sessionName: sessionName, now: now)
    }

    /// `sessionName`: the name of the job's `namingSessionID`, nil when there is none or it is unknown.
    public init(entry: SlotQueueEntry, sessionName: String?, now: Date) {
        let job = entry.job
        id = job.id
        title = Self.title(job, sessionName: sessionName)
        let mark = job.mergeQueue != nil && title != Self.mergeQueueTitle ? Self.mergeQueueTitle : nil
        let fullLane = job.lane
        lane = [mark, SlotLaneText.short(fullLane, project: job.project)].compactMap(\.self).joined(separator: " · ")
        canRunNext = entry.finish == nil && job.state == .waiting && job.sessionID != nil
        let admitted = job.admittedAt ?? job.enqueuedAt
        let phrase: String
        if let finish = entry.finish {
            elapsed = SlotStatus.age((entry.finishedAt ?? now).timeIntervalSince(admitted))
            switch finish {
            case .exit(0?):
                state = .succeeded
                phrase = String(localized: "succeeded, ran \(elapsed)", bundle: #bundle)
            case .exit(let code?):
                state = .failed(code)
                phrase = String(localized: "failed with exit \(code), ran \(elapsed)", bundle: #bundle)
            case .exit(nil), .pending:
                state = .ended
                phrase = String(localized: "finished, ran \(elapsed)", bundle: #bundle)
            }
        } else if job.state == .running {
            state = .running
            elapsed = SlotStatus.age(now.timeIntervalSince(admitted))
            phrase = String(localized: "running \(elapsed)", bundle: #bundle)
        } else {
            state = .waiting
            elapsed = SlotStatus.age(now.timeIntervalSince(job.enqueuedAt))
            phrase = switch (job.folderWait, job.memoryWait) {
            case (_?, _): String(localized: "waiting \(elapsed) for its build folder", bundle: #bundle)
            case (nil, .warn?): String(localized: "waiting \(elapsed) for memory (pressure warn)", bundle: #bundle)
            case (nil, .critical?): String(localized: "waiting \(elapsed) for memory (pressure critical)", bundle: #bundle)
            case (nil, nil): String(localized: "waiting \(elapsed)", bundle: #bundle)
            }
        }
        symbol = state == .waiting ? SlotChipPresentation.waitSymbol(job) ?? state.symbol : state.symbol
        let multiplier = job.weight > 1 ? "×\(job.weight)" : nil
        accessibilityLabel = [title, mark, job.project, fullLane, SlotPoolPresentation.displayName(forPool: job.pool), multiplier, phrase]
            .compactMap(\.self).filter { !$0.isEmpty }.joined(separator: ", ")
    }

    /// Where a run ran, for its details and Recent runs: `project · worktree folder`, or `project · Merge queue · session being
    /// landed` (#1609).
    static func place(project: String, worktree: String, mergeQueue: SlotMergeQueueCheck?, sessionName: String?) -> [String] {
        let folder = mergeQueue == nil ? [(worktree as NSString).lastPathComponent] : [mergeQueueTitle, sessionName ?? ""]
        return ([project] + folder).filter { !$0.isEmpty }
    }

    private static var mergeQueueTitle: String { String(localized: "Merge queue", bundle: #bundle) }

    /// What names a job to people (its row, the stop confirmation): the session's name, else the folder's (the merge queue's
    /// worktree has none worth showing). `sessionName` as `init`'s.
    public static func title(_ job: SlotJob, sessionName: String?) -> String {
        let name = sessionName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard name.isEmpty else { return name }
        return job.mergeQueue == nil ? job.folderName : mergeQueueTitle
    }
}

/// A lane shortened so its distinguishing part survives a narrow row (#746). Pure.
public enum SlotLaneText {
    /// `lane` with each word that starts with `project`'s name followed by an uppercase letter cut to the rest
    /// (`percolator`: `test PercolatorCore (scoped)` -> `test Core (scoped)`); case ignored, spacing kept.
    public static func short(_ lane: String, project: String) -> String {
        guard !project.isEmpty else { return lane }
        let prefix = project.lowercased()
        return lane.split(separator: " ", omittingEmptySubsequences: false).map { word -> Substring in
            guard word.count > project.count, word.prefix(project.count).lowercased() == prefix else { return word }
            let rest = word.dropFirst(project.count)
            return rest.first?.isUppercase == true ? rest : word
        }
        .joined(separator: " ")
    }
}

/// A pool's budget meter. Pure.
public struct SlotPoolPresentation: Equatable, Sendable, Identifiable {
    public let title: String
    /// The pool's name for people (`title` stays the raw name for ids).
    public var displayTitle: String { Self.displayName(forPool: title) }
    /// `3 of 4`.
    public let text: String
    /// Used over budget, 0...1.
    public let fraction: Double

    public var id: String { title }
    /// The meter as one spoken phrase: "Xcode, 1 of 2".
    public var accessibilityLabel: String { "\(displayTitle), \(text)" }

    public init(pool: SlotPool) {
        title = pool.name
        text = String(localized: "\(pool.shownUsed) of \(pool.budget)", bundle: #bundle)
        fraction = pool.budget > 0 ? min(1, max(0, Double(pool.shownUsed) / Double(pool.budget))) : 0
    }
}

extension SlotPoolPresentation {
    /// The meters a queue shows: only pools that gate admission (`SlotPool.gatesAdmission`, #746), in the daemon's
    /// order. Jobs of other pools still list.
    public static func metered(_ pools: [SlotPool]) -> [SlotPoolPresentation] {
        pools.filter(\.gatesAdmission).map(SlotPoolPresentation.init)
    }

    /// A pool's name for people: `xcode` is "Xcode", `vm` "VMs", `vm-tests` "VM tests", any other name has its first letter capitalized.
    public static func displayName(forPool name: String) -> String {
        switch name {
        case "xcode": "Xcode"
        case "vm": String(localized: "VMs", bundle: #bundle)
        case "vm-tests": String(localized: "VM tests", bundle: #bundle)
        default: name.prefix(1).uppercased() + name.dropFirst()
        }
    }
}
