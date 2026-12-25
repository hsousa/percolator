/// `session.archive` params.
public struct SessionArchiveParams: Codable, Hashable, Sendable {
    public var sessionID: SessionID
    public var removeWorktree: Bool
    public var force: Bool
    /// Added in 114 (#836): refuse `workRunning` while work runs (a working agent, an agent's background task, a
    /// terminal's job: a shell's foreground job, a running preset), so a client archives without asking and
    /// asks only then. Omitted when false.
    public var ifIdle: Bool?
    /// Added in 114 (#836): stop running work, a working agent included, without `force`'s discarding of uncommitted
    /// changes (still refused `workspaceDirty`). Omitted when false.
    public var stopWork: Bool?
    /// Added in 175 (#1268): what happens to the session's attached children. Omitted = ask: a session with unfinished
    /// children is refused `hasChildren`. An unknown value fails the request. A peer before 175 omitting it reads `keep`.
    public var children: SessionArchiveChildren?
    /// Added in 175 (#1268): with `children: archive`, archive the children even when that discards their uncommitted
    /// changes or deletes their unmerged branches (like `force`); without it such a child refuses `childrenWouldLoseWork`.
    /// Never implied by `force`. Omitted when false.
    public var forceChildren: Bool?
    /// Added in 235 (#1591): take the session's work (and its archived children's) out of the merge queue instead of
    /// refusing `sessionQueued`. Omitted when false.
    public var removeFromQueue: Bool?

    public init(
        sessionID: SessionID, removeWorktree: Bool, force: Bool, ifIdle: Bool = false, stopWork: Bool = false,
        children: SessionArchiveChildren? = nil, forceChildren: Bool = false, removeFromQueue: Bool = false
    ) {
        self.sessionID = sessionID
        self.removeWorktree = removeWorktree
        self.force = force
        self.ifIdle = ifIdle ? true : nil
        self.stopWork = stopWork ? true : nil
        self.children = children
        self.forceChildren = forceChildren ? true : nil
        self.removeFromQueue = removeFromQueue ? true : nil
    }
}

/// What a parent's archive does to its attached children (175, #1268).
public enum SessionArchiveChildren: String, Codable, Hashable, Sendable, CaseIterable {
    /// They stop being its children and keep running (the behaviour before 175).
    case keep
    /// They are archived with it, their work stopped; finished children too.
    case archive
}

/// A child named by a `hasChildren` or `childrenWouldLoseWork` refusal (175, #1268).
public struct ArchiveChild: Codable, Hashable, Sendable {
    public var sessionID: SessionID
    public var name: String
    /// What archiving it would lose; empty in a `hasChildren` refusal (it lists the unfinished children only).
    public var losses: [ArchiveChildLoss]

    public init(sessionID: SessionID, name: String, losses: [ArchiveChildLoss] = []) {
        self.sessionID = sessionID
        self.name = name
        self.losses = losses
    }

    private enum CodingKeys: String, CodingKey { case sessionID, name, losses }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sessionID = try c.decode(SessionID.self, forKey: .sessionID)
        name = try c.decode(String.self, forKey: .name)
        // Tolerant: a loss from a newer daemon is dropped, a malformed list reads empty.
        let raw = (try? c.decodeIfPresent([String].self, forKey: .losses)) ?? nil
        losses = (raw ?? []).compactMap(ArchiveChildLoss.init(rawValue:))
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(sessionID, forKey: .sessionID)
        try c.encode(name, forKey: .name)
        try c.encode(losses, forKey: .losses)
    }
}

/// What archiving a child would lose (175, #1268).
public enum ArchiveChildLoss: String, Codable, Hashable, Sendable, CaseIterable {
    /// Its branch (Percolator's) has commits merged nowhere: archiving deletes it.
    case unmergedBranch
    /// Its checkout has uncommitted changes: archiving discards them.
    case uncommitted
    /// Its agent is working (a turn, a background task) or a terminal runs a job: archiving stops it. Listed with the
    /// child's other losses; alone it never refuses (archiving children always stops their work).
    case working
}
