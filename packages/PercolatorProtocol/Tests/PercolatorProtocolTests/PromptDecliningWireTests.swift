import Foundation
import Testing
@testable import PercolatorProtocol

/// `agent.prompt`'s `declining` (137, #930).
@Suite(.timeLimit(.minutes(1))) struct PromptDecliningWireTests {
    private let agent = AgentID(host: HostID(rawValue: "h"), local: "a")

    @Test func decliningRoundTripsAndIsOmittedWhenNil() throws {
        let plain = AgentPromptParams(agentID: agent, text: "t")
        let encoded = try PercolatorJSON.encoder().encode(plain)
        #expect(String(decoding: encoded, as: UTF8.self) == #"{"agentID":"h:a","text":"t"}"#)
        #expect(try PercolatorJSON.decoder().decode(AgentPromptParams.self, from: encoded) == plain)
        let declining = AgentPromptParams(agentID: agent, text: "t", declining: "r1")
        let data = try PercolatorJSON.encoder().encode(declining)
        #expect(String(decoding: data, as: UTF8.self) == #"{"agentID":"h:a","declining":"r1","text":"t"}"#)
        #expect(try PercolatorJSON.decoder().decode(AgentPromptParams.self, from: data) == declining)
    }
}
