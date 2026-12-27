import Foundation
import PercolatorProtocol

/// Which kind of transcript message a toolbar belongs to; `MessageActions` declares the actions per kind.
public enum MessageKind: Hashable, Sendable {
    case prompt
    case reply
    /// A prompt waiting for the running turn to end, or for that turn to read it (`TranscriptRow.queued`).
    case queued
}

/// The message an action acts on. Later actions add fields here.
public struct MessageTarget: Hashable, Sendable {
    public var rowID: String
    public var kind: MessageKind
    /// The prompt's text (one made from notes: its card's words, `PromptNotesCard.copyText`), or the reply's markdown source as Claude wrote it.
    public var text: String
    public var isStreaming: Bool
    /// When the message was sent; nil for old transcripts and while a reply streams. The toolbar shows it.
    public var sentAt: Date?
    /// A queued message's `QueuedPrompt` id, which the queue's actions act on (not the row id); nil for other kinds.
    public var queuedID: String?
    /// A reply's provider message id (`<message id>#<index>` row ids), what `session.fork` names; nil for other kinds.
    public var messageID: String?
    /// A reply that ends a finished turn (`TranscriptRow.text`'s `forkable`): Fork is offered on it.
    public var forkable: Bool
    /// A queued message sent into the running turn, not read yet (#1512).
    public var delivered: Bool
    /// A queued message made from page notes (#1644): its text isn't the person's, so the daemon refuses to give it back.
    public var isFromNotes: Bool

    public init(
        rowID: String, kind: MessageKind, text: String, isStreaming: Bool, sentAt: Date? = nil, queuedID: String? = nil,
        messageID: String? = nil, forkable: Bool = false, delivered: Bool = false, isFromNotes: Bool = false
    ) {
        self.rowID = rowID
        self.kind = kind
        self.text = text
        self.isStreaming = isStreaming
        self.sentAt = sentAt
        self.queuedID = queuedID
        self.messageID = messageID
        self.forkable = forkable
        self.delivered = delivered
        self.isFromNotes = isFromNotes
    }

    /// Nil for rows that aren't a prompt, a reply or a queued prompt.
    public init?(row: TranscriptRow) {
        switch row {
        case .prompt(let message):
            self.init(
                rowID: message.id, kind: .prompt, text: PromptNotesCard(message: message)?.copyText ?? message.text,
                isStreaming: false, sentAt: message.sentAt)
        case .text(let id, let text, let streaming, let sentAt, let forkable):
            self.init(
                rowID: id, kind: .reply, text: text, isStreaming: streaming, sentAt: sentAt,
                messageID: Self.messageID(fromRowID: id), forkable: forkable
            )
        case .queued(let prompt, _):
            // Not sent yet, so no send time (the caption says it's queued).
            self.init(
                rowID: row.id, kind: .queued, text: prompt.notes.map { PromptNotesCard($0, pictures: []).copyText } ?? prompt.text,
                isStreaming: false, queuedID: prompt.id, delivered: prompt.isDelivered,
                isFromNotes: prompt.notes != nil)
        case .quickReply(let id, let text): self.init(rowID: id, kind: .reply, text: text, isStreaming: false)
        case .thinking, .tool, .toolGroup, .turn, .exit, .agentExit, .notice, .agentNotice, .activity, .todos, .pendingQuestion,
             .sending, .turnFold, .turnGallery:
            return nil
        }
    }

    /// The message id in a reply row id (`<message id>#<block index>`); nil without a `#`.
    public static func messageID(fromRowID id: String) -> String? {
        id.lastIndex(of: "#").map { String(id[..<$0]) }
    }
}

/// One toolbar button (or context-menu item). Built on every render, so a toggle changes its symbol and title from state.
public struct MessageAction: Identifiable {
    public enum Style: Sendable { case icon, labeled }

    /// Stable, used in accessibility ids (`message-action-<id>-<rowID>`).
    public let id: String
    public let title: String
    /// The tooltip's second line and the accessibility hint.
    public let detail: String
    public let symbol: String
    /// Shown in place of `symbol` briefly after `perform`.
    public let confirmationSymbol: String?
    /// Announced to assistive technologies after `perform`.
    public let confirmation: String?
    public let style: Style
    public let isEnabled: Bool
    public let perform: @MainActor () -> Void

    public init(
        id: String, title: String, detail: String, symbol: String, confirmationSymbol: String? = nil,
        confirmation: String? = nil, style: Style = .icon, isEnabled: Bool = true, perform: @escaping @MainActor () -> Void
    ) {
        self.id = id
        self.title = title
        self.detail = detail
        self.symbol = symbol
        self.confirmationSymbol = confirmationSymbol
        self.confirmation = confirmation
        self.style = style
        self.isEnabled = isEnabled
        self.perform = perform
    }
}

/// The one place that says which actions each message kind gets, in toolbar order. Later actions go here, matching
/// Claude Desktop's order: copy, rewind, fork, cancel, send now, pin, read aloud.
public enum MessageActions {
    /// The strip reserved under every top-level prompt and reply, points.
    public static let stripHeight = 24.0

