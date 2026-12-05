import Foundation
import PercolatorClient
import PercolatorProtocol

/// What the live row at the end of the transcript says while a turn runs and no call does (#579, #1100): what the agent
/// is doing now and when the turn began. A running call speaks for itself on its row (its status, time and slot job:
/// `ToolJob`). Built from the turn's state and its rows, never from a provider's ids.
public struct TurnActivity: Equatable, Hashable, Sendable {
    public enum Status: Equatable, Hashable, Sendable {
        /// Nothing more specific is known (between a tool's result and the next output, before the first output).
        case working
        case thinking
        case writing
        /// The agent compacts its conversation (#910): shown as a card, in place of every other status.
        case compacting
    }

    public static let rowID = "turn-activity"

    public var status: Status
    /// The daemon's `Agent.turnStartedAt`; nil shows no elapsed time.
    public var startedAt: Date?
    /// What the agent says it is doing (#1291): its newest thought on one line (`ThoughtText.summary`), shown in place
    /// of the status words while it thinks or works; nil while it writes.
    public var headline: String?

    public init(status: Status, startedAt: Date?, headline: String? = nil) {
        self.status = status
        self.startedAt = startedAt
        self.headline = headline
    }
}

/// The row's one fixed height, so its words changing never moves the transcript end.
enum TurnActivityMetrics {
    static let contentHeight = 16.0
    static let markSize = 12.0
    /// The compacting card's indeterminate bar (#910).
    static let barHeight = 4.0
}

enum TurnActivityRules {
    /// Elapsed time shows from here on, so a short turn gets no counter.
    static let elapsedThreshold = 10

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
    /// nil while any of its calls runs (#1100: the call's row says it), else the block it is streaming (lines only
    /// shown, notices, don't end the stream). `streamingEmptyThought`: the streaming block is a thought with no text,
    /// which has no row (#578).
    static func status<Rows: BidirectionalCollection<TranscriptRow>>(
        for rows: Rows, streamingEmptyThought: Bool = false
    ) -> TurnActivity.Status? {
        let turn = inFlight(rows)
        // A group's members (#580) run like the calls they are.
        if turn.contains(where: { $0.toolRows.contains(where: \.isRunning) }) { return nil }
        if streamingEmptyThought { return .thinking }
        let last = turn.last {
            switch $0 {
            case .notice, .agentNotice: false
            default: true
            }
        }
        switch last {
        case .thinking(_, _, true): return .thinking
        // A group's last step a thought still streaming (#1291).
        case .toolGroup(let group) where group.members.last.map(isStreamingThought) ?? false: return .thinking
        case .text(_, _, true, _, _): return .writing
        default: return .working
        }
    }

    private static func isStreamingThought(_ member: ToolGroup.Member) -> Bool {
        if case .thought(_, _, true) = member { true } else { false }
    }

    /// What the newest thought of the turn in flight says (#1291, `ThoughtText.summary`; a group's included), for a
    /// status that isn't `.writing`; none from before the turn's newest reply.
    static func headline<Rows: BidirectionalCollection<TranscriptRow>>(for rows: Rows, status: TurnActivity.Status) -> String? {
        guard status == .thinking || status == .working else { return nil }
        for row in inFlight(rows).reversed() {
            switch row {
            case .thinking(_, let text, _):
                if let summary = ThoughtText.summary(text) { return summary }
            case .toolGroup(let group):
                if let summary = group.latestThought { return summary }
            // A reply since: what a thought before it said is done.
            case .text: return nil
            default: break
            }
        }
        return nil
    }

    /// The rows of the turn in flight: after the latest prompt or turn end (a turn a background task woke has no prompt).
    private static func inFlight<Rows: BidirectionalCollection<TranscriptRow>>(_ rows: Rows) -> Rows.SubSequence {
        let boundary = rows.lastIndex {
            switch $0 {
            case .prompt, .turn, .exit: true
            default: false
            }
        }
        return rows[(boundary.map { rows.index(after: $0) } ?? rows.startIndex)...]
    }

    /// The row's words: the headline (an ellipsis after it unless it ends a sentence), else the status's.
    static func text(_ activity: TurnActivity) -> String {
        guard let headline = activity.headline else { return text(activity.status) }
        if let last = headline.last, ".!?:…".contains(last) { return headline }
        return String(localized: "\(headline)…", bundle: #bundle)
    }

    static func text(_ status: TurnActivity.Status) -> String {
        switch status {
        case .working: String(localized: "Working…", bundle: #bundle)
        case .thinking: String(localized: "Thinking…", bundle: #bundle)
        case .writing: String(localized: "Writing…", bundle: #bundle)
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
