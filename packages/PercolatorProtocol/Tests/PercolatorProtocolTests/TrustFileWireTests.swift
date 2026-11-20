import Foundation
import Testing
@testable import PercolatorProtocol

@Suite(.timeLimit(.minutes(1))) struct TrustFileWireTests {
    static let project = ProjectID(host: HostID(rawValue: "h"), local: "p")

    private func encoded(_ envelope: Envelope) throws -> String {
        String(decoding: try PercolatorJSON.encoder().encode(envelope), as: UTF8.self)
    }

    private func decoded(_ json: String) throws -> Envelope {
        try PercolatorJSON.decoder().decode(Envelope.self, from: Data(json.utf8))
    }

    @Test func requestIsPinnedByGoldenJSON() throws {
        let envelope = Envelope.request(id: 3, .projectTrustFile(TrustFileParams(projectID: Self.project, file: ".mcp.json")))
        let json = try encoded(envelope)
        #expect(json == #"{"id":3,"method":"project.trustFile","params":{"file":".mcp.json","projectID":"h:p"},"type":"req"}"#)
        #expect(try decoded(json) == envelope)
    }

    @Test func answerIsPinnedByGoldenJSON() throws {
        let file = TrustFile(
            file: ".claude/settings.json",
            current: TrustFileVersion(exists: true, text: "{}"),
            approved: TrustFileVersion(exists: true, unshownReason: "too large to show")
        )
        let envelope = Envelope.response(id: 3, .trustFile(file))
        let json = try encoded(envelope)
        #expect(json == #"{"id":3,"ok":true,"result":{"kind":"trustFile","value":{"approved":{"exists":true,"unshownReason":"too large to show"},"current":{"exists":true,"text":"{}"},"file":".claude/settings.json"}},"type":"res"}"#)
        #expect(try decoded(json) == envelope)
    }

    @Test func anUnknownApprovedVersionIsOmitted() throws {
        let json = try encoded(.response(id: 3, .trustFile(TrustFile(file: ".mcp.json", current: .absent, approved: nil))))
        #expect(json == #"{"id":3,"ok":true,"result":{"kind":"trustFile","value":{"current":{"exists":false},"file":".mcp.json"}},"type":"res"}"#)
    }

    @Test func malformedOptionalFieldsReadAsUnknown() throws {
        let json = #"{"id":3,"ok":true,"result":{"kind":"trustFile","value":{"approved":7,"current":{"exists":"yes","text":1,"unshownReason":[]},"file":".mcp.json"}},"type":"res"}"#
        #expect(try decoded(json) == .response(id: 3, .trustFile(TrustFile(file: ".mcp.json", current: .absent, approved: nil))))
    }

    @Test func anAnswerWithoutCurrentFails() {
        let json = #"{"id":3,"ok":true,"result":{"kind":"trustFile","value":{"file":".mcp.json"}},"type":"res"}"#
        #expect(throws: (any Error).self) { try decoded(json) }
    }

    @Test func onlyTheContentsOfAClaudeProjectFileIsAFileItem() {
        #expect(TrustItem(file: ".mcp.json", key: "contents", value: "v").isClaudeFile)
        #expect(TrustItem(file: ".claude/settings.json", key: "contents", value: "v").isClaudeFile)
        #expect(!TrustItem(file: ".percolator.json", key: "contents", value: "v").isClaudeFile)
        #expect(!TrustItem(file: ".mcp.json", key: "env.X", value: "v").isClaudeFile)
    }

    @Test func aHashedValueParsesBackToItsHashAndSize() throws {
        let hex = String(repeating: "0f", count: 32)
        let value = TrustItem.hashValue(hex: hex, bytes: 600)
        #expect(value == "sha256:\(hex) (600 bytes)")
        let parsed = try #require(TrustItem(file: ".mcp.json", key: "contents", value: value).contentHash)
        #expect(parsed.hex == hex && parsed.bytes == 600)
    }

    @Test(arguments: [
        "not a regular file", "sha256:short (3 bytes)", "sha256:\(String(repeating: "0F", count: 32)) (3 bytes)",
        "sha256:\(String(repeating: "0f", count: 32)) (x bytes)", "sha256:\(String(repeating: "0f", count: 32))",
        "sha256:../../\(String(repeating: "0", count: 58)) (3 bytes)",
    ])
    func anythingElseHasNoContentHash(value: String) {
        #expect(TrustItem(file: ".mcp.json", key: "contents", value: value).contentHash == nil)
    }
}