    @MainActor
    public static func actions(for target: MessageTarget, context: MessageActionContext) -> [MessageAction] {
        // A streaming reply keeps its (empty) strip: copying half a message is never useful.
        guard !target.isStreaming else { return [] }
        let pasteboard = context.pasteboard
        let text = target.text
        var actions = [
            MessageAction(
                id: "copy",
                title: String(localized: "Copy", bundle: #bundle),
                detail: String(localized: "Copies this message's text.", bundle: #bundle),
                symbol: "doc.on.doc",
                confirmationSymbol: "checkmark",
                confirmation: String(localized: "Copied", bundle: #bundle),
                perform: { pasteboard.setString(text) }
            )
        ]
        if target.kind == .reply, target.forkable, target.messageID?.isEmpty == false, let fork = context.fork {
            actions.append(MessageAction(
                id: "fork",
                title: String(localized: "Fork from Here", bundle: #bundle),
                detail: String(localized: "Starts a new session from this point. This one stays as it is.", bundle: #bundle),
                symbol: "arrow.triangle.branch",
                perform: { fork.perform(target) }
            ))
        }
        if target.kind == .reply, let reader = context.reader {
            actions.append(readAloud(for: target, reader: reader))
        }
        if target.kind == .queued, let queuedID = target.queuedID, let queue = context.queue {
            actions += queueActions(target, queuedID: queuedID, queue: queue)
        }
        return actions
    }

    /// A queued message's Edit, Cancel and Send now, each calling the host with the prompt's id. Edit moves the text into
    /// the composer, so it waits for an empty one rather than overwrite a draft. While locked (the conversation is in a
    /// terminal, or its provider can't run, #235) only Cancel works: nothing can be sent and the composer is disabled; Edit
    /// and Send now say why. While the running turn takes messages (#1512) Send now sends it there and Interrupt and send is
    /// its own action, the only one left to a message the turn already has; a slash command can't go into a turn.
    @MainActor
    private static func queueActions(_ target: MessageTarget, queuedID: String, queue: QueueActions) -> [MessageAction] {
        // Notes' prompt never starts with the person's words, so it is never a command.
        let delivers = queue.deliversNow && (target.isFromNotes || PromptDelivery.takes(target.text))
        let lockDetail: String? = switch queue.locked {
        case .providerUnavailable:
            String(localized: "This agent's provider isn't available on this host, so nothing can be sent.", bundle: #bundle)
        case nil: nil
        }
        let editDetail = if let lockDetail {
            lockDetail
        } else if queue.canEdit {
            String(localized: "Moves this message back to the composer.", bundle: #bundle)
        } else {
            String(localized: "Clear the composer to edit.", bundle: #bundle)
        }
        var actions = [
            MessageAction(
                id: "edit",
                title: String(localized: "Edit", bundle: #bundle),
                detail: editDetail,
                symbol: "pencil",
                isEnabled: queue.canEdit && lockDetail == nil,
                perform: { queue.edit(queuedID) }
            ),
            MessageAction(
                id: "cancel",
                title: String(localized: "Cancel", bundle: #bundle),
                detail: target.delivered
                    ? String(localized: "Takes this message back, unless the agent already read it.", bundle: #bundle)
                    : String(localized: "Removes this message from the queue.", bundle: #bundle),
                symbol: "xmark",
                perform: { queue.cancel(queuedID) }
            ),
        ]
        let interrupts = String(localized: "Stops the current turn and sends this message.", bundle: #bundle)
        if !target.delivered {
            actions.append(MessageAction(
                id: "send-now",
                title: String(localized: "Send now", bundle: #bundle),
                detail: lockDetail ?? (delivers ? String(localized: "Sends this message into the current turn.", bundle: #bundle) : interrupts),
                symbol: "paperplane",
                style: .labeled,
                isEnabled: lockDetail == nil,
                perform: { delivers ? queue.deliver(queuedID) : queue.sendNow(queuedID) }
            ))
        }
        if target.delivered || delivers {
            actions.append(MessageAction(
                id: "interrupt-send",
                title: String(localized: "Interrupt and send", bundle: #bundle),
                detail: lockDetail ?? interrupts,
                symbol: "stop.circle",
                style: target.delivered ? .labeled : .icon,
                isEnabled: lockDetail == nil,
                perform: { queue.sendNow(queuedID) }
            ))
        }
        return actions.filter { (queue.offersEdit && !target.isFromNotes) || $0.id != "edit" }
    }

    /// Toggles with the reader's state; reading `speakingRowID` while the row's body builds its actions is what
    /// re-renders the row when speech starts or ends.
    @MainActor
    private static func readAloud(for target: MessageTarget, reader: MessageReader) -> MessageAction {
        let rowID = target.rowID
        let markdown = target.text
        let isSpeaking = reader.speakingRowID == rowID
        let hasProse = SpokenProseCache.shared.hasProse(rowID: rowID, markdown: markdown)
        let detail: String
        if isSpeaking {
            detail = String(localized: "Stops reading this message aloud.", bundle: #bundle)
        } else if hasProse {
            detail = String(localized: "Reads this message aloud.", bundle: #bundle)
        } else {
            detail = String(localized: "This message has no prose to read aloud.", bundle: #bundle)
        }
        return MessageAction(
            id: "read-aloud",
            title: isSpeaking ? String(localized: "Stop Reading", bundle: #bundle) : String(localized: "Read Aloud", bundle: #bundle),
            detail: detail,
            symbol: isSpeaking ? "stop.fill" : "speaker.wave.2",
            isEnabled: isSpeaking || hasProse,
            perform: { if reader.speakingRowID == rowID { reader.stop() } else { reader.read(rowID: rowID, markdown: markdown) } }
        )
    }

    /// Whether this message's toolbar stays shown without hover or focus: while it is being read aloud, so Stop Reading
    /// stays in reach.
    @MainActor
    public static func toolbarForcedVisible(for target: MessageTarget, context: MessageActionContext) -> Bool {
        context.reader?.speakingRowID == target.rowID
    }

    /// Whether a message's toolbar shows without hover or focus: a queued one's, so Send now and Cancel stay in reach
    /// while it waits. One delivered into the turn (#1512) reads as sent: hover, like any prompt.
    public static func toolbarAlwaysVisible(for target: MessageTarget) -> Bool {
        switch target.kind {
        case .prompt, .reply: false
        case .queued: !target.delivered
        }
    }
}
