import Foundation

/// One xcslot pool (machine-wide build/test slot budget). Added in 46 (#192).
public struct SlotPool: Codable, Hashable, Sendable {
    public var name: String
    public var budget: Int
    public var used: Int
    /// "Cores per build" in force on the host (`auto`, `all`, `fair` or a number) and its active cores: the `xcode`
    /// pool only, nil from an older daemon or when malformed. Added in 179 (#1299).
    public var coresPerBuild: String?
    public var cores: Int?

    public init(name: String, budget: Int, used: Int, coresPerBuild: String? = nil, cores: Int? = nil) {
        self.name = name
        self.budget = budget
        self.used = used
        self.coresPerBuild = coresPerBuild
        self.cores = cores
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decode(String.self, forKey: .name)
        budget = try container.decode(Int.self, forKey: .budget)
        used = try container.decode(Int.self, forKey: .used)
        coresPerBuild = (try? container.decodeIfPresent(String.self, forKey: .coresPerBuild)) ?? nil
        cores = (try? container.decodeIfPresent(Int.self, forKey: .cores)) ?? nil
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

/// The system memory pressure the xcslot memory gate holds a job at (104, #696). Unknown raw values decode as `.warn`
/// (still held).
public enum SlotMemoryPressure: String, Codable, Hashable, Sendable {
    case warn, critical

    public init(from decoder: any Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = SlotMemoryPressure(rawValue: raw) ?? .warn
    }
}

/// The build folder a waiting job needs and the job that holds it (105, #815): xcslot runs one build per folder (a
/// second xcodebuild on one DerivedData folder fails). `holderID` = the holder's `SlotJob.id`: running, or waiting ahead
/// and admitted first. An id no job has (`outside:<pid>`, #1009) = a build outside the queue.
public struct SlotFolderWait: Codable, Hashable, Sendable {
    public var folder: String
    public var holderID: String

    public init(folder: String, holderID: String) {
        self.folder = folder
        self.holderID = holderID
    }
}

/// Marks a job as one of a project's merge queue: it runs in the queue's own worktree, which is no session's (240, #1609).
public struct SlotMergeQueueCheck: Codable, Hashable, Sendable {
    public var projectID: ProjectID
    /// The session whose work is being landed; nil: the target branch alone, or unknown.
    public var sessionID: SessionID?

    public init(projectID: ProjectID, sessionID: SessionID? = nil) {
        self.projectID = projectID
        self.sessionID = sessionID
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        projectID = try container.decode(ProjectID.self, forKey: .projectID)
        sessionID = (try? container.decodeIfPresent(SessionID.self, forKey: .sessionID)) ?? nil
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
    /// Waiting jobs only: set when it fits the budget but the memory gate holds it (pool busy under pressure); nil
    /// otherwise, from older daemons, or a wrong type (104, #696).
    public var memoryWait: SlotMemoryPressure?
    /// Waiting jobs only: set when its build folder is held (it waits whatever the budget); nil otherwise, from older
    /// daemons, or malformed (105, #815).
    public var folderWait: SlotFolderWait?
    /// The agent tool call whose process started the job (its shell, `SlotCallMatcher`); nil when the daemon matched
    /// none (a terminal's or another tool's job, a provider without the rule), from older daemons, or malformed/empty
    /// (156, #1101). Clients without it keep the newest-running-command fallback.
    public var toolUseID: String?
    /// True when the daemon read the job's whole process chain and no live agent process is in it (a terminal's or
    /// another tool's job): clients never put it on an agent's call. Only `true` kept (anything else nil, omitted); nil
    /// from older daemons or when unknown (157, #1110).
    public var outsideAgents: Bool?
    /// Set on the merge queue's own jobs, whose `sessionID` is nil: only names them, never a session's job (no chip, no Run
    /// Next). nil from older daemons or when malformed (240, #1609).
    public var mergeQueue: SlotMergeQueueCheck?

    public init(
        id: String, pool: String, weight: Int, state: SlotJobState, position: Int? = nil,
        project: String, worktree: String, sessionID: SessionID? = nil,
        label: String, command: String, enqueuedAt: Date, admittedAt: Date? = nil, memoryWait: SlotMemoryPressure? = nil,
        folderWait: SlotFolderWait? = nil, toolUseID: String? = nil, outsideAgents: Bool? = nil,
        mergeQueue: SlotMergeQueueCheck? = nil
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
        self.memoryWait = memoryWait
        self.folderWait = folderWait
        self.toolUseID = toolUseID
        self.outsideAgents = outsideAgents == true ? true : nil
        self.mergeQueue = mergeQueue
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        pool = try container.decode(String.self, forKey: .pool)
        weight = try container.decode(Int.self, forKey: .weight)
        state = try container.decode(SlotJobState.self, forKey: .state)
        position = try container.decodeIfPresent(Int.self, forKey: .position)
        project = try container.decode(String.self, forKey: .project)
        worktree = try container.decode(String.self, forKey: .worktree)
        sessionID = try container.decodeIfPresent(SessionID.self, forKey: .sessionID)
        label = try container.decode(String.self, forKey: .label)
        command = try container.decode(String.self, forKey: .command)
        enqueuedAt = try container.decode(Date.self, forKey: .enqueuedAt)
        admittedAt = try container.decodeIfPresent(Date.self, forKey: .admittedAt)
        memoryWait = try? container.decodeIfPresent(SlotMemoryPressure.self, forKey: .memoryWait)
        folderWait = try? container.decodeIfPresent(SlotFolderWait.self, forKey: .folderWait)
        toolUseID = (try? container.decodeIfPresent(String.self, forKey: .toolUseID)).flatMap { $0.isEmpty ? nil : $0 }
        outsideAgents = (try? container.decodeIfPresent(Bool.self, forKey: .outsideAgents)) == true ? true : nil
        mergeQueue = (try? container.decodeIfPresent(SlotMergeQueueCheck.self, forKey: .mergeQueue)) ?? nil
    }
}

/// Added in 46 (#192).
public struct SlotSnapshot: Codable, Hashable, Sendable {
    public var revision: UInt64
    public var pools: [SlotPool]
    public var jobs: [SlotJob]
    /// Every booted simulator on the host (ADR 0044), bad entries dropped; nil from a daemon that doesn't track them,
    /// an older one or when malformed. Added in 180 (#1304).
    public var simulators: [BootedSimulator]?
    /// The resolved booted-simulator cap (`xcslot.simBootCap`); nil = off (0) or an older daemon. Added in 181 (#1305).
    public var simulatorCap: Int?

    public init(revision: UInt64, pools: [SlotPool], jobs: [SlotJob], simulators: [BootedSimulator]? = nil, simulatorCap: Int? = nil) {
        self.revision = revision
        self.pools = pools
        self.jobs = jobs
        self.simulators = simulators
        self.simulatorCap = simulatorCap
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        revision = try container.decode(UInt64.self, forKey: .revision)
        pools = try container.decode([SlotPool].self, forKey: .pools)
        jobs = try container.decode([SlotJob].self, forKey: .jobs)
        simulators = container.decodeLossyList(BootedSimulator.self, forKey: .simulators)
        simulatorCap = (try? container.decodeIfPresent(Int.self, forKey: .simulatorCap)) ?? nil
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
