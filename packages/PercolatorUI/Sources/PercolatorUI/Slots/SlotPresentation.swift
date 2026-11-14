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
            symbol = "hourglass"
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

    /// `2 running · 3 waiting`; nil while nothing is queued.
    public var line: String? {
        isEmpty ? nil : String(localized: "\(running) running · \(waiting) waiting", bundle: #bundle)
    }
}

/// One job's row in the queue list. Pure.
public struct SlotJobPresentation: Equatable, Sendable, Identifiable {
    public let id: String
    /// The session's name; without one (a CLI run in a checkout, a session this client doesn't know) the worktree's
    /// folder name, else the project.
    public let title: String
    /// `project · label · running 6m` / `project · label · waiting 2m`. No position: the list's order shows it.
    public let detail: String
    /// `×N` beside the pool chip, only when the job takes more than one slot.
    public let multiplier: String?
    public let isRunning: Bool
    /// The job's pool for people: "VMs", "Xcode".
    public let poolTag: String
    /// Run next applies to a waiting job whose worktree maps to a session.
    public let canRunNext: Bool
    /// `<title>, <detail>, <pool>[, ×N]`.
    public var accessibilityLabel: String {
        [title, detail, poolTag, multiplier].compactMap(\.self).joined(separator: ", ")
    }

    /// `sessionName`: the name of `job.sessionID`'s session, nil when there is none or it is unknown.
    public init(job: SlotJob, sessionName: String?, now: Date) {
        id = job.id
        title = Self.title(job, sessionName: sessionName)
        isRunning = job.state == .running
        poolTag = SlotPoolPresentation.displayName(forPool: job.pool)
        canRunNext = job.state == .waiting && job.sessionID != nil
        multiplier = job.weight > 1 ? "×\(job.weight)" : nil
        if isRunning {
            let age = SlotStatus.age(now.timeIntervalSince(job.admittedAt ?? job.enqueuedAt))
            detail = String(localized: "\(job.project) · \(job.shortLabel) · running \(age)", bundle: #bundle)
        } else {
            let age = SlotStatus.age(now.timeIntervalSince(job.enqueuedAt))
            detail = String(localized: "\(job.project) · \(job.shortLabel) · waiting \(age)", bundle: #bundle)
        }
    }

    /// What names a job to people (its row, the stop confirmation): the session's name, else the folder's.
    public static func title(_ job: SlotJob, sessionName: String?) -> String {
        let name = sessionName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return name.isEmpty ? job.folderName : name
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
        text = String(localized: "\(pool.used) of \(pool.budget)", bundle: #bundle)
        fraction = pool.budget > 0 ? min(1, max(0, Double(pool.used) / Double(pool.budget))) : 0
    }
}

extension SlotPoolPresentation {
    /// A pool's name for people: `xcode` is "Xcode", `vm` "VMs", any other name has its first letter capitalized.
    public static func displayName(forPool name: String) -> String {
        switch name {
        case "xcode": "Xcode"
        case "vm": String(localized: "VMs", bundle: #bundle)
        default: name.prefix(1).uppercased() + name.dropFirst()
        }
    }
}

/// How a queue list lays out its jobs. The footer card (`summarizesWaiting`) draws running jobs first, then waiting
/// ones (each in the daemon's order); past `listedWaitingLimit` waiting jobs it draws one summary row instead
/// (`SlotWaitingSummary`) that opens a popover with every waiting job, so its height stays bounded. The menu bar helper
/// lists every job in the daemon's order (per pool, running before waiting). Pure.
public struct SlotQueueSections: Equatable, Sendable {
    public enum Waiting: Equatable, Sendable {
        /// Drawn as rows in place.
        case listed([SlotJob])
        /// Drawn as one summary row; the popover lists these.
        case summarized([SlotJob])
    }

    /// Waiting jobs up to this many are listed; more fold into the summary row.
    public static let listedWaitingLimit = 2

    public let running: [SlotJob]
    public let waiting: Waiting
    /// The rows drawn in place.
    public let listedJobs: [SlotJob]

    public init(jobs: [SlotJob], summarizesWaiting: Bool) {
        running = jobs.filter { $0.state == .running }
        let waitingJobs = jobs.filter { $0.state != .running }
        guard summarizesWaiting else {
            waiting = .listed(waitingJobs)
            listedJobs = jobs
            return
        }
        if waitingJobs.count > Self.listedWaitingLimit {
            waiting = .summarized(waitingJobs)
            listedJobs = running
        } else {
            waiting = .listed(waitingJobs)
            listedJobs = running + waitingJobs
        }
    }

    /// The summary row (and the popover hanging off it) shows.
    public var isSummarized: Bool {
        if case .summarized = waiting { true } else { false }
    }
}

/// The footer card's summary row for folded waiting jobs: `6 waiting · next: <session>`. Pure.
public struct SlotWaitingSummary: Equatable, Sendable {
    public let text: String
    public let accessibilityLabel: String

    /// `waiting` in the daemon's order (per pool, the first runs first); `sessionName` as `SlotJobPresentation`'s.
    public init(waiting: [SlotJob], sessionName: (SessionID) -> String?) {
        let next = Self.next(in: waiting).map { SlotJobPresentation.title($0, sessionName: $0.sessionID.flatMap(sessionName)) } ?? ""
        text = String(localized: "\(waiting.count) waiting · next: \(next)", bundle: #bundle)
        accessibilityLabel = String(localized: "\(waiting.count) waiting, next: \(next)", bundle: #bundle)
    }

    /// Pools admit independently: each pool's first waiting job is a candidate, the one queued earliest wins (ties: the
    /// daemon's order).
    static func next(in waiting: [SlotJob]) -> SlotJob? {
        var seen = Set<String>()
        let heads = waiting.filter { seen.insert($0.pool).inserted }
        return heads.min { $0.enqueuedAt < $1.enqueuedAt }
    }
}
