import Foundation
import Testing
@testable import PercolatorProtocol

/// Trust judged on a session's workspace (177, #1271): `project.trust`, `project.setTrust` and `project.trustFile` take an
/// optional `sessionID`; without it they read as before (the project root).
@Suite(.timeLimit(.minutes(1))) struct TrustSessionTargetWireTests {
    static let project = ProjectID(host: HostID(rawValue: "h"), local: "p")
    static let session = SessionID(host: HostID(rawValue: "h"), local: "s")

    static func json(_ envelope: Envelope) throws -> String {
        String(decoding: try PercolatorJSON.encoder().encode(envelope), as: UTF8.self)
    }

    @Test func aSessionTargetRoundTripsOnEachRequest() throws {
        let requests: [Request] = [
            .projectTrust(ProjectTrustTarget(projectID: Self.project, sessionID: Self.session)),
            .projectSetTrust(SetTrustParams(projectID: Self.project, hash: "x", sessionID: Self.session)),
            .projectTrustFile(TrustFileParams(projectID: Self.project, file: ".mcp.json", sessionID: Self.session)),
        ]
        for request in requests {
            let data = try PercolatorJSON.encoder().encode(Envelope.request(id: 1, request))
            #expect(try PercolatorJSON.decoder().decode(Envelope.self, from: data) == .request(id: 1, request))
        }
        #expect(try Self.json(.request(id: 1, requests[0]))
            == #"{"id":1,"method":"project.trust","params":{"projectID":"h:p","sessionID":"h:s"},"type":"req"}"#)
    }

    @Test func noSessionIsOmittedAndReadsAsTheRoot() throws {
        let envelope = Envelope.request(id: 1, .projectTrust(ProjectTrustTarget(projectID: Self.project)))
        #expect(try Self.json(envelope) == #"{"id":1,"method":"project.trust","params":{"projectID":"h:p"},"type":"req"}"#)
        let old = Data(#"{"id":2,"method":"project.setTrust","params":{"projectID":"h:p","hash":"x"},"type":"req"}"#.utf8)
        #expect(try PercolatorJSON.decoder().decode(Envelope.self, from: old) == .request(id: 2, .projectSetTrust(SetTrustParams(projectID: Self.project, hash: "x"))))
    }

    @Test func aMalformedSessionFailsTheRequest() {
        let bad = Data(#"{"id":1,"method":"project.trust","params":{"projectID":"h:p","sessionID":7},"type":"req"}"#.utf8)
        #expect(throws: (any Error).self) { try PercolatorJSON.decoder().decode(Envelope.self, from: bad) }
    }

    @Test func approvedClaudeFilesArePersistedButNeverOnTheWire() throws {
        let item = TrustItem(file: ".claude/settings.json", key: TrustItem.contentsKey, value: TrustItem.hashValue(hex: String(repeating: "a", count: 64), bytes: 2))
        let project = Project(id: Self.project, name: "p", path: "/p", isGitRepository: true, trustedClaudeFiles: [item])
        let wire = String(decoding: try PercolatorJSON.encoder().encode(project), as: UTF8.self)
        #expect(!wire.contains("trustedClaudeFiles"))
        let encoder = PercolatorJSON.encoder()
        encoder.userInfo[.persistsLegacyProjectSettings] = true
        let stored = try PercolatorJSON.decoder().decode(Project.self, from: encoder.encode(project))
        #expect(stored.trustedClaudeFiles == [item])
        let malformed = Data(#"{"id":"h:p","name":"p","path":"/p","isGitRepository":true,"trustedClaudeFiles":"x"}"#.utf8)
        #expect(try PercolatorJSON.decoder().decode(Project.self, from: malformed).trustedClaudeFiles == nil)
    }
}
