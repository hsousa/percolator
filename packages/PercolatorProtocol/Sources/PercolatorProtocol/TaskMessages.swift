import Foundation

public struct TaskOutputParams: Codable, Hashable, Sendable {
    public var agentID: AgentID
    public var taskID: String
    public var offset: Int?

    public init(agentID: AgentID, taskID: String, offset: Int? = nil) {
        self.agentID = agentID
        self.taskID = taskID
        self.offset = offset
    }
}

public struct TaskStopParams: Codable, Hashable, Sendable {
    public var agentID: AgentID
    public var taskID: String

    public init(agentID: AgentID, taskID: String) {
        self.agentID = agentID
        self.taskID = taskID
    }
}

/// `task.output`'s answer. `offset == nil` asks for the tail (the last 64 KiB; `truncated` then means earlier output was left out);
/// with an offset it is the bytes from there (`truncated` then means more is waiting). `nextOffset` is where the next call continues.
public struct TaskOutput: Codable, Hashable, Sendable {
    public var text: String
    public var nextOffset: Int
    public var running: Bool
    public var truncated: Bool

    public init(text: String, nextOffset: Int, running: Bool, truncated: Bool) {
        self.text = text
        self.nextOffset = nextOffset
        self.running = running
        self.truncated = truncated
    }
}
