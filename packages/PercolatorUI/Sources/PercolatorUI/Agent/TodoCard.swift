import Foundation

/// The agent's task list as one card, the transcript's last row (#363, `TranscriptRow.todos`): from `TodoPlacement`,
/// drawn by `TodoCardLayout`. Open (expanded) until every task is done; then it shows one line until the next prompt dismisses it.
public struct TodoCard: Hashable, Sendable {
    /// The card's row id (one card per agent, always the last row) and its header's accessibility id.
    public static let rowID = "todo-card"
    /// The fold key once every task is done: its own, so a done card starts collapsed whatever the person did to the
    /// open one (`TranscriptRowState.owner` maps it to the row).
    static let doneKey = rowID + doneSuffix
    static let doneSuffix = "#done"

    public var items: [TodoItem]
    /// A turn is running: an in-progress task spins. Off, it draws still.
    public var isLive: Bool

    public init(items: [TodoItem], isLive: Bool) {
        self.items = items
        self.isLive = isLive
    }

    var doneCount: Int { items.count { $0.status == .completed } }
    var allDone: Bool { !items.isEmpty && doneCount == items.count }
    /// Its `TranscriptRowState` key: the row id while tasks are open, `doneKey` once all are done.
    var expansionKey: String { allDone ? Self.doneKey : Self.rowID }
    /// Expanded unless the person collapsed it: open while tasks are open, one line once all are done.
    var expandsByDefault: Bool { !allDone }
}
