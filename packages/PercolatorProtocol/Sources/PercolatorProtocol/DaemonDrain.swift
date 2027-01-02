/// A daemon waiting for its agents to go idle before it restarts or quits ("restart when idle", #494, ADR 0005).
/// Rides `Snapshot.drain`, the `daemon.drain` event and `VersionMismatch.drain`. Added in 89.
public struct DaemonDrain: Codable, Hashable, Sendable {
    /// What the daemon does once idle. An unknown value reads as `.restart` (a client only words it differently).
    public enum Action: String, Codable, Hashable, Sendable {
        case restart, quit

        public init(from decoder: any Decoder) throws {
            self = Action(rawValue: (try? decoder.singleValueContainer().decode(String.self)) ?? "") ?? .restart
        }
    }

    /// The first protocol whose daemons drain (`Hello.restartWhenIdle`): an older one ignores the ask.
    public static let firstProtocol = 89

    /// At most this many blockers are sent; more are cut (`blockerCount` still counts them).
    public static let maxBlockers = 32

    public var action: Action
    /// What the daemon still waits for, at most `maxBlockers`.
    public var blockers: [DrainBlocker]
    /// Every blocker, including those cut from `blockers`; never below `blockers.count`.
    public var blockerCount: Int
    /// Whether new prompts queue until the restart (true) or keep running, the daemon stopping the first time nothing is
    /// busy (false). Missing means true: an older daemon's drain holds. Added in 172 (#1248); read `holds`.
    public var holdsNewWork: Bool?
    /// How many of `blockerCount` are running clones, which no session has (so never in `blockers`); nil = none, or an
    /// older daemon's. Added in 275 (#1726).
    public var clones: Int?

    /// The first protocol whose daemons can drain without holding new work (`DaemonShutdownParams.holdNewWork`).
    public static let firstNonHoldingProtocol = 172

    public init(action: Action, blockers: [DrainBlocker], blockerCount: Int? = nil, holdsNewWork: Bool? = nil, clones: Int? = nil) {
        self.action = action
        self.blockers = Array(blockers.prefix(Self.maxBlockers))
        self.clones = clones.flatMap { $0 > 0 ? $0 : nil }
        self.blockerCount = max(blockerCount ?? blockers.count + (self.clones ?? 0), self.blockers.count)
        self.holdsNewWork = holdsNewWork
    }

    /// Whether nothing blocks any more (the daemon is about to stop).
    public var isIdle: Bool { blockerCount == 0 }
    /// `holdsNewWork`, with a missing value read as true.
    public var holds: Bool { holdsNewWork ?? true }

    private enum CodingKeys: String, CodingKey { case action, blockers, blockerCount, holdsNewWork, clones }

    /// Lossy: a malformed blocker is dropped alone, a missing or wrong-typed count reads as the blockers sent, a
    /// wrong-typed hold flag as missing.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let action = try container.decode(Action.self, forKey: .action)
        let blockers = container.decodeLossyList(DrainBlocker.self, forKey: .blockers) ?? []
        let count = (try? container.decodeIfPresent(Int.self, forKey: .blockerCount)) ?? nil
        let holds = (try? container.decodeIfPresent(Bool.self, forKey: .holdsNewWork)) ?? nil
        let clones = (try? container.decodeIfPresent(Int.self, forKey: .clones)) ?? nil
        self.init(action: action, blockers: blockers, blockerCount: count, holdsNewWork: holds, clones: clones)
    }
}

/// One thing a drain waits for: an agent's running turn or one of its background tasks.
public struct DrainBlocker: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Hashable, Sendable {
        /// A turn actively running (one waiting on the person never blocks).
        case turn
        /// A running background task (background shell command, background sub-agent).
        case task
        /// A silent housekeeping turn (idle compaction).
        case housekeeping
        /// A kind from a newer daemon.
        case unknown

        public init(from decoder: any Decoder) throws {
            self = Kind(rawValue: (try? decoder.singleValueContainer().decode(String.self)) ?? "") ?? .unknown
        }
    }

    /// Longer titles are cut by the daemon.
    public static let maxTitleLength = 200

    public var kind: Kind
    public var sessionID: SessionID
    public var agentID: AgentID?
    /// The task's description, or nil for a turn (clients name the agent/session).
    public var title: String?

    public init(kind: Kind, sessionID: SessionID, agentID: AgentID? = nil, title: String? = nil) {
        self.kind = kind
        self.sessionID = sessionID
        self.agentID = agentID
        self.title = title.map { String($0.prefix(Self.maxTitleLength)) }
    }

    private enum CodingKeys: String, CodingKey { case kind, sessionID, agentID, title }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            kind: try container.decode(Kind.self, forKey: .kind),
            sessionID: try container.decode(SessionID.self, forKey: .sessionID),
            agentID: (try? container.decodeIfPresent(AgentID.self, forKey: .agentID)) ?? nil,
            title: (try? container.decodeIfPresent(String.self, forKey: .title)) ?? nil
        )
    }
}

/// The `daemon.drain` event: the drain started, changed, or ended (`drain` nil: cancelled). Added in 89.
public struct DaemonDrainEvent: Codable, Hashable, Sendable {
    public var drain: DaemonDrain?

    public init(drain: DaemonDrain?) {
        self.drain = drain
    }

    private enum CodingKeys: String, CodingKey { case drain }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        drain = (try? container.decodeIfPresent(DaemonDrain.self, forKey: .drain)) ?? nil
    }
}
