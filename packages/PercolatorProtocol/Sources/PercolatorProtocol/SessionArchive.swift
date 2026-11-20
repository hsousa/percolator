/// `session.archive`'s params. Split from `Messages.swift` (file length).
public struct SessionArchiveParams: Codable, Hashable, Sendable {
    public var sessionID: SessionID
    public var removeWorktree: Bool
    public var force: Bool
    /// Added in 114 (#836): refuse `workRunning` while work runs (a working agent, an agent's background task, a
    /// terminal's job: a shell's foreground job, a running preset or hand-off), so a client archives without asking and
    /// asks only then. Omitted when false.
    public var ifIdle: Bool?
    /// Added in 114 (#836): stop running work, a working agent included, without `force`'s discarding of uncommitted
    /// changes (still refused `workspaceDirty`). Omitted when false.
    public var stopWork: Bool?

    public init(sessionID: SessionID, removeWorktree: Bool, force: Bool, ifIdle: Bool = false, stopWork: Bool = false) {
        self.sessionID = sessionID
        self.removeWorktree = removeWorktree
        self.force = force
        self.ifIdle = ifIdle ? true : nil
        self.stopWork = stopWork ? true : nil
    }
}
