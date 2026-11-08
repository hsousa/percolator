import Foundation
import Testing
@testable import PercolatorProtocol

@Suite(.timeLimit(.minutes(1))) struct AgentRunningTasksTests {
    let id = AgentID(host: HostID(rawValue: "h"), local: "a")

    @Test func roundTripsTheCount() throws {
        let agent = Agent(id: id, conversationID: nil, previousConversationIDs: [], runningTasks: 2)
        let decoded = try JSONDecoder().decode(Agent.self, from: JSONEncoder().encode(agent))
        #expect(decoded.runningTasks == 2)
    }

    @Test func aPayloadWithoutTheKeyDecodesAsNone() throws {
        let json = #"{"id":"h:a","previousConversationIDs":[]}"#
        let decoded = try JSONDecoder().decode(Agent.self, from: Data(json.utf8))
        #expect(decoded.runningTasks == nil)
    }

    @Test func aMalformedCountDecodesAsNoneInsteadOfFailingTheAgent() throws {
        let json = #"{"id":"h:a","previousConversationIDs":[],"runningTasks":"many"}"#
        let decoded = try JSONDecoder().decode(Agent.self, from: Data(json.utf8))
        #expect(decoded.runningTasks == nil)
    }

    @Test func noneIsNotEncoded() throws {
        let agent = Agent(id: id, conversationID: nil, previousConversationIDs: [])
        let json = try #require(String(data: JSONEncoder().encode(agent), encoding: .utf8))
        #expect(!json.contains("runningTasks"))
    }
}
