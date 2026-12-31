import Foundation

/// One step of an agent's conversation, independent of the agent CLI's own wire format.
/// Clients fold these into a `Conversation` with `Conversation.apply(_:)`.
///
/// Wire form: `{"type": "<case>", "value": <payload>}`. A type this build doesn't know decodes as
/// `.unrecognized` with the whole object, so newer daemons don't break older clients.
public enum AgentEvent: Hashable, Sendable {
    /// The agent process announced its session (sent at the start of every turn).
    case sessionStarted(AgentSessionInfo)
    /// User-authored text: a prompt, or a marker such as "[Request interrupted by user]".
    case userMessage(UserMessage)
    /// An assistant message began streaming.
    case messageStarted(MessageStart)
    /// A content block began streaming inside an assistant message.
    case blockStarted(BlockStart)
    /// More streamed text for a content block.
    case blockDelta(BlockDelta)
    /// Final content for one or more blocks of an assistant message, replacing anything streamed.
    case assistantBlocks(AssistantBlocks)
    /// The output of a tool call.
    case toolResult(ToolResult)
    /// The agent is waiting for the user to approve a tool call or answer questions.
    case permissionRequested(PermissionRequest)
    /// A pending permission request was answered or abandoned.
    case permissionResolved(PermissionResolution)
    /// A turn finished (successfully, with an error, or interrupted).
    case turnCompleted(TurnResult)
    /// The agent process exited unexpectedly.
    case processExited(ProcessExit)
    /// Output the adapter doesn't understand, kept verbatim so it can still be shown.
    case unrecognized(JSONValue)
    /// Stands in, on one connection, for a stream event whose frame would exceed `FrameCodec.maxFrameLength`. Created by
    /// the daemon's server, never published to the hub; carries the original event's `kind` and encoded size.
    case truncated(TruncatedEvent)
    /// The daemon ended this agent's stream on this connection (the client fell behind, or the agent was removed); the
    /// connection stays up. `DaemonClient` ends the agent's stream instead of yielding it; resubscribe for a fresh snapshot.
    case streamDropped(StreamDrop)
    /// The agent's account hit a usage limit. The state lives on `Agent.limit`; the transcript keeps its `turnResult`. Added in 23.
    /// Clients read `Agent.limit`, never this payload: one refused turn may stream a second, less specific event (a 429
    /// result after the rate limit event that said which limit and when it resets), which the daemon merges.
    case limitReached(AgentLimit)
    /// A subagent or background command changed: a merged snapshot of that task, folded into `Conversation.tasks`. Added in 24.
    case taskUpdated(AgentTask)
    /// The agent started a fresh Claude session (`/clear`): everything held for the old one is gone. Carries no payload;
    /// `Conversation.apply` resets to an empty `Conversation`. Added in 30.
    case conversationCleared
    /// The agent's prompt queue changed: carries the whole queue, folded into `Conversation.queue`. Added in 33.
    case queueChanged(PromptQueue)
    /// The provider's quick answer to a message already in the transcript (`UserMessage.quickReply`; one still queued has it
    /// in `queueChanged`). Added in 216 (#1512).
    case quickReply(QuickReply)
    /// An informational, warning, or error line from the agent CLI; appended to the transcript as `ConversationItem.notice`. Added in 47.
    case notice(AgentNotice)
    /// What a running tool call is doing: an update folded into `Conversation.toolActivity`, never a transcript item. Added in 97.
    case toolActivity(ToolActivity)
    /// The agent started or finished compacting its conversation: folded into `Conversation.compaction`, never a transcript
    /// item. Added in 128 (#910).
    case compaction(CompactionActivity)
}

/// Whether the agent is compacting its conversation now, and since when. Live only, never persisted. Added in 128 (#910).
public struct CompactionActivity: Codable, Hashable, Sendable {
    /// True from the agent's "compacting" status until it ends (boundary, failure, turn end).
    public var active: Bool
    /// When it began; nil shows no elapsed time. Malformed decodes as nil.
    public var startedAt: Date?

    public init(active: Bool, startedAt: Date? = nil) {
        self.active = active
        self.startedAt = startedAt
    }

    private enum CodingKeys: String, CodingKey { case active, startedAt }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        active = try container.decode(Bool.self, forKey: .active)
        startedAt = try? container.decodeIfPresent(Date.self, forKey: .startedAt)
    }
}

