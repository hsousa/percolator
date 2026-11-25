import Foundation
import Testing

@testable import PercolatorProtocol

/// `Agent.modelProblem` and `HostSettings.unavailableModels` (135, #814).
@Suite(.timeLimit(.minutes(1))) struct ModelProblemWireTests {
    private let id = AgentID(host: HostID(rawValue: "h"), local: "a")

    private func json(_ value: some Encodable) throws -> String {
        String(decoding: try PercolatorJSON.encoder().encode(value), as: UTF8.self)
    }

    private func decode<T: Decodable>(_ type: T.Type, _ text: String) throws -> T {
        try PercolatorJSON.decoder().decode(type, from: Data(text.utf8))
    }

    @Test func theProblemIsPinnedByGoldenJSON() throws {
        let problem = AgentModelProblem(model: "claude-old-1", source: .projectShared)
        #expect(try json(problem) == #"{"model":"claude-old-1","source":"projectShared"}"#)
        #expect(try decode(AgentModelProblem.self, json(problem)) == problem)
        let cli = AgentModelProblem(model: nil, source: .cliDefault)
        #expect(try json(cli) == #"{"source":"cliDefault"}"#)
    }

    @Test(arguments: [
        ("agent", AgentModelProblem.Source.agent), ("projectUser", .projectUser), ("projectShared", .projectShared),
        ("globalAgent", .globalAgent), ("host", .host), ("cliDefault", .cliDefault),
    ])
    func everySourceRoundTrips(raw: String, source: AgentModelProblem.Source) throws {
        #expect(try decode(AgentModelProblem.self, #"{"source":"\#(raw)"}"#).source == source)
        #expect(try json(AgentModelProblem(model: "m", source: source)).contains(#""source":"\#(raw)""#))
    }

    @Test func anUnknownSourceDecodesAsUnknown() throws {
        #expect(try decode(AgentModelProblem.self, #"{"model":"m","source":"team"}"#) == AgentModelProblem(model: "m", source: .unknown))
    }

    @Test(arguments: [#"{"model":5,"source":"host"}"#, #"{"model":"","source":"host"}"#])
    func aMalformedOrBlankModelDecodesAsNone(text: String) throws {
        #expect(try decode(AgentModelProblem.self, text) == AgentModelProblem(model: nil, source: .host))
    }

    @Test func anAgentCarriesItAndOlderAgentsDecodeWithoutIt() throws {
        let agent = Agent(
            id: id, conversationID: nil, previousConversationIDs: [], modelProblem: AgentModelProblem(model: "m", source: .agent)
        )
        let text = try json(agent)
        #expect(text.contains(#""modelProblem":{"model":"m","source":"agent"}"#))
        #expect(try decode(Agent.self, text) == agent)
        #expect(try decode(Agent.self, #"{"id":"h:a","previousConversationIDs":[]}"#).modelProblem == nil)
        #expect(try !json(Agent(id: id, conversationID: nil, previousConversationIDs: [])).contains("modelProblem"))
    }

    @Test(arguments: [#""x""#, "5", #"{"model":"m"}"#, #"{"source":4}"#])
    func aMalformedProblemOnAnAgentDecodesAsNone(value: String) throws {
        let text = #"{"id":"h:a","previousConversationIDs":[],"modelProblem":\#(value)}"#
        #expect(try decode(Agent.self, text).modelProblem == nil)
    }

    @Test func hostSettingsCarryUnavailableModelsAndOlderOnesDecodeWithout() throws {
        var settings = HostSettings(autoName: .init(enabled: true, model: ["m"]), xcslotShims: true)
        settings.unavailableModels = [.claude: ["claude-old-1"]]
        let text = try json(settings)
        #expect(text.contains(#""unavailableModels":{"claude":["claude-old-1"]}"#))
        #expect(try decode(HostSettings.self, text) == settings)
        #expect(try decode(HostSettings.self, #"{"autoName":{"enabled":true,"model":["m"]},"xcslotShims":true}"#).unavailableModels == nil)
    }

    @Test(arguments: [#""x""#, "5", #"{"claude":"m"}"#, #"["m"]"#])
    func malformedUnavailableModelsDecodeAsNone(value: String) throws {
        let text = #"{"autoName":{"enabled":true,"model":["m"]},"xcslotShims":true,"unavailableModels":\#(value)}"#
        #expect(try decode(HostSettings.self, text).unavailableModels == nil)
    }
}
