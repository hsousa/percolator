import Foundation
import PercolatorClient
import PercolatorProtocol

/// What the live row at the end of the transcript says while a turn runs (#579): what the agent is doing now and when
/// the turn began. Built from the turn's state and its rows, never from a provider's ids.
public struct TurnActivity: Equatable, Hashable, Sendable {
    public enum Status: Equatable, Hashable, Sendable {
        /// Nothing more specific is known (between a tool's result and the next output, before the first output).
        case working
        case thinking
        case writing
        /// One tool runs; its name as `TurnActivityRules.toolName` gives it.
        case tool(String)
        case tools(Int)
        /// Every running tool is a subagent.
        case subagents(Int)
        /// The agent is checking whether a tool may run (`ToolActivity.checkingPermission`).
        case checkingPermission
        /// The agent compacts its conversation (#910): shown as a card, in place of every other status.
        case compacting
    }

    /// The session's place in the build/test queue while a tool of the turn runs (#1073): what the line's chip says.
    public struct Queue: Equatable, Hashable, Sendable {
        /// `SlotStatus.chipText`, as of the rows' `now`.
        public var text: String
        /// Not admitted yet: the chip takes the waiting tint.
        public var isWaiting: Bool

        public init(text: String, isWaiting: Bool) {
            self.text = text
            self.isWaiting = isWaiting
        }
    }

    public static let rowID = "turn-activity"

    public var status: Status
    /// The daemon's `Agent.turnStartedAt`; nil shows no elapsed time.
    public var startedAt: Date?
    /// Takes the elapsed time's place while set; nil: no slot job.
    public var queue: Queue?

    public init(status: Status, startedAt: Date?, queue: Queue? = nil) {
        self.status = status
        self.startedAt = startedAt
        self.queue = queue
    }
}

/// The row's one fixed height, so its words changing never moves the transcript end.
enum TurnActivityMetrics {
    static let contentHeight = 16.0
    static let markSize = 12.0
    /// The compacting card's indeterminate bar (#910).
    static let barHeight = 4.0
    /// The queue chip (#1073): as tall as the row, so it never moves the transcript end.
    static let chipPadding = Double(Spacing.s)
    static let chipRadius = 4.0
    static let waitingWashOpacity = 0.14
}

enum TurnActivityRules {
    /// Elapsed time shows from here on, so a short turn gets no counter.
    static let elapsedThreshold = 10

    /// The chip for `slot`: only while a tool call runs (the job is one of its commands).
    static func queue(for status: TurnActivity.Status, slot: SlotStatus?, now: Date) -> TurnActivity.Queue? {
        switch status {
        case .tool, .tools, .subagents: break
        case .working, .thinking, .writing, .checkingPermission, .compacting: return nil
        }
        guard let slot else { return nil }
        let isWaiting = if case .waiting = slot.phase { true } else { false }
        return TurnActivity.Queue(text: slot.chipText(now: now), isWaiting: isWaiting)
    }

    /// What the line reads as: its words, then the queue chip's.
    static func spoken(_ activity: TurnActivity) -> String {
        activity.queue.map { "\(text(activity.status)), \($0.text)" } ?? text(activity.status)
    }

    /// The agent is working: a turn runs and nothing waits on the person. A pending request counts as soon as the
    /// conversation has it, which can be before the session's status says waiting.
    static func shows(activity: AgentActivity, conversation: Conversation) -> Bool {
        activity.isTurnActive && !activity.isWaiting && !conversation.isWaiting
    }

    /// The transcript already ends with its turn's end (a result or the process's exit) while the session's status,
    /// which arrives on another stream, still says running: nothing is working under a finished turn's footer.
    static func endsFinished(_ rows: some BidirectionalCollection<TranscriptRow>) -> Bool {
        switch rows.last {
        case .turn, .exit: true
        default: false
        }
    }

