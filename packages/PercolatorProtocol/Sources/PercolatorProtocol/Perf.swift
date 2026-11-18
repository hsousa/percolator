import os

/// Performance signposts shared by the apps, the daemon and the perf tooling (#626). One subsystem, one signposter per
/// category; the names below are what `scripts/perf.sh`, the perf UI tests and `docs/internals/perf.md` match on, so a
/// rename is a tooling change. While nothing records (no Instruments, no `xctrace`) a call costs one enabled check.
public enum Perf {
    public static let subsystem = "dev.percolator.perf"

    /// `DaemonStore`, `AgentSession`, scene state, session switching.
    public static let client = OSSignposter(subsystem: subsystem, category: Category.client)
    /// Transcript rows, table updates, row measuring.
    public static let transcript = OSSignposter(subsystem: subsystem, category: Category.transcript)
    /// The daemon: requests, upserts, state writes, git, agent streams.
    public static let daemon = OSSignposter(subsystem: subsystem, category: Category.daemon)

    public enum Category {
        public static let client = "client"
        public static let transcript = "transcript"
        public static let daemon = "daemon"
    }

    /// Interval and event names. Intervals pair `beginInterval`/`endInterval`; events are single points (rates come from
    /// counting them in a trace).
    public enum Name {
        // Client intervals.
        public static let eventApply: StaticString = "store.apply"
        public static let agentPublish: StaticString = "agent.publish"
        public static let sceneStatePersist: StaticString = "scene.persist"
        /// Sidebar click to the first frame drawn after the transcript shows the selected session.
        public static let sessionSwitch: StaticString = "session.switch"
        /// From the sidebar click to a point inside the same switch (#743; `SessionSwitchProbe.Phase`): the first body of
        /// the agent surface built for it, its transcript host made, the transcript's first update with rows.
        public static let switchSurfaceBody: StaticString = "switch.surface.body"
        public static let switchTranscriptMake: StaticString = "switch.transcript.make"
        public static let switchTranscriptFill: StaticString = "switch.transcript.fill"
        /// One terminal output event handled on main (`TerminalSession`, #642). Message: bytes.
        public static let terminalDeliver: StaticString = "terminal.deliver"
        /// One parse batch on a renderer's feed worker, off main. Message: `replay`|`live` and bytes.
        public static let terminalParse: StaticString = "terminal.parse"
        // Client events.
        /// A terminal attaching again. Message: why (`overflow`, `inputDropped`, `streamEnded`, `bind`, `restart`).
        public static let terminalReattach: StaticString = "terminal.reattach"
        /// A watched view's body ran (#638). Message: the view (`agent.surface`, `composer`, `statusbar`).
        public static let viewBody: StaticString = "view.body"
        /// A watched view left the hierarchy (#786): what a session switch tears down. Message: the view.
        public static let viewTeardown: StaticString = "view.teardown"
        // Transcript intervals.
        public static let transcriptRows: StaticString = "transcript.rows"
        public static let transcriptUpdate: StaticString = "transcript.update"
        /// Message: `main` or `background` (only a host that parses on a miss parses on main: the iOS stack, #629).
        public static let markdownParse: StaticString = "markdown.parse"
        // Daemon intervals.
        public static let request: StaticString = "request"
        public static let stateWrite: StaticString = "state.write"
        /// One `agent.subscribe` (#648): loading the conversation (a rebuild when it isn't in memory) to its snapshot sent.
        public static let agentSubscribe: StaticString = "agent.subscribe"
        /// A conversation rebuilt from its history. Message: `recent` (a load's first part) or `older` (the rest, on demand).
        public static let historyRebuild: StaticString = "history.rebuild"
        // Daemon events.
        /// Message: the upsert's cause (the `StateStore` caller).
        public static let sessionUpserted: StaticString = "session.upserted"
        /// Message: the git subcommand.
        public static let gitSpawn: StaticString = "git.spawn"
        public static let agentFrame: StaticString = "agent.frame"
        /// One agent stream frame sent to a connection (merged deltas count once, #647).
        public static let agentSend: StaticString = "agent.send"
    }
}
