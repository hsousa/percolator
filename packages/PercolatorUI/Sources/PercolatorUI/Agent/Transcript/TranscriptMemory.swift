/// What an agent's transcript showed when its table last left it (ADR 0016, #795): the reading position, the rows'
/// expansion and entrances, and the follow and jump requests the table had taken. Written by the table when it shows
/// another agent or goes away, read in the update that shows the agent again (`TranscriptScroller.resuming`). One per
/// (window, agent), in its `AgentSurfaceState`; memory only. Not observed: nothing redraws when it changes.
@MainActor
final class TranscriptMemory {
    /// nil until a table has shown the agent and left it.
    var kept: TranscriptScroller.Kept?
    var rows = TranscriptRowState.Snapshot()
    /// The surface's request counts when it was left: a change since is a follow or jump asked while away.
    var followRequest = 0
    var jumpRequest = 0
    /// The table showing the agent (set by its first update): asked to keep into this before another table resumes from
    /// it, since SwiftUI may make a moved tab's new table before it dismantles the old one. Only the holder keeps.
    weak var holder: (any TranscriptMemoryHolder)?

    init() {}
}

/// A transcript host that writes where it is into a `TranscriptMemory` (the macOS table; the iOS twin with #643).
@MainActor
protocol TranscriptMemoryHolder: AnyObject {
    func keepInMemory()
}