/// What a running tool call is doing, by the agent's own reports (Claude's `tool_progress` heartbeats and
/// `permission_check_status`). An update: a nil field leaves what is known; `checkingPermission` false ends the check.
/// Added in 97 (#586).
public struct ToolActivity: Codable, Hashable, Sendable {
    public var toolUseID: String
    /// How long the tool has run, by the agent's last heartbeat (Claude sends one every 30 s).
    public var elapsedSeconds: Int?
    /// True while the agent checks whether the call is allowed (auto mode), before it runs.
    public var checkingPermission: Bool?

    public init(toolUseID: String, elapsedSeconds: Int? = nil, checkingPermission: Bool? = nil) {
        self.toolUseID = toolUseID
        self.elapsedSeconds = elapsedSeconds
        self.checkingPermission = checkingPermission
    }

    private enum CodingKeys: String, CodingKey { case toolUseID, elapsedSeconds, checkingPermission }

    /// Tolerant: a malformed or negative `elapsedSeconds` and a malformed `checkingPermission` decode as nil.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        toolUseID = try container.decode(String.self, forKey: .toolUseID)
        elapsedSeconds = (try? container.decodeIfPresent(Int.self, forKey: .elapsedSeconds)).flatMap { $0 >= 0 ? $0 : nil }
        checkingPermission = try? container.decodeIfPresent(Bool.self, forKey: .checkingPermission)
    }
}

/// A usage limit an agent's account has reached. Added in 23. The daemon clears it at `resetsAt`; one without a reset
/// lasts until the agent's next prompt, 5 hours, or a daemon restart, whichever comes first.
public struct AgentLimit: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Hashable, Sendable {
        case session, weekly
        /// A kind from a newer peer, or one this build can't classify.
        case other

        public init(from decoder: any Decoder) throws {
            self = Kind(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .other
        }
    }

    public var kind: Kind
    public var resetsAt: Date?
    public var overageAvailable: Bool?
    public var accountID: AccountID?

    public init(kind: Kind, resetsAt: Date? = nil, overageAvailable: Bool? = nil, accountID: AccountID? = nil) {
        self.kind = kind
        self.resetsAt = resetsAt
        self.overageAvailable = overageAvailable
        self.accountID = accountID
    }

    /// True while the reset is still ahead (or unknown); exactly at `resetsAt` counts as over.
    public func isActive(at date: Date) -> Bool {
        guard let resetsAt else { return true }
        return date < resetsAt
    }
}

public struct AgentSessionInfo: Codable, Hashable, Sendable {
    public var conversationID: String
    public var model: String?
    public var cwd: String?
    public var permissionMode: String?
    public var slashCommands: [String]
    public var agentVersion: String?
    /// The reasoning effort Claude last ran at ("low", "medium", "high", …). Only Claude's transcript records it (live
    /// `system/init` doesn't), so `Conversation.apply` keeps a known effort across a start that lacks one. It can go stale
    /// if the effort changes during live turns, until the conversation is next rebuilt. Added in 14.
    public var effort: String?

    public init(
        conversationID: String, model: String?, cwd: String?, permissionMode: String?, slashCommands: [String], agentVersion: String?,
        effort: String? = nil
    ) {
        self.conversationID = conversationID
        self.model = model
        self.cwd = cwd
        self.permissionMode = permissionMode
        self.slashCommands = slashCommands
        self.agentVersion = agentVersion
        self.effort = effort
    }
}

public struct UserMessage: Codable, Hashable, Sendable {
    public var id: String
    public var text: String
    /// Set when the message belongs to a subagent spawned by this tool call.
    public var parentToolUseID: String?
    /// When the daemon sent the prompt, or when Claude wrote the line (its `timestamp`); nil from older peers or a line
    /// without one.
    public var sentAt: Date?
    /// What the prompt attached: each with its token number and `info`, in order of first placement (appended ones last),
    /// one per number. Added in 53 (#130).
    public var attachments: [PromptAttachment]?
    /// The running turn read this message where it stands (#1512): it doesn't start a turn (`startsTurn`). Added in 216.
    public var midTurn: Bool?
    /// The provider's quick answer to a message sent while it worked (`QuickReply.text`). Added in 216.
    public var quickReply: String?
    /// The page notes this message was made from (#1644), which `text` holds as a plain prompt. Added in 250.
    public var notes: PromptNotes?

    /// What the person wrote: for notes, without the page's text.
    public var personText: String { notes?.personText ?? text }

