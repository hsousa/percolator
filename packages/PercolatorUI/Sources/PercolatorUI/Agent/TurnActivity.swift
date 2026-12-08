import Foundation
import PercolatorClient
import PercolatorProtocol

/// The live row at the end of the transcript while a turn runs and no call does (#579, #1100): the rising bubbles, a
/// word that changes as the turn goes on (`TurnActivityWords`, #654) and when the turn began. A running call speaks for
/// itself on its row (its status, time and slot job: `ToolJob`); thoughts stay in the transcript. Built from the turn's
/// state and its rows, never from a provider's ids.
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
    /// The daemon's `Agent.turnStartedAt`; nil shows no elapsed time and no word but the first.
    public var startedAt: Date?

    public init(status: Status, startedAt: Date?) {
        self.status = status
        self.startedAt = startedAt
    }
}

/// The row's sizes: one line of body text, so its word changing never moves the transcript end.
enum TurnActivityMetrics {
    /// The bubbles' square beside body text of `bodySize`.
    static func markSize(bodySize: Double) -> Double { bodySize - 1 }
    /// The compacting card's indeterminate bar (#910).
    static let barHeight = 4.0
}

/// The activity row's words (#654): every turn starts "Percolating…", then each `period` another at random, never the
/// one before. The turn's start seeds the draw, so every view of the turn (both cells, the SwiftUI row, another client)
/// shows the same word at the same time, and nothing is kept between draws.
enum TurnActivityWords {
    static let period = 9.0
    /// A new word crossfades in over this long (none under Reduce Motion).
    static let fade = 0.18

    /// Whether drawing `word` where `drawn` was crossfades: a word was drawn, it changed, and motion is on.
    static func crossfades(from drawn: String?, to word: String, reduceMotion: Bool) -> Bool {
        guard let drawn, !reduceMotion else { return false }
        return drawn != word
    }

    static let all: [String] = {
        [
            String(localized: "Percolating…", bundle: #bundle),
            String(localized: "Brewing…", bundle: #bundle),
            String(localized: "Bubbling…", bundle: #bundle),
            String(localized: "Simmering…", bundle: #bundle),
            String(localized: "Steeping…", bundle: #bundle),
            String(localized: "Perking up…", bundle: #bundle),
            String(localized: "Fizzing…", bundle: #bundle),
            String(localized: "Effervescing…", bundle: #bundle),
            String(localized: "Frothing…", bundle: #bundle),
            String(localized: "Mulling…", bundle: #bundle),
            String(localized: "Gurgling…", bundle: #bundle),
            String(localized: "Distilling…", bundle: #bundle),
            String(localized: "Infusing…", bundle: #bundle),
            String(localized: "Grinding…", bundle: #bundle),
        ]
    }()

    /// Periods drawn at most (a day): a turn past it keeps its last word.
    private static let maxPeriods = 10_000

    static func word(since start: Date?, now: Date) -> String {
        let words = all
        return words[index(since: start, now: now, count: words.count)]
    }

    static func index(since start: Date?, now: Date, count: Int) -> Int {
        guard let start, count > 1 else { return 0 }
        let elapsed = now.timeIntervalSince(start)
        guard elapsed.isFinite, elapsed >= period else { return 0 }
        let periods = Int(min(elapsed / period, Double(maxPeriods)))
        var random = SplitMix64(seed: UInt64(bitPattern: Int64(start.timeIntervalSince1970.rounded(.down))))
        var index = 0
        for _ in 0..<periods {
            index = (index + 1 + Int(random.next() % UInt64(count - 1))) % count
        }
        return index
    }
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
    /// nil while any of its calls runs (#1100: the call's row says it; an image generation, long and silent, keeps it,
    /// #1310), else the block it is streaming (lines only
    /// shown, notices, don't end the stream). `streamingEmptyThought`: the streaming block is a thought with no text,
    /// which has no row (#578).
    static func status<Rows: BidirectionalCollection<TranscriptRow>>(
        for rows: Rows, streamingEmptyThought: Bool = false
    ) -> TurnActivity.Status? {
        let turn = inFlight(rows)
        // A group's members (#580) run like the calls they are.
        if turn.contains(where: { $0.toolRows.contains { $0.isRunning && $0.kind != .imageGeneration } }) { return nil }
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