    /// From the top-level rows of the turn in flight, which begins after the latest prompt or the latest turn end (a
    /// turn a background task woke has no prompt; a tool an interrupted turn left without a result is not running):
    /// its tools without a result, else the block it is streaming (lines only shown, notices, don't end the stream).
    /// `streamingEmptyThought`: the streaming block is a thought with no text, which has no row (#578).
    static func status<Rows: BidirectionalCollection<TranscriptRow>>(
        for rows: Rows, streamingEmptyThought: Bool = false
    ) -> TurnActivity.Status {
        let boundary = rows.lastIndex {
            switch $0 {
            case .prompt, .turn, .exit: true
            default: false
            }
        }
        let turn = rows[(boundary.map { rows.index(after: $0) } ?? rows.startIndex)...]
        // A group's members (#580) run like the calls they are.
        let running = turn.flatMap(\.toolRows).filter(\.isRunning)
        if running.contains(where: { $0.activity?.checkingPermission == true }) { return .checkingPermission }
        if let first = running.first {
            if running.allSatisfy({ ToolSummary.isSubagent($0.name) }) { return .subagents(running.count) }
            return running.count == 1 ? .tool(toolName(first)) : .tools(running.count)
        }
        if streamingEmptyThought { return .thinking }
        let last = turn.last {
            switch $0 {
            case .notice, .agentNotice: false
            default: true
            }
        }
        switch last {
        case .thinking(_, _, true): return .thinking
        case .text(_, _, true, _, _): return .writing
        default: return .working
        }
    }

    /// The tool's kind in a word, without what only a provider means: an MCP call is its tool (`mcp__server__tool`,
    /// Codex `mcpToolCall`), Codex's item types read as their rows do, `MultiEdit` reads Edit. Never the command or
    /// path: the row above shows them.
    static func toolName(_ tool: ToolRow) -> String {
        switch tool.kind {
        case .edit?, .multiEdit?, .fileChange?, .applyPatch?: return "Edit"
        case .write?: return "Write"
        case .webSearch?: return "Web search"
        case .imageView?: return "View"
        default: break
        }
        if tool.name == "commandExecution" { return "Command" }
        switch tool.name {
        case "mcpToolCall": return tool.input["tool"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 } ?? tool.name
        default:
            guard tool.name.hasPrefix("mcp__"), let separator = tool.name.range(of: "__", options: .backwards),
                  separator.upperBound < tool.name.endIndex, separator.lowerBound > tool.name.startIndex
            else { return tool.name }
            return String(tool.name[separator.upperBound...])
        }
    }

    static func text(_ status: TurnActivity.Status) -> String {
        switch status {
        case .working: String(localized: "Working…", bundle: #bundle)
        case .thinking: String(localized: "Thinking…", bundle: #bundle)
        case .writing: String(localized: "Writing…", bundle: #bundle)
        case .tool(let name): String(localized: "Running \(name)…", bundle: #bundle)
        case .tools(let count): String(localized: "Running \(count) tools…", bundle: #bundle)
        case .subagents(1): String(localized: "Waiting on subagent…", bundle: #bundle)
        case .subagents(let count): String(localized: "Waiting on \(count) subagents…", bundle: #bundle)
        case .checkingPermission: String(localized: "Checking permission…", bundle: #bundle)
        case .compacting: String(localized: "Compacting conversation…", bundle: #bundle)
        }
    }

    /// "12s", "1m 5s", "1h", "1h 2m" once the turn has run `elapsedThreshold` seconds; nil before, without a start,
    /// and for a start after `now` (the daemon's clock ahead of this one). The sidebar's wording
    /// (`SidebarRowText.elapsed`), with the seconds kept under an hour so the row is seen ticking.
    static func elapsed(since start: Date?, now: Date) -> String? {
        guard let start else { return nil }
        let interval = now.timeIntervalSince(start)
        guard interval.isFinite, interval >= Double(elapsedThreshold), interval < Double(Int.max) else { return nil }
        let seconds = Int(interval)
        guard (60..<3600).contains(seconds) else { return SidebarRowText.elapsed(interval) }
        return String(localized: "\(seconds / 60)m \(seconds % 60)s", bundle: #bundle)
    }
}
