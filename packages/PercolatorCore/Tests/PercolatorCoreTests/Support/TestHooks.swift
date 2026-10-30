import Foundation
import PercolatorProtocol
@testable import PercolatorCore

/// Test-only views into production types, kept out of the shipped code.
extension Daemon {
    /// Conversation streams the server currently feeds for `agent` (for tests of subscription cleanup).
    func conversationSubscriberCount(_ agent: AgentID) -> Int {
        agents.hub.subscriberCount(agent)
    }
}

extension SingleInstanceLock {
    /// A `dup` of the held descriptor, standing in for a forked child's copy.
    func duplicateDescriptor() -> Int32 {
        dup(descriptor)
    }
}

extension AgentRunnerUpdate {
    /// Whether this is a turn's end, whatever its outcome.
    var endsTurn: Bool {
        if case .turnEnded = self { true } else { false }
    }
}
