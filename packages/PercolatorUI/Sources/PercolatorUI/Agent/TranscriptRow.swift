import Foundation
import PercolatorClient
import PercolatorProtocol

/// One line of the transcript, ready to render. Ids are stable while a message streams, so SwiftUI keeps view state.
public enum TranscriptRow: Identifiable, Equatable, Sendable {
    case prompt(UserMessage)
    /// `sentAt` is when the daemon recorded the message (nil for old transcripts); the toolbar shows it. `forkable`: the
    /// last reply of a finished turn (`TranscriptBuilder.markingForkPoints`), where Fork appears.
    case text(id: String, text: String, isStreaming: Bool, sentAt: Date? = nil, forkable: Bool = false)
    case thinking(id: String, text: String, isStreaming: Bool)
    case tool(ToolRow)
    /// 2+ consecutive tool calls (#580, `TranscriptBuilder.grouping`), only when the host groups them.
    case toolGroup(ToolGroup)
    /// A turn's end (none while the limit banner speaks for it, #1079); `at` is its last reply's `sentAt` (nil for old
    /// transcripts), the footer's clock time.
    case turn(id: String, TurnResult, at: Date? = nil)
    case exit(id: String, ProcessExit)
    /// The daemon's record of an abnormal end (`Agent.lastExit`), shown after the transcript when it has no exit row.
    case agentExit(AgentExit)
    /// Output this build doesn't render (unrecognized events, unsupported content blocks): shown generically.
    case notice(id: String, JSONValue)
    /// A provider's informational line (`ConversationItem.notice`), id `item-<index>` like other conversation items.
    case agentNotice(id: String, AgentNotice)
    /// A prompt waiting for the running turn to end (`Conversation.queue`), after every other row but `agentExit`;
    /// `paused` is the queue's hold. Never a `.prompt`: it isn't sent yet, so the transcript doesn't follow it.
    case queued(QueuedPrompt, paused: Bool)
    /// The agent's quick reply to a message sent into its running turn (#1512), right under that message's row (queued or
    /// read): id `quick-reply-<message id>`, `queued-quick-reply-…` while the message waits.
    case quickReply(id: String, text: String)
    /// A prompt on its way to the daemon (`AgentSession.sending`), drawn faded where it will land: after the activity
    /// row and the queued prompts.
    case sending(UserMessage)
    /// The live line while the agent works (#579): after the running turn's rows, before queued prompts; top level
    /// only, gone while the turn waits on the person. One fixed height (`TurnActivityMetrics`).
    case activity(TurnActivity)
    /// The agent's task list (#363): one card, the last row (after the tail), added by `TodoCardInsertion`.
    case todos(TodoCard)
    /// A question the agent waits on (#939): the very last row, after the task card, added by `PendingQuestionInsertion`
    /// (Mac); its tool call hides meanwhile. A live hosted card, never drawn.
    case pendingQuestion(PendingQuestion)
    /// A turn's work folded under its prompt (#1508), added by `TurnFoldInsertion`.
    case turnFold(TurnFold)
    /// The images a turn generated (#1522), under its reply, added with the folds.
    case turnGallery(TurnGallery)

    public var id: String {
        switch self {
        case .activity: TurnActivity.rowID
        case .todos: TodoCard.rowID
        case .pendingQuestion(let pending): pending.id
        case .prompt(let message), .sending(let message): message.id
        case .text(let id, _, _, _, _), .thinking(let id, _, _), .turn(let id, _, _), .exit(let id, _), .notice(let id, _),
             .agentNotice(let id, _), .quickReply(let id, _): id
        case .tool(let tool): tool.id
        case .toolGroup(let group): group.id
        case .turnFold(let fold): fold.id
        case .turnGallery(let gallery): gallery.id
        case .agentExit: "agent-exit"
        case .queued(let prompt, _): "queued-\(prompt.id)"
        }
    }
}

extension TranscriptRow {
    static let queuedQuickReplyPrefix = "queued-quick-reply-"

    /// Waiting under a queued message it has an id of its own, like that message's row: once read both move above the
    /// activity line, and a row that keeps its id while changing order reloads the whole table.
    static func quickReplyRow(to messageID: String, _ text: String?, isQueued: Bool = false) -> TranscriptRow? {
        text.flatMap {
            guard !ComposerState.isEmpty($0) else { return nil }
            return .quickReply(id: (isQueued ? queuedQuickReplyPrefix : "quick-reply-") + messageID, text: $0.trimmingBlankLines)
        }
    }