    /// Whether this is a prompt that begins a turn: top level, and not read by a turn already running. THE rule for
    /// everything that splits a conversation into turns.
    public var startsTurn: Bool { parentToolUseID == nil && midTurn != true }

    /// Claude Code's own interrupt marker, written into the transcript as a user line. The turn's "Interrupted" row says
    /// the same, so it draws no prompt bubble (it was not typed by the person).
    public var isInterruptMarker: Bool {
        guard attachments?.isEmpty ?? true else { return false }
        return text == "[Request interrupted by user]" || text == "[Request interrupted by user for tool use]"
    }

    public init(
        id: String, text: String, parentToolUseID: String?, sentAt: Date? = nil, attachments: [PromptAttachment]? = nil,
        midTurn: Bool? = nil, quickReply: String? = nil, notes: PromptNotes? = nil
    ) {
        self.notes = notes
        self.id = id
        self.text = text
        self.parentToolUseID = parentToolUseID
        self.sentAt = sentAt
        self.attachments = attachments
        self.midTurn = midTurn
        self.quickReply = quickReply
    }

    private enum CodingKeys: String, CodingKey { case id, text, parentToolUseID, sentAt, attachments, midTurn, quickReply, notes }

    /// Tolerant `attachments`: a malformed entry is dropped, a non-list is nil; the message itself always decodes.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        text = try container.decode(String.self, forKey: .text)
        parentToolUseID = try container.decodeIfPresent(String.self, forKey: .parentToolUseID)
        sentAt = try container.decodeIfPresent(Date.self, forKey: .sentAt)
        attachments = container.decodeLossyAttachments(forKey: .attachments)
        midTurn = (try? container.decodeIfPresent(Bool.self, forKey: .midTurn)) ?? nil
        quickReply = ((try? container.decodeIfPresent(String.self, forKey: .quickReply)) ?? nil).map(QuickReply.capped)
        notes = (try? container.decodeIfPresent(PromptNotes.self, forKey: .notes)) ?? nil
    }
}

public struct MessageStart: Codable, Hashable, Sendable {
    public var messageID: String
    public var parentToolUseID: String?

    public init(messageID: String, parentToolUseID: String?) {
        self.messageID = messageID
        self.parentToolUseID = parentToolUseID
    }
}

public struct BlockStart: Codable, Hashable, Sendable {
    public var messageID: String
    public var index: Int
    public var block: ContentBlock

    public init(messageID: String, index: Int, block: ContentBlock) {
        self.messageID = messageID
        self.index = index
        self.block = block
    }
}

public struct BlockDelta: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Hashable, Sendable {
        case text, thinking
        /// A kind from a newer peer; `Conversation.apply` ignores deltas of this kind.
        case unknown

        public init(from decoder: any Decoder) throws {
            self = Kind(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
        }
    }

    public var messageID: String
    public var index: Int
    public var kind: Kind
    public var text: String

    public init(messageID: String, index: Int, kind: Kind, text: String) {
        self.messageID = messageID
        self.index = index
        self.kind = kind
        self.text = text
    }
}

public struct AssistantBlocks: Codable, Hashable, Sendable {
    public var messageID: String
    public var parentToolUseID: String?
    /// Index of `blocks[0]` within the message.
    public var startIndex: Int
    public var blocks: [ContentBlock]
    /// When Claude wrote the message (its transcript line's `timestamp`), or when the daemon sent a prompt; nil from older
    /// peers and while a reply streams.
    public var sentAt: Date?

    public init(messageID: String, parentToolUseID: String?, startIndex: Int, blocks: [ContentBlock], sentAt: Date? = nil) {
        self.messageID = messageID
        self.parentToolUseID = parentToolUseID
        self.startIndex = startIndex
        self.blocks = blocks
        self.sentAt = sentAt
    }
}

public struct ToolUse: Codable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var input: JSONValue

    public init(id: String, name: String, input: JSONValue) {
        self.id = id
        self.name = name
        self.input = input
    }
}

/// One block of an assistant message. Wire form: `{"type": "<case>", "value": <payload>}`.
public enum ContentBlock: Hashable, Sendable {
    case text(String)
    case thinking(String)
    case toolUse(ToolUse)
    /// A block type this build doesn't render (e.g. `redacted_thinking`), by its type name. Only the name is kept:
    /// the payload of a block that can't be rendered isn't worth the wire bytes, and a client can still show a placeholder.
    case other(String)
}

