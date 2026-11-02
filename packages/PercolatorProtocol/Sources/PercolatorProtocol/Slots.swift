import Foundation

/// One xcslot pool (machine-wide build/test slot budget). Added in 46 (#192).
public struct SlotPool: Codable, Hashable, Sendable {
    public var name: String
    public var budget: Int
    public var used: Int

    public init(name: String, budget: Int, used: Int) {
        self.name = name
        self.budget = budget
        self.used = used
    }
}

/// Unknown raw values decode as `.waiting`. Added in 46 (#192).
public enum SlotJobState: String, Codable, Hashable, Sendable {
    case running, waiting

    public init(from decoder: any Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = SlotJobState(rawValue: raw) ?? .waiting
    }
}

/// Added in 46 (#192).
public struct SlotJob: Codable, Hashable, Sendable, Identifiable {
    /// `<pool>:<seq>`.
    public var id: String
    public var pool: String
    public var weight: Int
    public var state: SlotJobState
    /// 1-based; waiting jobs only.
    public var position: Int?
    public var project: String
    public var worktree: String
    public var sessionID: SessionID?
    public var label: String
    public var command: String
    public var enqueuedAt: Date
    public var admittedAt: Date?

    public init(
        id: String, pool: String, weight: Int, state: SlotJobState, position: Int? = nil,
        project: String, worktree: String, sessionID: SessionID? = nil,
        label: String, command: String, enqueuedAt: Date, admittedAt: Date? = nil
    ) {
        self.id = id
        self.pool = pool
        self.weight = weight
        self.state = state
        self.position = position
        self.project = project
        self.worktree = worktree
        self.sessionID = sessionID
        self.label = label
        self.command = command
        self.enqueuedAt = enqueuedAt
        self.admittedAt = admittedAt
    }
}

/// Added in 46 (#192).
public struct SlotSnapshot: Codable, Hashable, Sendable {
    public var revision: UInt64
    public var pools: [SlotPool]
    public var jobs: [SlotJob]

    public init(revision: UInt64, pools: [SlotPool], jobs: [SlotJob]) {
        self.revision = revision
        self.pools = pools
        self.jobs = jobs
    }

    public static let empty = SlotSnapshot(revision: 0, pools: [], jobs: [])
}

/// Added in 46 (#192).
public struct SlotPrioritizeParams: Codable, Hashable, Sendable {
    public var sessionID: SessionID
    /// Default 30 on the daemon.
    public var minutes: Int?

    public init(sessionID: SessionID, minutes: Int? = nil) {
        self.sessionID = sessionID
        self.minutes = minutes
    }
}

/// Added in 46 (#192).
public struct SlotCancelParams: Codable, Hashable, Sendable {
    public var jobID: String

    public init(jobID: String) { self.jobID = jobID }
}
