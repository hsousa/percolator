import PercolatorClient
import PercolatorProtocol

/// `TodoState.placement` for one surface (#363), scanned again only when a publish touched what it reads (#638): an item
/// holding a todo call of the main agent, or the result of a `TaskCreate`. A streamed chunk of other text scans nothing;
/// new items are only looked at for the first prompt after the last list call. Unknown changes (snapshot, clear, older
/// page, another session) scan the whole conversation.
@MainActor
final class IncrementalTodos {
    /// Full scans done, for tests.
    private(set) var scans = 0
    private(set) var revision = -1
    private var sessionID: ObjectIdentifier?
    private var todos: [TodoItem] = []
    private var base = 0
    private var itemCount = 0
    /// `TaskCreate` calls of the main agent: their result decides whether the task counts.
    private var createIDs = Set<String>()
    /// The offset of the last item holding a list call.
    private var lastCall: Int?
    /// A top-level prompt came after `lastCall` (it stays so until the list changes).
    private var promptSince = false

    func placement(for session: AgentSession) -> TodoPlacement? {
        let same = sessionID == ObjectIdentifier(session)
        sessionID = ObjectIdentifier(session)
        let revision = session.conversationRevision
        if same, revision == self.revision { return current }
        return placement(from: session.conversation, revision: revision, changes: same ? session.conversationChanges(since: self.revision) : nil)
    }

    /// The task card's place (`TodoState.placement`), from the same scan plus the prompts after the last list call.
    func placement(from conversation: Conversation, revision: Int, changes: ConversationChanges?) -> TodoPlacement? {
        update(conversation, revision: revision, changes: changes)
        return current
    }

    private var current: TodoPlacement? { TodoPlacement.make(items: todos, promptSince: promptSince) }

    private func update(_ conversation: Conversation, revision: Int, changes: ConversationChanges?) {
        defer { self.revision = revision }
        if let changes, revision >= self.revision, self.revision >= 0, !needsScan(conversation, changes) {
            if !promptSince, lastCall != nil {
                promptSince = TodoState.firstPrompt(in: conversation.items[itemCount...]) != nil
            }
            itemCount = conversation.items.count
            return
        }
        scan(conversation)
    }

    private func needsScan(_ conversation: Conversation, _ changes: ConversationChanges) -> Bool {
        guard conversation.baseIndex == base, conversation.items.count >= itemCount else { return true }
        if !changes.toolIDs.isDisjoint(with: createIDs) { return true }
        let items = conversation.items
        let offsets = changes.items.map { $0 - base } + Array(itemCount ..< items.count)
        return offsets.contains { offset in offset >= 0 && offset < items.count && Self.holdsTodoCall(items[offset]) }
    }

    private func scan(_ conversation: Conversation) {
        scans += 1
        (todos, createIDs, lastCall) = TodoState.scan(conversation)
        promptSince = lastCall.map { TodoState.firstPrompt(in: conversation.items[($0 + 1)...]) != nil } ?? false
        base = conversation.baseIndex
        itemCount = conversation.items.count
    }

    private static func holdsTodoCall(_ item: ConversationItem) -> Bool { !TodoState.calls(in: item).isEmpty }
}