public struct ToolResult: Codable, Hashable, Sendable {
    public var toolUseID: String
    /// Text content: past `ToolResult.maxContentLength` characters, its first and last `maxContentLength / 2` around a
    /// line naming the cut (143, #868: the tail kept, where errors and summaries are).
    public var content: String
    public var isError: Bool
    public var truncated: Bool
    /// Thumbnails of the result's pictures (76, #318), made by the daemon; nil = none or an older daemon.
    public var images: [ToolResultImage]?
    /// What the person answered, for an `AskUserQuestion` result (83, #407), in question order; nil = not a question
    /// result or an older daemon.
    public var questionAnswers: [QuestionAnswer]?
    /// UTF-8 bytes of text left out of `content` by the cut (143, #868); nil = nothing cut, or an older daemon (which may
    /// still set `truncated`).
    public var omittedBytes: Int?
    /// The result exists but this copy holds none of it (266, #1704): a window or page sent a marker, `agent.toolResults`
    /// has the rest. Only `true` is kept.
    public var leftOut: Bool?
    /// Why a client that asked for this left-out result has none. In memory only, never on the wire.
    public var loadProblem: LoadProblem?

    public enum LoadProblem: Hashable, Sendable {
        /// The request failed: ask again.
        case failed
        /// The daemon holds no such result (any more).
        case gone
    }

    public static let maxContentLength = 32_768

    public init(
        toolUseID: String, content: String, isError: Bool, truncated: Bool, images: [ToolResultImage]? = nil,
        questionAnswers: [QuestionAnswer]? = nil, omittedBytes: Int? = nil
    ) {
        self.toolUseID = toolUseID
        self.content = content
        self.isError = isError
        self.truncated = truncated
        self.images = images
        self.questionAnswers = questionAnswers
        self.omittedBytes = omittedBytes
    }

    private enum CodingKeys: String, CodingKey {
        case toolUseID, content, isError, truncated, images, questionAnswers, omittedBytes, leftOut
    }

    /// `images` is tolerant: a malformed list decodes as nil, pictures over `ToolResultImage.maxBytes` or with a width or height outside 1...`maxLongEdge` are dropped and
    /// at most `maxCount` kept; an empty list is nil.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        toolUseID = try container.decode(String.self, forKey: .toolUseID)
        content = try container.decode(String.self, forKey: .content)
        isError = try container.decode(Bool.self, forKey: .isError)
        truncated = try container.decode(Bool.self, forKey: .truncated)
        let decoded = (try? container.decodeIfPresent([ToolResultImage].self, forKey: .images)) ?? nil
        let kept = (decoded ?? []).filter { $0.data.count <= ToolResultImage.maxBytes && $0.hasValidSize }.prefix(ToolResultImage.maxCount)
        images = kept.isEmpty ? nil : Array(kept)
        // Tolerant like `images`: malformed = nil, empty = nil, past `QuestionAnswer.maxCount` cut.
        let answers = ((try? container.decodeIfPresent([QuestionAnswer].self, forKey: .questionAnswers)) ?? nil)?.prefix(QuestionAnswer.maxCount)
        questionAnswers = answers.flatMap { $0.isEmpty ? nil : Array($0) }
        // Malformed or not positive = nil.
        omittedBytes = (try? container.decodeIfPresent(Int.self, forKey: .omittedBytes)).flatMap { $0.flatMap { $0 > 0 ? $0 : nil } }
        leftOut = (try? container.decodeIfPresent(Bool.self, forKey: .leftOut)) == true ? true : nil
    }
}

/// A small picture of a tool result (76, #318): the daemon's thumbnail of an image block (e.g. `browser_screenshot`).
public struct ToolResultImage: Codable, Hashable, Sendable {
    public static let maxCount = 4
    public static let maxBytes = 256 * 1024
    public static let maxLongEdge = 640

    public var mimeType: String
    public var data: Data
    public var width: Int
    public var height: Int

    public init(mimeType: String, data: Data, width: Int, height: Int) {
        self.mimeType = mimeType
        self.data = data
        self.width = width
        self.height = height
    }

    /// Both edges within 1...`maxLongEdge` (the daemon's thumbnail bound); decoding drops a picture failing this.
    var hasValidSize: Bool { (1...Self.maxLongEdge).contains(width) && (1...Self.maxLongEdge).contains(height) }
}

