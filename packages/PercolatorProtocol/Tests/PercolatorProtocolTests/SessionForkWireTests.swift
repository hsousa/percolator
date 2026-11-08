import Foundation
import Testing
@testable import PercolatorProtocol

/// Fork from here wire (#147, protocol 50).
@Suite(.timeLimit(.minutes(1))) struct SessionForkWireTests {
    static let host = HostID(rawValue: "h")
    static let params = SessionForkParams(
        sessionID: SessionID(host: host, local: "s"), agentID: AgentID(host: host, local: "a"), messageID: "msg_1",
        workspace: .newWorktree(branch: "feature/x"), name: "main fork"
    )

    func roundTrip(_ envelope: Envelope) throws -> Envelope {
        try PercolatorJSON.decoder().decode(Envelope.self, from: PercolatorJSON.encoder().encode(envelope))
    }

    func encoded(_ value: some Encodable) throws -> String {
        String(decoding: try PercolatorJSON.encoder().encode(value), as: UTF8.self)
    }

    @Test(arguments: [ForkWorkspace.same, .newWorktree(branch: "feature/x")])
    func theRequestRoundTripsUnderItsMethod(workspace: ForkWorkspace) throws {
        var params = Self.params
        params.workspace = workspace
        let envelope = Envelope.request(id: 7, .sessionFork(params))
        #expect(try roundTrip(envelope) == envelope)
        #expect(Request.sessionFork(params).method == "session.fork")
        let json = try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(envelope)) as? [String: Any]
        #expect(json?["method"] as? String == "session.fork")
    }

    @Test func theWorkspaceEncodesAsATaggedObject() throws {
        #expect(try encoded(ForkWorkspace.same) == #"{"same":{}}"#)
        #expect(try encoded(ForkWorkspace.newWorktree(branch: "b")) == #"{"newWorktree":{"branch":"b"}}"#)
    }

    @Test func paramsMissingARequiredFieldAreRefused() {
        let json = #"{"sessionID":"h:s","agentID":"h:a","workspace":{"same":{}},"name":"n"}"#
        #expect(throws: (any Error).self) { try PercolatorJSON.decoder().decode(SessionForkParams.self, from: Data(json.utf8)) }
    }

    @Test func theAnswerIsTheCreateAnswer() throws {
        let session = Session(
            id: SessionID(host: Self.host, local: "f"), projectID: ProjectID(host: Self.host, local: "p"), name: "main fork",
            workspace: .root, status: .idle, agents: [], createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0)
        )
        let envelope = Envelope.response(id: 7, .sessionCreated(SessionCreated(session: session)))
        #expect(try roundTrip(envelope) == envelope)
    }

    @Test func anOldProviderInfoWithoutForkDecodesAsNoFork() throws {
        let info = try PercolatorJSON.decoder().decode(ProviderInfo.self, from: Data(#"{"id":"claude","available":true}"#.utf8))
        #expect(info.fork == false)
    }

    @Test(arguments: [false, true])
    func providerInfoCarriesFork(value: Bool) throws {
        let info = ProviderInfo(id: .claude, displayName: "Claude", available: true, fork: value)
        let decoded = try PercolatorJSON.decoder().decode(ProviderInfo.self, from: PercolatorJSON.encoder().encode(info))
        #expect(decoded.fork == value)
        #expect(decoded == info)
    }

    @Test func aWrongTypedForkFlagIsRefused() {
        #expect(throws: (any Error).self) {
            try PercolatorJSON.decoder().decode(ProviderInfo.self, from: Data(#"{"id":"claude","fork":"yes"}"#.utf8))
        }
    }

    @Test func forkPointNotFoundRoundTripsAndAnUnknownCodeStaysTolerant() throws {
        let error = ProtocolError(code: .forkPointNotFound, message: "gone")
        #expect(try PercolatorJSON.decoder().decode(ProtocolError.self, from: PercolatorJSON.encoder().encode(error)) == error)
        #expect(try encoded(ProtocolError.Code.forkPointNotFound) == #""forkPointNotFound""#)
        // A code this peer doesn't know (a newer one's) decodes as `internalError`, keeping the message.
        let unknown = Data(#"{"code":"forkPointFromTheFuture","message":"later"}"#.utf8)
        #expect(try PercolatorJSON.decoder().decode(ProtocolError.self, from: unknown) == ProtocolError(code: .internalError, message: "later"))
    }
}
