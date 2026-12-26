import Foundation
@testable import PercolatorProtocol

/// Version 242's message field pins (#1610): 241's plus the turn a window starts inside.
extension WireSurfaceTests {
    static let messageFieldSurfaces242: [String: [String]] = messageFieldSurfaces241.merging([
        "ConversationSnapshot": ["agentID", "conversation", "cutTurn", "firstIndex", "hasMore", "seq"],
        "AgentHistoryPage": ["agentID", "cutTurn", "firstIndex", "hasMore", "items", "toolResults"],
        "CutTurn": ["prompt", "resultIndex"],
    ]) { $1 }

    static func messageFields242() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        let cut = ConversationWireTests.cut
        return try [
            "ConversationSnapshot": keys(ConversationSnapshot(agentID: agent, conversation: Conversation(cutTurn: cut), seq: 0)),
            "AgentHistoryPage": keys(AgentHistoryPage(agentID: agent, firstIndex: 0, items: [], toolResults: [:], hasMore: true, cutTurn: cut)),
            "CutTurn": keys(cut),
        ]
    }
}