public struct QuestionOption: Codable, Hashable, Sendable {
    public var label: String
    public var description: String?
    /// A mockup or snippet shown beside the options while this one is focused (83, #407); nil = none or an older daemon.
    public var preview: String?

    public init(label: String, description: String?, preview: String? = nil) {
        self.label = label
        self.description = description
        self.preview = preview
    }

    private enum CodingKeys: String, CodingKey { case label, description, preview }

    /// `preview` is tolerant: a non-string decodes as nil.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        label = try container.decode(String.self, forKey: .label)
        description = try container.decodeIfPresent(String.self, forKey: .description)
        preview = (try? container.decodeIfPresent(String.self, forKey: .preview)) ?? nil
    }
}

/// The person's answer to one `AskUserQuestion` question (83, #407): the chosen label(s) or typed text, their optional
/// notes, and the chosen option's preview (single choice only).
public struct QuestionAnswer: Codable, Hashable, Sendable {
    /// Most answers a `ToolResult.questionAnswers` keeps.
    public static let maxCount = 16

    public var question: String
    /// The chosen label (several joined with ", " for multi-select), the typed answer appended last.
    public var answer: String
    public var notes: String?
    public var preview: String?

    public init(question: String, answer: String, notes: String? = nil, preview: String? = nil) {
        self.question = question
        self.answer = answer
        self.notes = notes
        self.preview = preview
    }

    private enum CodingKeys: String, CodingKey { case question, answer, notes, preview }

    /// `notes`/`preview` are tolerant: a non-string decodes as nil.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        question = try container.decode(String.self, forKey: .question)
        answer = try container.decode(String.self, forKey: .answer)
        notes = (try? container.decodeIfPresent(String.self, forKey: .notes)) ?? nil
        preview = (try? container.decodeIfPresent(String.self, forKey: .preview)) ?? nil
    }
}

public struct UserQuestion: Codable, Hashable, Sendable {
    public var question: String
    public var header: String?
    public var options: [QuestionOption]
    public var multiSelect: Bool

    public init(question: String, header: String?, options: [QuestionOption], multiSelect: Bool) {
        self.question = question
        self.header = header
        self.options = options
        self.multiSelect = multiSelect
    }
}

public struct PermissionRequest: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var toolName: String
    public var toolUseID: String?
    public var input: JSONValue
    public var description: String?
    /// Set when the request asks the user questions (`AskUserQuestion`) instead of approving a tool.
    public var questions: [UserQuestion]?

    public init(id: String, toolName: String, toolUseID: String?, input: JSONValue, description: String?, questions: [UserQuestion]?) {
        self.id = id
        self.toolName = toolName
        self.toolUseID = toolUseID
        self.input = input
        self.description = description
        self.questions = questions
    }
}

public struct PermissionResolution: Codable, Hashable, Sendable {
    public enum Outcome: String, Codable, Hashable, Sendable {
        case allowed, denied, answered, cancelled

        /// Tolerant: an outcome from a newer peer decodes as `cancelled`.
        public init(from decoder: any Decoder) throws {
            self = Outcome(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .cancelled
        }
    }

    public var requestID: String
    public var outcome: Outcome

    public init(requestID: String, outcome: Outcome) {
        self.requestID = requestID
        self.outcome = outcome
    }
}

public struct TurnResult: Codable, Hashable, Sendable {
    public var isError: Bool
    /// The agent's own result kind, e.g. `success` or `error_during_execution` (Claude reports interrupts this way).
    public var subtype: String
    public var text: String?
    public var durationMs: Int?
    public var costUSD: Double?
    /// When the daemon saw the turn end (147, #869); nil from older peers and providers' own copies.
    public var endedAt: Date?
    /// The prompt cache TTL in seconds the turn's requests wrote with (147, #869: idle compaction arms from it after a
    /// restart); nil when unknown. Malformed or <= 0 decodes nil.
    public var cacheTTL: Int?
    /// True when the provider recognised the turn's end as a usage limit (155, #1079): the transcript shows it as a
    /// wait (or, once cleared, "Limit reset"), never as an error. Only true is kept: anything else decodes nil.
    public var hitLimit: Bool?

    public init(
        isError: Bool, subtype: String, text: String?, durationMs: Int?, costUSD: Double?, endedAt: Date? = nil, cacheTTL: Int? = nil,
        hitLimit: Bool? = nil
    ) {
        self.isError = isError
        self.subtype = subtype
        self.text = text
        self.durationMs = durationMs
        self.costUSD = costUSD
        self.endedAt = endedAt
        self.cacheTTL = cacheTTL
        self.hitLimit = hitLimit == true ? true : nil
    }

