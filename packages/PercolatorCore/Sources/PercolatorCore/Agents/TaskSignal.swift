import Foundation

/// What one `task_*` line, or a background command's tool result, says; every field but the ids is optional (a missing one keeps the earlier value in `TaskBook`).
struct TaskSignal: Equatable, Sendable {
    enum Kind: Equatable, Sendable { case started, progress, updated, notification, output }
    var kind: Kind
    var taskID: String
    var runID: String?
    var toolUseID: String?
    var title: String?          // "description"
    var taskType: String?       // raw "local_agent" / "local_bash"
    var isBackgrounded: Bool?
    var subagentType: String?
    var prompt: String?
    var status: String?         // raw: patch.status, or the notification's status
    var endedAt: Date?          // patch.end_time (ms since epoch)
    var tokens: Int?
    var toolUses: Int?
    var durationMs: Int?
    var lastTool: String?
    var summary: String?
    var outputFile: String?
}

/// One entry of Claude's `background_tasks_changed` list.
struct LiveTask: Equatable, Sendable {
    var taskID: String
    var runID: String?
}
