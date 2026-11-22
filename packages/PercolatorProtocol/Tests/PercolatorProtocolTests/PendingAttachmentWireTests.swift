import Foundation
import Testing
@testable import PercolatorProtocol

/// #907 (ADR 0021): attachments staged under a client-minted core agent id before `session.create`.
@Suite(.timeLimit(.minutes(1))) struct PendingAttachmentWireTests {
    static let host = HostID(rawValue: "h")
    static let project = ProjectID(host: host, local: "p")
    static let other = ProjectID(host: host, local: "q")
    static let agent = AgentID(host: host, local: "6F9619FF-8B86-D011-B42D-00C04FC964FF")
    static let id = AttachmentID(rawValue: String(repeating: "ab", count: 32))!

    func encode(_ value: some Encodable) throws -> String {
        String(decoding: try PercolatorJSON.encoder().encode(value), as: UTF8.self)
    }

    func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try PercolatorJSON.decoder().decode(type, from: Data(json.utf8))
    }

    @Test func beginWithAProjectIsPinnedAndWithoutOneUnchanged() throws {
        let pending = AttachmentBeginParams(agentID: Self.agent, name: "a.png", mimeType: "image/png", size: 3, projectID: Self.project)
        let json = #"{"agentID":"h:6F9619FF-8B86-D011-B42D-00C04FC964FF","mimeType":"image/png","name":"a.png","projectID":"h:p","size":3}"#
        #expect(try encode(pending) == json)
        #expect(try decode(AttachmentBeginParams.self, json) == pending)
        let plain = AttachmentBeginParams(agentID: Self.agent, name: "a.png", mimeType: "image/png", size: 3)
        #expect(try encode(plain) == #"{"agentID":"h:6F9619FF-8B86-D011-B42D-00C04FC964FF","mimeType":"image/png","name":"a.png","size":3}"#)
        #expect(try decode(AttachmentBeginParams.self, encode(plain)).projectID == nil)
    }

    @Test func createCarriesTheMintedIDAndAttachments() throws {
        let params = SessionCreateParams(
            projectID: Self.project, name: "", workspace: nil, prompt: "p", agentID: Self.agent,
            attachments: [PromptAttachment(number: 1, id: Self.id)])
        let json = try encode(params)
        #expect(json.contains(#""agentID":"h:6F9619FF-8B86-D011-B42D-00C04FC964FF""#))
        #expect(json.contains(#""attachments":[{"id":"\#(Self.id)","number":1}]"#))
        #expect(try decode(SessionCreateParams.self, json) == params)
        let older = try decode(SessionCreateParams.self, #"{"name":"n","projectID":"h:p"}"#)
        #expect(older.agentID == nil && older.attachments == nil)
        #expect(try encode(older) == #"{"name":"n","projectID":"h:p"}"#)
    }

    /// A request is strict: malformed pending fields fail it rather than creating a session without its files.
    @Test func malformedCreateFieldsFailTheRequest() {
        #expect(throws: (any Error).self) { try decode(SessionCreateParams.self, #"{"name":"n","projectID":"h:p","agentID":3}"#) }
        #expect(throws: (any Error).self) { try decode(SessionCreateParams.self, #"{"name":"n","projectID":"h:p","attachments":"x"}"#) }
        #expect(throws: (any Error).self) {
            try decode(SessionCreateParams.self, #"{"name":"n","projectID":"h:p","attachments":[{"number":"1"}]}"#)
        }
    }

    @Test func movePendingIsPinnedByGoldenJSON() throws {
        let request = Request.attachmentMovePending(
            AttachmentMovePendingParams(agentID: Self.agent, fromProjectID: Self.project, toProjectID: Self.other))
        let envelope = Envelope.request(id: 4, request)
        let json = try encode(envelope)
        #expect(json == #"{"id":4,"method":"attachment.movePending","params":{"agentID":"h:6F9619FF-8B86-D011-B42D-00C04FC964FF","fromProjectID":"h:p","toProjectID":"h:q"},"type":"req"}"#)
        #expect(try decode(Envelope.self, json) == envelope)
        #expect(request.method == "attachment.movePending")
    }

    @Test func discardPendingIsPinnedByGoldenJSON() throws {
        let request = Request.attachmentDiscardPending(AttachmentDiscardPendingParams(projectID: Self.project, agentID: Self.agent))
        let envelope = Envelope.request(id: 5, request)
        let json = try encode(envelope)
        #expect(json == #"{"id":5,"method":"attachment.discardPending","params":{"agentID":"h:6F9619FF-8B86-D011-B42D-00C04FC964FF","projectID":"h:p"},"type":"req"}"#)
        #expect(try decode(Envelope.self, json) == envelope)
    }

    @Test func pendingParamsWithoutTheirIDsFailToDecode() {
        #expect(throws: (any Error).self) { try decode(AttachmentMovePendingParams.self, #"{"agentID":"h:a","fromProjectID":"h:p"}"#) }
        #expect(throws: (any Error).self) { try decode(AttachmentDiscardPendingParams.self, #"{"projectID":"h:p"}"#) }
    }
}