    private enum CodingKeys: String, CodingKey { case isError, subtype, text, durationMs, costUSD, endedAt, cacheTTL, hitLimit }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        isError = try container.decode(Bool.self, forKey: .isError)
        subtype = try container.decode(String.self, forKey: .subtype)
        text = try container.decodeIfPresent(String.self, forKey: .text)
        durationMs = try container.decodeIfPresent(Int.self, forKey: .durationMs)
        costUSD = try container.decodeIfPresent(Double.self, forKey: .costUSD)
        endedAt = try? container.decodeIfPresent(Date.self, forKey: .endedAt)
        cacheTTL = (try? container.decodeIfPresent(Int.self, forKey: .cacheTTL)).flatMap { $0 > 0 ? $0 : nil }
        hitLimit = (try? container.decodeIfPresent(Bool.self, forKey: .hitLimit)) == true ? true : nil
    }
}

public struct ProcessExit: Codable, Hashable, Sendable {
    /// Exit code, or the signal number when `signaled` is true.
    public var status: Int32
    public var signaled: Bool
    /// The last lines the process wrote to stderr.
    public var message: String?

    public init(status: Int32, signaled: Bool, message: String?) {
        self.status = status
        self.signaled = signaled
        self.message = message
    }
}

public struct TruncatedEvent: Codable, Hashable, Sendable {
    /// The replaced event's wire type (`AgentEvent.kind`).
    public var kind: String
    /// The replaced event's encoded size in bytes.
    public var size: Int

    public init(kind: String, size: Int) {
        self.kind = kind
        self.size = size
    }
}

public struct StreamDrop: Codable, Hashable, Sendable {
    public var reason: String

    public init(reason: String) { self.reason = reason }
}

extension AgentEvent {
    /// The event's wire `type`.
    public var kind: String {
        switch self {
        case .sessionStarted: "sessionStarted"
        case .userMessage: "userMessage"
        case .messageStarted: "messageStarted"
        case .blockStarted: "blockStarted"
        case .blockDelta: "blockDelta"
        case .assistantBlocks: "assistantBlocks"
        case .toolResult: "toolResult"
        case .permissionRequested: "permissionRequested"
        case .permissionResolved: "permissionResolved"
        case .turnCompleted: "turnCompleted"
        case .processExited: "processExited"
        case .unrecognized: "unrecognized"
        case .truncated: "truncated"
        case .streamDropped: "streamDropped"
        case .limitReached: "limitReached"
        case .taskUpdated: "taskUpdated"
        case .conversationCleared: "conversationCleared"
        case .queueChanged: "queueChanged"
        case .quickReply: "quickReply"
        case .notice: "notice"
        case .toolActivity: "toolActivity"
        case .compaction: "compaction"
        }
    }
}

/// An agent event with its position in that agent's stream (a per-agent, monotonically increasing `seq`).
public struct AgentStreamEvent: Hashable, Sendable {
    public var agentID: AgentID
    public var seq: UInt64
    public var event: AgentEvent

    public init(agentID: AgentID, seq: UInt64, event: AgentEvent) {
        self.agentID = agentID
        self.seq = seq
        self.event = event
    }
}

private enum TypedKeys: String, CodingKey {
    case type, value
}

extension AgentEvent: Codable {
    public init(from decoder: any Decoder) throws {
        // Anything this build can't decode (unknown type or payload shape) is kept verbatim instead of failing.
        do {
            self = try Self.decodeKnown(from: decoder)
        } catch {
            self = .unrecognized(try JSONValue(from: decoder))
        }
    }

