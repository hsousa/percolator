import Foundation
import Testing
@testable import PercolatorProtocol

@Suite struct EnvelopeTests {
    static let host = HostID(rawValue: "studio")
    static let project = Project(id: ProjectID(host: host, local: "p1"), name: "snout", path: "/Users/me/snout", isGitRepository: true)

    func json(_ envelope: Envelope) throws -> String {
        String(decoding: try PercolatorJSON.encoder().encode(envelope), as: UTF8.self)
    }

    func roundTrip(_ envelope: Envelope) throws -> Envelope {
        try PercolatorJSON.decoder().decode(Envelope.self, from: PercolatorJSON.encoder().encode(envelope))
    }

    @Test func helloRequestGolden() throws {
        let envelope = Envelope.request(id: 1, .hello(Hello(protocolVersion: 1, clientKind: .mac)))
        #expect(try json(envelope) == #"{"id":1,"method":"hello","params":{"clientKind":"mac","protocolVersion":1},"type":"req"}"#)
        #expect(try roundTrip(envelope) == envelope)
    }

    @Test func sessionCreateRequestGolden() throws {
        let params = SessionCreateParams(projectID: Self.project.id, name: "fix-sync", workspace: .newWorktree(branch: "fix-sync", baseRef: "main"))
        let envelope = Envelope.request(id: 2, .sessionCreate(params))
        #expect(try json(envelope)
            == #"{"id":2,"method":"session.create","params":{"name":"fix-sync","projectID":"studio:p1","workspace":{"newWorktree":{"baseRef":"main","branch":"fix-sync"}}},"type":"req"}"#)
        #expect(try roundTrip(envelope) == envelope)
    }

    @Test func failureResponseGolden() throws {
        let envelope = Envelope.response(id: 7, .failure(ProtocolError(code: .notFound, message: "No such session")))
        #expect(try json(envelope) == #"{"error":{"code":"notFound","message":"No such session"},"id":7,"ok":false,"type":"res"}"#)
        #expect(try roundTrip(envelope) == envelope)
    }

    @Test func projectResponseGolden() throws {
        let envelope = Envelope.response(id: 3, .project(Self.project))
        #expect(try json(envelope)
            == #"{"id":3,"ok":true,"result":{"kind":"project","value":{"id":"studio:p1","isGitRepository":true,"name":"snout","path":"/Users/me/snout"}},"type":"res"}"#)
        #expect(try roundTrip(envelope) == envelope)
    }

    @Test func eventGolden() throws {
        let envelope = Envelope.event(SequencedEvent(seq: 3, event: .projectUpserted(Self.project)))
        #expect(try json(envelope)
            == #"{"event":"project.upserted","payload":{"id":"studio:p1","isGitRepository":true,"name":"snout","path":"/Users/me/snout"},"seq":3,"type":"evt"}"#)
        #expect(try roundTrip(envelope) == envelope)
    }

    @Test func welcomeAndArchiveRoundTrip() throws {
        let welcome = Welcome(protocolVersion: 1, daemonVersion: "0.1.0", hostID: Self.host, snapshot: Snapshot(projects: [Self.project], sessions: []), seq: 7)
        #expect(try roundTrip(.response(id: 1, .welcome(welcome))) == .response(id: 1, .welcome(welcome)))
        let archive = Envelope.request(id: 9, .sessionArchive(SessionArchiveParams(sessionID: SessionID(host: Self.host, local: "s1"), removeWorktree: true, force: false)))
        #expect(try roundTrip(archive) == archive)
    }

    @Test func unknownMethodFailsToDecode() {
        let data = Data(#"{"id":1,"method":"nope","params":{},"type":"req"}"#.utf8)
        #expect(throws: DecodingError.self) { try PercolatorJSON.decoder().decode(Envelope.self, from: data) }
    }

    @Test func unknownTypeFailsToDecode() {
        let data = Data(#"{"type":"zzz"}"#.utf8)
        #expect(throws: DecodingError.self) { try PercolatorJSON.decoder().decode(Envelope.self, from: data) }
    }
}

@Suite struct WelcomeCompatibilityTests {
    @Test func welcomeWithoutSeqDecodesAsZero() throws {
        let json = #"{"protocolVersion":1,"daemonVersion":"0.1.0","hostID":"h","snapshot":{"projects":[],"sessions":[]}}"#
        let welcome = try PercolatorJSON.decoder().decode(Welcome.self, from: Data(json.utf8))
        #expect(welcome.seq == 0)
    }
}
