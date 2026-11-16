import PercolatorClient
import PercolatorProtocol

/// `TodoState.current` for one surface, scanned again only when a publish touched what it reads (#638): an item holding
/// a todo call of the main agent, or the result of a `TaskCreate`. A streamed chunk of other text scans nothing.
/// Unknown changes (snapshot, clear, older page, another session) scan the whole conversation.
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

    func todos(for session: AgentSession) -> [TodoItem] {
        let same = sessionID == ObjectIdentifier(session)
        sessionID = ObjectIdentifier(session)
        let revision = session.conversationRevision
        if same, revision == self.revision { return todos }
        return todos(from: session.conversation, revision: revision, changes: same ? session.conversationChanges(since: self.revision) : nil)
    }

    func todos(from conversation: Conversation, revision: Int, changes: ConversationChanges?) -> [TodoItem] {
        defer { self.revision = revision }
        if let changes, revision >= self.revision, self.revision >= 0, !needsScan(conversation, changes) {
            itemCount = conversation.items.count
            return todos
        }
        scan(conversation)
        return todos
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
        (todos, createIDs) = TodoState.scan(conversation)
        base = conversation.baseIndex
        itemCount = conversation.items.count
    }

    private static func holdsTodoCall(_ item: ConversationItem) -> Bool { !TodoState.calls(in: item).isEmpty }
}