    /// A prompt that starts a turn: one the running turn read (`UserMessage.midTurn`, #1512) is a row inside it.
    var startsTurn: Bool {
        if case .prompt(let message) = self { message.midTurn != true } else { false }
    }

    /// The tool calls this row draws: a call's own, a group's members; none for other rows. Nested rows not included.
    var toolRows: [ToolRow] {
        switch self {
        case .tool(let tool): [tool]
        case .toolGroup(let group): group.tools
        default: []
        }
    }
}

/// The agent's work between two of its messages shown as one row (#580, #1291): its tool calls (edits and subagents
/// included) and the thoughts with text between them; no visible row between them, none an answered question.
public struct ToolGroup: Equatable, Identifiable, Sendable {
    /// One step: a call, or a thought with text.
    public enum Member: Equatable, Identifiable, Sendable {
        case tool(ToolRow)
        case thought(id: String, text: String, isStreaming: Bool)

        public var id: String {
            switch self {
            case .tool(let tool): tool.id
            case .thought(let id, _, _): id
            }
        }

        var tool: ToolRow? {
            if case .tool(let tool) = self { tool } else { nil }
        }

        /// The row it is outside a group.
        var row: TranscriptRow {
            switch self {
            case .tool(let tool): .tool(tool)
            case .thought(let id, let text, let isStreaming): .thinking(id: id, text: text, isStreaming: isStreaming)
            }
        }
    }

    /// The turn's live slot (#1316): the run the working turn's transcript ends in.
    public struct LiveSlot: Equatable, Sendable {
        /// When the running call started, the slot's clock (#1508); nil shows no time.
        public let startedAt: Date?
    }

    /// In order; at least two, one a call, when built; a live slot may be one call or one streaming thought.
    public let members: [Member]
    /// Set while the run is the live slot (`TranscriptBuilder.liveRow`).
    public let live: LiveSlot?
    /// Named after the run's first step: stable while the run grows (an older page extending it renames it). A live
    /// lone call keeps the call's own id, so it is the same row once it settles.
    public let id: String
    /// What `id` starts with.
    static let idPrefix = "group-"

    public init(members: [Member], live: LiveSlot? = nil) {
        self.members = members
        self.live = live
        let first = members.first?.id ?? ""
        id = live != nil && members.count == 1 ? first : Self.idPrefix + first
    }

    public init(tools: [ToolRow]) { self.init(members: tools.map(Member.tool)) }

    /// What opens it: `id`, but for a live lone call too (whose `id` is the call's own, its body's key), so what was
    /// opened stays open when a second call joins.
    var foldKey: String { Self.idPrefix + (members.first?.id ?? "") }

    /// The calls, in order.
    public var tools: [ToolRow] { members.compactMap(\.tool) }
    /// The same group with each call `transform`ed.
    func mappingTools(_ transform: (ToolRow) -> ToolRow) -> ToolGroup {
        ToolGroup(members: members.map { member in member.tool.map { .tool(transform($0)) } ?? member }, live: live)
    }
    /// Members that ended badly (an error result or a denial).
    public var failedCount: Int { tools.count(where: \.isFailed) }
    /// The member that runs (a live group shows it unless another carries the job, `ToolJobRules.liveMember`): of the
    /// newest message with calls still running, its oldest (#1669: a message's calls run in order, the later ones wait).
    /// `startedAt` is the message's `sentAt`, so equal times = one message. nil once all have ended.
    public var runningTool: ToolRow? {
        guard let newest = tools.last(where: \.isRunning), let sent = newest.startedAt else { return tools.last(where: \.isRunning) }
        return tools.first { $0.isRunning && $0.startedAt == sent }
    }
    /// What its newest thought that says something on one line says (`ThoughtText.summary`, as the activity row reads
    /// it); nil without one.
    public var latestThought: String? {
        for case .thought(_, let text, _) in members.reversed() {
            if let summary = ThoughtText.summary(text) { return summary }
        }
        return nil
    }
    /// Still working: a call runs. Its header then says what the agent does now (`latestThought`) instead of what it
    /// did.
    public var isWorking: Bool { runningTool != nil }
    /// The call the live slot names (#1316): the running one carrying the job, else the newest running, else the newest.
    var liveCall: ToolRow? { ToolJobRules.liveMember(of: self) ?? tools.last }
    /// What the live slot says instead of naming `liveCall` (#1353): the summary of the newest thought after the run's
    /// newest call, while no call runs; nil when a call runs or no thought since says something on one line.
    var liveThought: String? {
        guard runningTool == nil else { return nil }
        for member in members.reversed() {
            guard case .thought(_, let text, _) = member else { return nil }
            if let summary = ThoughtText.summary(text) { return summary }
        }
        return nil
    }
    /// The line under the live slot while a call runs (#1508): the run's newest thought that says something on one
    /// line (thoughts have no rows of their own); nil while no call runs (`liveThought` is the slot's line then).
    var liveSubtitle: String? { runningTool == nil ? nil : latestThought }
}

