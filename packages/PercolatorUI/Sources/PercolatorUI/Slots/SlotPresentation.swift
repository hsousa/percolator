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
    /// `project/worktree`.
    public let title: String
    /// Running: `test --ui · ×2 · running 6m`; waiting: `3rd · build · ×1 · waiting 2m` (the head: `next · …`).
    public let detail: String
    public let isRunning: Bool
    /// The job's pool for people: "VMs", "Xcode".
    public let poolTag: String
    /// Run next applies to a waiting job whose worktree maps to a session.
    public let canRunNext: Bool
    /// `<title>, <detail>, <pool>`.
    public var accessibilityLabel: String { "\(title), \(detail), \(poolTag)" }

    public init(job: SlotJob, now: Date) {
        id = job.id
        title = job.displayName
        isRunning = job.state == .running
        poolTag = SlotPoolPresentation.displayName(forPool: job.pool)
        canRunNext = job.state == .waiting && job.sessionID != nil
        let weight = "×\(job.weight)"
        if isRunning {
            let age = SlotStatus.age(now.timeIntervalSince(job.admittedAt ?? job.enqueuedAt))
            detail = String(localized: "\(job.shortLabel) · \(weight) · running \(age)", bundle: #bundle)
        } else {
            let age = SlotStatus.age(now.timeIntervalSince(job.enqueuedAt))
            // The head reads "next" so Run Next shows at once that it worked (#592).
            let place = job.position ?? 1
            let position = place == 1 ? String(localized: "next", bundle: #bundle) : SlotStatus.ordinal(place)
            detail = String(localized: "\(position) · \(job.shortLabel) · \(weight) · waiting \(age)", bundle: #bundle)
        }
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