    private static func decodeKnown(from decoder: any Decoder) throws -> AgentEvent {
        let container = try decoder.container(keyedBy: TypedKeys.self)
        let type = try container.decode(String.self, forKey: .type)
        return switch type {
        case "sessionStarted": .sessionStarted(try container.decode(AgentSessionInfo.self, forKey: .value))
        case "userMessage": .userMessage(try container.decode(UserMessage.self, forKey: .value))
        case "messageStarted": .messageStarted(try container.decode(MessageStart.self, forKey: .value))
        case "blockStarted": .blockStarted(try container.decode(BlockStart.self, forKey: .value))
        case "blockDelta": .blockDelta(try container.decode(BlockDelta.self, forKey: .value))
        case "assistantBlocks": .assistantBlocks(try container.decode(AssistantBlocks.self, forKey: .value))
        case "toolResult": .toolResult(try container.decode(ToolResult.self, forKey: .value))
        case "permissionRequested": .permissionRequested(try container.decode(PermissionRequest.self, forKey: .value))
        case "permissionResolved": .permissionResolved(try container.decode(PermissionResolution.self, forKey: .value))
        case "turnCompleted": .turnCompleted(try container.decode(TurnResult.self, forKey: .value))
        case "processExited": .processExited(try container.decode(ProcessExit.self, forKey: .value))
        case "truncated": .truncated(try container.decode(TruncatedEvent.self, forKey: .value))
        case "streamDropped": .streamDropped(try container.decode(StreamDrop.self, forKey: .value))
        case "limitReached": .limitReached(try container.decode(AgentLimit.self, forKey: .value))
        case "taskUpdated": .taskUpdated(try container.decode(AgentTask.self, forKey: .value))
        case "conversationCleared": .conversationCleared
        case "queueChanged": .queueChanged(try container.decode(PromptQueue.self, forKey: .value))
        case "quickReply": .quickReply(try container.decode(QuickReply.self, forKey: .value))
        case "notice": .notice(try container.decode(AgentNotice.self, forKey: .value))
        case "toolActivity": .toolActivity(try container.decode(ToolActivity.self, forKey: .value))
        case "compaction": .compaction(try container.decode(CompactionActivity.self, forKey: .value))
        case "unrecognized": .unrecognized(try container.decode(JSONValue.self, forKey: .value))
        default: throw DecodingError.dataCorruptedError(forKey: .type, in: container, debugDescription: "Unknown agent event \(type)")
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: TypedKeys.self)
        try container.encode(kind, forKey: .type)
        switch self {
        case .sessionStarted(let value): try container.encode(value, forKey: .value)
        case .userMessage(let value): try container.encode(value, forKey: .value)
        case .messageStarted(let value): try container.encode(value, forKey: .value)
        case .blockStarted(let value): try container.encode(value, forKey: .value)
        case .blockDelta(let value): try container.encode(value, forKey: .value)
        case .assistantBlocks(let value): try container.encode(value, forKey: .value)
        case .toolResult(let value): try container.encode(value, forKey: .value)
        case .permissionRequested(let value): try container.encode(value, forKey: .value)
        case .permissionResolved(let value): try container.encode(value, forKey: .value)
        case .turnCompleted(let value): try container.encode(value, forKey: .value)
        case .processExited(let value): try container.encode(value, forKey: .value)
        case .unrecognized(let value): try container.encode(value, forKey: .value)
        case .truncated(let value): try container.encode(value, forKey: .value)
        case .streamDropped(let value): try container.encode(value, forKey: .value)
        case .limitReached(let value): try container.encode(value, forKey: .value)
        case .taskUpdated(let value): try container.encode(value, forKey: .value)
        case .conversationCleared: break
        case .queueChanged(let value): try container.encode(value, forKey: .value)
        case .quickReply(let value): try container.encode(value, forKey: .value)
        case .notice(let value): try container.encode(value, forKey: .value)
        case .toolActivity(let value): try container.encode(value, forKey: .value)
        case .compaction(let value): try container.encode(value, forKey: .value)
        }
    }
}

extension ContentBlock: Codable {
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: TypedKeys.self)
        let type = try container.decode(String.self, forKey: .type)
        switch type {
        case "text": self = .text(try container.decode(String.self, forKey: .value))
        case "thinking": self = .thinking(try container.decode(String.self, forKey: .value))
        case "toolUse": self = .toolUse(try container.decode(ToolUse.self, forKey: .value))
        case "other": self = .other(try container.decode(String.self, forKey: .value))
        default: self = .other(type)
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: TypedKeys.self)
        switch self {
        case .text(let value): try container.encode("text", forKey: .type); try container.encode(value, forKey: .value)
        case .thinking(let value): try container.encode("thinking", forKey: .type); try container.encode(value, forKey: .value)
        case .toolUse(let value): try container.encode("toolUse", forKey: .type); try container.encode(value, forKey: .value)
        case .other(let value): try container.encode("other", forKey: .type); try container.encode(value, forKey: .value)
        }
    }
}