/// A tool call with its result and, for a subagent (`Task`), the nested transcript it produced.
public struct ToolRow: Equatable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let input: JSONValue
    public let result: ToolResult?
    public let children: [TranscriptRow]
    /// What the agent last reported about the call while it runs (#586); nil once it has a result.
    public let activity: ToolActivity?
    /// Why the agent didn't run the call (#812: Claude's auto mode denied it or gave no verdict), the newest notice naming it.
    public let denial: AgentNotice?
    /// What the person answered to the call's approval (#941, `DecisionMarkInsertion`); nil = nothing to show.
    public let decision: DecisionMark?
    /// The session's build/test job on its call (#1101: the daemon's match, else the newest running command call, #1100;
    /// `ToolJobInsertion`).
    public let job: ToolJob?
    /// Its turn ended without a result (an interrupt, a daemon restart): none is coming. A subagent's calls only
    /// with their parent: a background one works past the turn (`TranscriptBuilder.endedTurnsOffset`).
    public let isAbandoned: Bool
    /// When the agent made the call: its message's `sentAt` (#1508: the live slot's clock); nil when unknown.
    public let startedAt: Date?
    /// Its picture shows in the turn's gallery (#1522): the row is a plain line, its prompt inside.
    public let isInGallery: Bool

    public init(
        id: String, name: String, input: JSONValue, result: ToolResult?, children: [TranscriptRow], activity: ToolActivity? = nil,
        denial: AgentNotice? = nil, decision: DecisionMark? = nil, job: ToolJob? = nil, isAbandoned: Bool = false,
        startedAt: Date? = nil, isInGallery: Bool = false
    ) {
        self.isInGallery = isInGallery
        self.startedAt = startedAt
        self.isAbandoned = isAbandoned
        self.decision = decision
        self.job = job
        self.id = id
        self.name = name
        self.input = input
        self.result = result
        self.children = children
        self.activity = activity
        self.denial = denial
    }

    /// The same call carrying `decision`.
    func marked(_ decision: DecisionMark?) -> ToolRow {
        ToolRow(id: id, name: name, input: input, result: result, children: children, activity: activity, denial: denial,
                decision: decision, job: job, isAbandoned: isAbandoned, startedAt: startedAt,
                isInGallery: isInGallery)
    }

    /// The same call carrying `job`.
    func withJob(_ job: ToolJob?) -> ToolRow {
        ToolRow(id: id, name: name, input: input, result: result, children: children, activity: activity, denial: denial,
                decision: decision, job: job, isAbandoned: isAbandoned, startedAt: startedAt,
                isInGallery: isInGallery)
    }

    /// The same call with its picture left to the turn's gallery (#1522).
    func inGallery() -> ToolRow {
        var result = result
        result?.images = nil
        return ToolRow(id: id, name: name, input: input, result: result, children: children, activity: activity, denial: denial,
                       decision: decision, job: job, isAbandoned: isAbandoned, startedAt: startedAt, isInGallery: true)
    }

    /// Still running: no result, not denied (a denied call never runs, whether or not its result came) and its turn not
    /// ended.
    var isRunning: Bool { result == nil && denial == nil && !isAbandoned }
    /// Ended badly: an error result or a denial.
    var isFailed: Bool { result?.isError == true || denial != nil }

    /// The result only repeats the denial's detail (#834: Claude sends both a `permission_denied` and an error result with
    /// the same text): the expanded body shows the reason once, dropping the result's text. A different result still shows.
    var resultRepeatsDenial: Bool {
        guard let denial, let result, result.leftOut != true, let newline = denial.text.firstIndex(of: "\n") else { return false }
        let detail = denial.text[denial.text.index(after: newline)...].trimmingCharacters(in: .whitespacesAndNewlines)
        let content = result.content.trimmingCharacters(in: .whitespacesAndNewlines)
        return !detail.isEmpty && (content == detail || detail.contains(content))
    }
}
