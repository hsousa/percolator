import Foundation
import PercolatorProtocol

/// What changed in a conversation's items between two publishes (#628): the items edited or appended, by absolute index
/// (`Conversation.baseIndex` + offset), and the tool calls whose result or activity changed. Everything else a
/// transcript shows (the queue, the turn state) is cheap to read again.
public struct ConversationChanges: Equatable, Sendable {
    public var items = IndexSet()
    public var toolIDs = Set<String>()

    public init(items: IndexSet = IndexSet(), toolIDs: Set<String> = []) {
        self.items = items
        self.toolIDs = toolIDs
    }

    mutating func formUnion(_ other: ConversationChanges) {
        items.formUnion(other.items)
        toolIDs.formUnion(other.toolIDs)
    }
}

/// The changes behind each published revision of an `AgentSession`'s conversation, so a transcript can rebuild only
/// what changed since the revision it last built. Keeps the newest `capacity` revisions; asking from further back, or
/// across a reset (a snapshot, a clear, an older page put in front: item indexes no longer line up), answers nil:
/// rebuild everything.
struct ConversationJournal {
    static let capacity = 64

    private(set) var revision = 0
    private var pending = ConversationChanges()
    private var pendingReset = false
    /// One entry per revision, oldest first; nil = a reset.
    private var entries: [(revision: Int, changes: ConversationChanges?)] = []

    /// Notes `event`, which was just applied to `conversation`. `itemCount` is the item count before it, `activity` the
    /// tool calls that had activity before it (only read for the events that clear it all).
    mutating func note(_ event: AgentEvent, itemCount: Int, activity: some Sequence<String>, in conversation: Conversation) {
        let base = conversation.baseIndex
        if conversation.items.count > itemCount {
            noteItems(base + itemCount ..< base + conversation.items.count)
        }
        switch event {
        case .messageStarted(let start): noteAssistant(start.messageID, in: conversation)
        case .blockStarted(let start): noteAssistant(start.messageID, in: conversation)
        case .blockDelta(let delta): noteAssistant(delta.messageID, in: conversation)
        case .assistantBlocks(let final): noteAssistant(final.messageID, in: conversation)
        case .toolResult(let result): pending.toolIDs.insert(result.toolUseID)
        case .toolActivity(let report): pending.toolIDs.insert(report.toolUseID)
        // A notice naming a call (#812) shows on that call's row.
        case .notice(let notice): if let id = notice.toolUseID { pending.toolIDs.insert(id) }
        case .quickReply(let reply): noteUser(reply.messageID, in: conversation)
        case .turnCompleted, .processExited: pending.toolIDs.formUnion(activity)
        case .conversationCleared: noteReset()
        default: break
        }
    }

    /// Results put in place of ones a window left out (#1704).
    mutating func noteResults(_ ids: some Sequence<String>) { pending.toolIDs.formUnion(ids) }

    /// The items no longer line up with the last revision (a snapshot, an older page in front).
    mutating func noteReset() {
        pendingReset = true
        pending = ConversationChanges()
    }

    /// Ends a revision: what was noted since the last one becomes the next revision's changes.
    mutating func commit() {
        revision += 1
        entries.append((revision, pendingReset ? nil : pending))
        if entries.count > Self.capacity { entries.removeFirst(entries.count - Self.capacity) }
        pending = ConversationChanges()
        pendingReset = false
    }

    /// Everything that changed after `since` up to the current revision; nil when that isn't known.
    func changes(since: Int) -> ConversationChanges? {
        guard since <= revision, since >= 0 else { return nil }
        if since == revision { return ConversationChanges() }
        guard let first = entries.first, first.revision <= since + 1 else { return nil }
        var changes = ConversationChanges()
        for entry in entries.reversed() where entry.revision > since {
            guard let entryChanges = entry.changes else { return nil }
            changes.formUnion(entryChanges)
        }
        return changes
    }

    /// Streaming only ever touches recent messages, so search from the end (as `Conversation.apply` does).
    private mutating func noteAssistant(_ id: String, in conversation: Conversation) {
        guard let offset = conversation.items.lastIndex(where: { if case .assistant(let message) = $0 { message.id == id } else { false } })
        else { return }
        let index = conversation.baseIndex + offset
        noteItems(index ..< index + 1)
    }

    private mutating func noteUser(_ id: String, in conversation: Conversation) {
        guard let offset = conversation.items.lastIndex(where: { if case .user(let message) = $0 { message.id == id } else { false } })
        else { return }
        let index = conversation.baseIndex + offset
        noteItems(index ..< index + 1)
    }

    /// Notes the items at absolute `indexes`. An `IndexSet` holds no negative index (an older part paged in below 0,
    /// #648), so a change there is a reset: rebuild everything.
    private mutating func noteItems(_ indexes: Range<Int>) {
        guard indexes.lowerBound >= 0 else { return noteReset() }
        pending.items.insert(integersIn: indexes)
    }
}
