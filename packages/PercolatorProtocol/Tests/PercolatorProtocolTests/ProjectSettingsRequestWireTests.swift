import Foundation
@testable import PercolatorProtocol
import Testing

/// `project.settings` (#1382): an agent's own project's settings, read or written into one layer.
@Suite(.timeLimit(.minutes(1)))
struct ProjectSettingsRequestWireTests {
    private let session = SessionID(host: HostID(rawValue: "h"), local: "s")

    private func json(_ envelope: Envelope) throws -> String {
        String(decoding: try PercolatorJSON.encoder().encode(envelope), as: UTF8.self)
    }

    private func decoded(_ text: String) throws -> Envelope {
        try PercolatorJSON.decoder().decode(Envelope.self, from: Data(text.utf8))
    }

    @Test func aWriteEncodesItsChangesByConfigKey() throws {
        let request = Request.projectSettings(ProjectSettingsParams(
            sessionID: session, changes: [.setupWait: .set(.bool(true)), .setupCopy: .remove], shared: true))
        #expect(request.method == "project.settings")
        let text = try json(.request(id: 1, request))
        #expect(text == #"{"id":1,"method":"project.settings","params":{"changes":{"worktrees.setup.copy":{"remove":true},"worktrees.setup.wait":{"set":true}},"sessionID":"h:s","shared":true},"type":"req"}"#)
        #expect(try decoded(text) == .request(id: 1, request))
    }

    @Test func aReadSendsOnlyTheSession() throws {
        let text = try json(.request(id: 2, .projectSettings(ProjectSettingsParams(sessionID: session))))
        #expect(text == #"{"id":2,"method":"project.settings","params":{"sessionID":"h:s"},"type":"req"}"#)
    }

    @Test func anUnknownKeyOrAMalformedChangeFailsTheRequest() {
        #expect(throws: (any Error).self) {
            try decoded(#"{"id":3,"method":"project.settings","params":{"changes":{"nope":{"remove":true}},"sessionID":"h:s"},"type":"req"}"#)
        }
        #expect(throws: (any Error).self) {
            try decoded(##"{"id":4,"method":"project.settings","params":{"changes":{"appearance.tint":{"set":"#FF0000","remove":true}},"sessionID":"h:s"},"type":"req"}"##)
        }
        #expect(throws: (any Error).self) {
            try decoded(#"{"id":5,"method":"project.settings","params":{"sessionID":"bad"},"type":"req"}"#)
        }
    }

    @Test func olderPeersAreRefusedLocally() {
        #expect(!ProtocolFeature.isSupported(method: "project.settings", byPeer: 195))
        #expect(ProtocolFeature.isSupported(method: "project.settings", byPeer: 196))
    }
}
