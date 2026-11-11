import Foundation
import Testing
@testable import PercolatorProtocol

/// `providers.check`, `agent.setProvider`, `ProviderInfo.unavailableKind`/`searchedPath` and `conversationStarted`
/// goldens (85, #457).
@Suite(.timeLimit(.minutes(1))) struct ProviderRecoveryWireTests {
    static let agent = AgentID(host: HostID(rawValue: "h"), local: "a")

    private func json(_ value: some Encodable) throws -> String {
        String(decoding: try PercolatorJSON.encoder().encode(value), as: UTF8.self)
    }

    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try PercolatorJSON.decoder().decode(T.self, from: Data(json.utf8))
    }

    @Test func checkRequestGolden() throws {
        let envelope = Envelope.request(id: 4, .providersCheck)
        let golden = #"{"id":4,"method":"providers.check","type":"req"}"#
        #expect(try json(envelope) == golden)
        #expect(try decode(Envelope.self, golden) == envelope)
    }

    @Test func checkAnswerGolden() throws {
        let info = ProviderInfo(id: .codex, displayName: "Codex", available: false, unavailableReason: "r", unavailableKind: .notFound, searchedPath: ["~/bin", "/usr/bin"])
        let envelope = Envelope.response(id: 4, .providers([info]))
        let text = try json(envelope)
        #expect(text.hasPrefix(#"{"id":4,"ok":true,"result":{"kind":"providers","value":[{"#))
        let value = try #require(
            ((try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])?["result"] as? [String: Any])?["value"] as? [[String: Any]])
        #expect(value.first?["searchedPath"] as? [String] == ["~/bin", "/usr/bin"])
        #expect(value.first?["unavailableKind"] as? String == "notFound")
        #expect(try decode(Envelope.self, text) == envelope)
    }

    @Test func setProviderGolden() throws {
        let envelope = Envelope.request(id: 5, .agentSetProvider(AgentSetProviderParams(agentID: Self.agent, provider: .codex)))
        let golden = #"{"id":5,"method":"agent.setProvider","params":{"agentID":"h:a","provider":"codex"},"type":"req"}"#
        #expect(try json(envelope) == golden)
        #expect(try decode(Envelope.self, golden) == envelope)
    }

    @Test func setProviderWithClearGolden() throws {
        let envelope = Envelope.request(id: 5, .agentSetProvider(AgentSetProviderParams(agentID: Self.agent, provider: .claude, clearConversation: true)))
        let golden = #"{"id":5,"method":"agent.setProvider","params":{"agentID":"h:a","clearConversation":true,"provider":"claude"},"type":"req"}"#
        #expect(try json(envelope) == golden)
        #expect(try decode(Envelope.self, golden) == envelope)
    }

    @Test(arguments: ProviderUnavailableKind.allCases)
    func everyKindRoundTrips(kind: ProviderUnavailableKind) throws {
        let info = ProviderInfo(id: .claude, displayName: "Claude", available: false, unavailableKind: kind)
        #expect(try decode(ProviderInfo.self, json(info)).unavailableKind == kind)
    }

    /// A newer peer's kind, or a wrong type, reads as no kind; the info still decodes.
    @Test(arguments: [#""quantum""#, "3", "null"])
    func unknownOrMalformedKindIsNil(raw: String) throws {
        let info = try decode(ProviderInfo.self, #"{"id":"claude","available":false,"unavailableKind":\#(raw)}"#)
        #expect(info.unavailableKind == nil)
        #expect(info.available == false)
    }

    @Test func malformedSearchedPathIsNil() throws {
        let info = try decode(ProviderInfo.self, #"{"id":"claude","searchedPath":"/usr/bin"}"#)
        #expect(info.searchedPath == nil)
    }

    @Test func olderInfoHasNeitherField() throws {
        let info = try decode(ProviderInfo.self, #"{"id":"claude","available":true}"#)
        #expect(info.unavailableKind == nil)
        #expect(info.searchedPath == nil)
    }

    @Test func conversationStartedRoundTrips() throws {
        let error = ProtocolError(code: .conversationStarted, message: "m")
        #expect(try json(error) == #"{"code":"conversationStarted","message":"m"}"#)
        #expect(try decode(ProtocolError.self, json(error)) == error)
    }
}

/// `HostSettings.binaryPaths` and the binary-path keys (85, #457).
@Suite(.timeLimit(.minutes(1))) struct HostBinaryPathWireTests {
    @Test func keysNameTheProvider() {
        #expect(HostSettingKey.binaryPath(.claude) == "claude.binaryPath")
        #expect(HostSettingKey.binaryPath(.codex) == "codex.binaryPath")
    }

    @Test func binaryPathsRoundTripAsAnObject() throws {
        let settings = HostSettings(autoName: .init(enabled: true, model: ["haiku"]), xcslotShims: true, binaryPaths: [.claude: "~/bin/claude"])
        let data = try PercolatorJSON.encoder().encode(settings)
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["binaryPaths"] as? [String: String] == ["claude": "~/bin/claude"])
        #expect(try PercolatorJSON.decoder().decode(HostSettings.self, from: data) == settings)
    }

    @Test func malformedOrMissingBinaryPathsIsNil() throws {
        let malformed = #"{"autoName":{"enabled":true,"model":[]},"xcslotShims":true,"binaryPaths":["claude","x"]}"#
        #expect(try PercolatorJSON.decoder().decode(HostSettings.self, from: Data(malformed.utf8)).binaryPaths == nil)
        let older = #"{"autoName":{"enabled":true,"model":[]},"xcslotShims":true}"#
        #expect(try PercolatorJSON.decoder().decode(HostSettings.self, from: Data(older.utf8)).binaryPaths == nil)
    }
}
