import Foundation
import Testing
@testable import PercolatorProtocol

@Suite(.timeLimit(.minutes(1))) struct EnvelopeTests {
    static let host = HostID(rawValue: "studio")
    static let project = Project(id: ProjectID(host: host, local: "p1"), name: "snout", path: "/Users/me/snout", isGitRepository: true)

    func json(_ envelope: Envelope) throws -> String {
        String(decoding: try PercolatorJSON.encoder().encode(envelope), as: UTF8.self)
    }

    func roundTrip(_ envelope: Envelope) throws -> Envelope {
        try PercolatorJSON.decoder().decode(Envelope.self, from: PercolatorJSON.encoder().encode(envelope))
    }

    @Test func helloRequestGolden() throws {
        let envelope = Envelope.request(id: 1, .hello(Hello(protocolVersion: ProtocolVersion.current, clientKind: .mac)))
        #expect(try json(envelope) == #"{"id":1,"method":"hello","params":{"clientKind":"mac","protocolVersion":163},"type":"req"}"#)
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

    @Test func accountLoginRequestGolden() throws {
        let envelope = Envelope.request(id: 4, .accountLogin(AccountLoginParams(accountID: "work", isNewAccount: true)))
        #expect(try json(envelope) == #"{"id":4,"method":"account.login","params":{"accountID":"work","isNewAccount":true},"type":"req"}"#)
        #expect(try roundTrip(envelope) == envelope)
        // An older client's request without `isNewAccount` signs an existing account in.
        let older = #"{"id":4,"method":"account.login","params":{"accountID":"work"},"type":"req"}"#
        #expect(try PercolatorJSON.decoder().decode(Envelope.self, from: Data(older.utf8))
            == .request(id: 4, .accountLogin(AccountLoginParams(accountID: "work", isNewAccount: false))))
    }

    @Test func agentClearRequestRoundTripsAndAnswersWithAnAgent() throws {
        let agent = AgentID(host: Self.host, local: "a1")
        let envelope = Envelope.request(id: 9, .agentClear(AgentTarget(agentID: agent)))
        #expect(try json(envelope) == #"{"id":9,"method":"agent.clear","params":{"agentID":"studio:a1"},"type":"req"}"#)
        #expect(try roundTrip(envelope) == envelope)
        let answer = Envelope.response(id: 9, .agent(Agent(id: agent, conversationID: nil, previousConversationIDs: ["old"])))
        #expect(try roundTrip(answer) == answer)
    }

    @Test func conversationClearedEventGoldenAndTolerance() throws {
        let data = try PercolatorJSON.encoder().encode(AgentEvent.conversationCleared)
        #expect(String(decoding: data, as: UTF8.self) == #"{"type":"conversationCleared"}"#)
        #expect(try PercolatorJSON.decoder().decode(AgentEvent.self, from: data) == .conversationCleared)
        // A newer peer may add a payload: this build still reads the event.
        let withPayload = #"{"type":"conversationCleared","value":{"reason":"x"}}"#
        #expect(try PercolatorJSON.decoder().decode(AgentEvent.self, from: Data(withPayload.utf8)) == .conversationCleared)
        // A peer that predates the event sees an unknown type: it is kept verbatim as `.unrecognized`, never a decode failure.
        let future = #"{"type":"someFutureEvent"}"#
        guard case .unrecognized = try PercolatorJSON.decoder().decode(AgentEvent.self, from: Data(future.utf8)) else {
            Issue.record("expected unrecognized"); return
        }
        // And the stream envelope carrying it round-trips.
        let stream = Envelope.stream(AgentStreamEvent(agentID: AgentID(host: Self.host, local: "a1"), seq: 4, event: .conversationCleared))
        #expect(try roundTrip(stream) == stream)
    }

    @Test func accountLoginEventGoldens() throws {
        let needsCode = Envelope.event(SequencedEvent(seq: 5, event: .accountLoginNeedsCode(AccountTarget(accountID: "work"))))
        #expect(try json(needsCode) == #"{"event":"account.loginNeedsCode","payload":{"accountID":"work"},"seq":5,"type":"evt"}"#)
        #expect(try roundTrip(needsCode) == needsCode)

        let failed = Envelope.event(SequencedEvent(seq: 6, event: .accountLoginResult(AccountLoginResult(accountID: "work", ok: false, error: "Bad code"))))
        #expect(try json(failed) == #"{"event":"account.loginResult","payload":{"accountID":"work","error":"Bad code","ok":false},"seq":6,"type":"evt"}"#)
        #expect(try roundTrip(failed) == failed)

        let succeeded = Envelope.event(SequencedEvent(seq: 7, event: .accountLoginResult(AccountLoginResult(accountID: "work", ok: true))))
        #expect(try json(succeeded) == #"{"event":"account.loginResult","payload":{"accountID":"work","ok":true},"seq":7,"type":"evt"}"#)
        #expect(try roundTrip(succeeded) == succeeded)
    }

    @Test func welcomeAndArchiveRoundTrip() throws {
        let welcome = Welcome(protocolVersion: 1, daemonVersion: "0.1.0", hostID: Self.host, snapshot: Snapshot(projects: [Self.project], sessions: []), seq: 7)
        #expect(try roundTrip(.response(id: 1, .welcome(welcome))) == .response(id: 1, .welcome(welcome)))
        let archive = Envelope.request(id: 9, .sessionArchive(SessionArchiveParams(sessionID: SessionID(host: Self.host, local: "s1"), removeWorktree: true, force: false)))
        #expect(try roundTrip(archive) == archive)
    }

    @Test func unknownMethodFailsToDecode() {
        let data = Data(#"{"id":1,"method":"nope","params":{},"type":"req"}"#.utf8)
        // Its own error (#1142): the daemon answers it `unsupported`, not `invalidRequest`.
        #expect(throws: UnknownRequestMethod(method: "nope")) { try PercolatorJSON.decoder().decode(Envelope.self, from: data) }
    }

    @Test func unknownTypeFailsToDecode() {
        let data = Data(#"{"type":"zzz"}"#.utf8)
        #expect(throws: DecodingError.self) { try PercolatorJSON.decoder().decode(Envelope.self, from: data) }
    }

    @Test func sessionRenameRoundTrips() throws {
        let session = SessionID(host: HostID(rawValue: "studio"), local: "s1")
        let envelope = Envelope.request(id: 4, .sessionRename(SessionRenameParams(sessionID: session, name: "Fix It", branch: nil)))
        #expect(try json(envelope) == #"{"id":4,"method":"session.rename","params":{"name":"Fix It","sessionID":"studio:s1"},"type":"req"}"#)
        #expect(try roundTrip(envelope) == envelope)
        let both = Envelope.request(id: 5, .sessionRename(SessionRenameParams(sessionID: session, name: "n", branch: "feature/x")))
        #expect(try roundTrip(both) == both)
        let neither = Envelope.request(id: 6, .sessionRename(SessionRenameParams(sessionID: session)))
        #expect(try roundTrip(neither) == neither)
    }

    @Test func sessionCreateWithoutPromptStillDecodes() throws {
        let data = Data(#"{"projectID":"studio:p","name":"n"}"#.utf8)
        let params = try JSONDecoder().decode(SessionCreateParams.self, from: data)
        #expect(params.prompt == nil && params.autoName == nil && params.accountID == nil && params.workspace == nil)
    }

    @Test func sessionCreateWithPromptAndAutoNameRoundTrips() throws {
        let params = SessionCreateParams(
            projectID: Self.project.id, name: "Fix it", workspace: .existingBranch(name: "feature/x"), accountID: "work", prompt: "Fix it now", autoName: true
        )
        let envelope = Envelope.request(id: 7, .sessionCreate(params))
        #expect(try roundTrip(envelope) == envelope)
        let decoded = try JSONDecoder().decode(SessionCreateParams.self, from: JSONEncoder().encode(params))
        #expect(decoded.prompt == "Fix it now" && decoded.autoName == true && decoded.accountID == "work")
    }

    @Test func sessionCreatedCarriesThePromptError() throws {
        let created = SessionCreated(session: WireSurfaceTests.session, promptError: ProtocolError(code: .accountUnavailable, message: "gone"))
        let decoded = try JSONDecoder().decode(SessionCreated.self, from: JSONEncoder().encode(created))
        #expect(decoded == created)
        let envelope = Envelope.response(id: 8, .sessionCreated(created))
        #expect(try roundTrip(envelope) == envelope)
    }

    @Test func sessionCreatedWithoutPromptErrorDecodes() throws {
        let created = SessionCreated(session: WireSurfaceTests.session)
        let data = try JSONEncoder().encode(created)
        #expect(!String(decoding: data, as: UTF8.self).contains("promptError"))
        #expect(try JSONDecoder().decode(SessionCreated.self, from: data).promptError == nil)
    }

    @Test func existingBranchRequestRoundTrips() throws {
        let request = WorkspaceRequest.existingBranch(name: "feature/x")
        #expect(try JSONDecoder().decode(WorkspaceRequest.self, from: JSONEncoder().encode(request)) == request)
        let older = WorkspaceRequest.newWorktree(branch: nil, baseRef: nil)
        #expect(try JSONDecoder().decode(WorkspaceRequest.self, from: JSONEncoder().encode(older)) == older)
    }

    @Test func sessionWithoutNamePendingDecodesAsNil() throws {
        var session = WireSurfaceTests.session
        session.namePending = nil
        let data = try JSONEncoder().encode(session)
        #expect(!String(decoding: data, as: UTF8.self).contains("namePending"))
        #expect(try JSONDecoder().decode(Session.self, from: data).namePending == nil)
        session.namePending = true
        #expect(try JSONDecoder().decode(Session.self, from: JSONEncoder().encode(session)).namePending == true)
    }

    @Test func sessionRetitleIsOptionalAndRoundTrips() throws {
        var session = WireSurfaceTests.session
        session.retitle = nil
        let data = try JSONEncoder().encode(session)
        #expect(!String(decoding: data, as: UTF8.self).contains("retitle"))
        #expect(try JSONDecoder().decode(Session.self, from: data).retitle == nil)
        let retitle = Retitle(turnsLeft: 3, renameBranch: true, prompt: "/ptr:issue 217")
        session.retitle = retitle
        #expect(try JSONDecoder().decode(Session.self, from: JSONEncoder().encode(session)).retitle == retitle)
    }

    /// A wrong-shaped marker (a newer or broken writer) costs only the marker, never the session.
    @Test func aMalformedRetitleDecodesAsNilWithoutLosingTheSession() throws {
        var json = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(WireSurfaceTests.session)) as? [String: Any])
        for bad: Any in [["turnsLeft": "three", "renameBranch": true, "prompt": "p"], "x", 3] {
            json["retitle"] = bad
            let decoded = try JSONDecoder().decode(Session.self, from: JSONSerialization.data(withJSONObject: json))
            #expect(decoded.retitle == nil)
            #expect(decoded.name == WireSurfaceTests.session.name)
        }
    }

    @Test func retitleWireKeysArePinned() throws {
        let data = try PercolatorJSON.encoder().encode(Retitle(turnsLeft: 2, renameBranch: false, prompt: "p"))
        #expect(String(decoding: data, as: UTF8.self) == #"{"prompt":"p","renameBranch":false,"turnsLeft":2}"#)
    }

    @Test func projectBranchesRoundTrips() throws {
        let request = Envelope.request(id: 9, .projectBranches(ProjectBranchesParams(projectID: Self.project.id)))
        #expect(try json(request) == #"{"id":9,"method":"project.branches","params":{"projectID":"studio:p1"},"type":"req"}"#)
        #expect(try roundTrip(request) == request)
        let branches = ProjectBranches(
            branches: [BranchInfo(name: "main", checkedOutIn: "/Users/me/snout"), BranchInfo(name: "feature/x")], defaultBase: "HEAD"
        )
        let response = Envelope.response(id: 9, .branches(branches))
        #expect(try roundTrip(response) == response)
        let empty = Envelope.response(id: 10, .branches(ProjectBranches(branches: [], defaultBase: "main")))
        #expect(try roundTrip(empty) == empty)
    }

    @Test func newErrorCodesRoundTripAndAnOlderPeerReadsThemAsInternal() throws {
        for code in [ProtocolError.Code.branchExists, .branchCheckedOut] {
            let envelope = Envelope.response(id: 1, .failure(ProtocolError(code: code, message: "m")))
            #expect(try roundTrip(envelope) == envelope)
        }
        let unknown = Data(#"{"code":"somethingNew","message":"m"}"#.utf8)
        #expect(try JSONDecoder().decode(ProtocolError.self, from: unknown).code == .internalError)
    }
}

@Suite(.timeLimit(.minutes(1))) struct WelcomeCompatibilityTests {
    @Test func welcomeWithoutSeqDecodesAsZero() throws {
        let json = #"{"protocolVersion":1,"daemonVersion":"0.1.0","hostID":"h","snapshot":{"projects":[],"sessions":[]}}"#
        let welcome = try PercolatorJSON.decoder().decode(Welcome.self, from: Data(json.utf8))
        #expect(welcome.seq == 0)
        #expect(welcome.epoch == nil)
    }

    @Test func welcomeEpochRoundTripsAndIsOmittedWhenNil() throws {
        let host = HostID(rawValue: "h")
        let snapshot = Snapshot(projects: [], sessions: [])
        let withEpoch = Welcome(protocolVersion: 1, daemonVersion: "0.1.0", hostID: host, snapshot: snapshot, seq: 3, epoch: "run-1")
        let data = try PercolatorJSON.encoder().encode(withEpoch)
        #expect(String(decoding: data, as: UTF8.self).contains(#""epoch":"run-1""#))
        #expect(try PercolatorJSON.decoder().decode(Welcome.self, from: data) == withEpoch)
        let without = Welcome(protocolVersion: 1, daemonVersion: "0.1.0", hostID: host, snapshot: snapshot, seq: 3)
        #expect(!String(decoding: try PercolatorJSON.encoder().encode(without), as: UTF8.self).contains("epoch"))
    }
}

@Suite(.timeLimit(.minutes(1))) struct WelcomeRoutesTests {
    @Test func routesRoundTripAndAreOmittedWhenNil() throws {
        let host = HostID(rawValue: "h")
        let snapshot = Snapshot(projects: [], sessions: [])
        let with = Welcome(protocolVersion: 19, daemonVersion: "0.1.0", hostID: host, snapshot: snapshot, seq: 3, routes: ["ws://192.168.1.5:7000"])
        let data = try PercolatorJSON.encoder().encode(with)
        #expect(try PercolatorJSON.decoder().decode(Welcome.self, from: data) == with)
        #expect(try PercolatorJSON.decoder().decode(Welcome.self, from: data).routes == ["ws://192.168.1.5:7000"])
        let without = Welcome(protocolVersion: 19, daemonVersion: "0.1.0", hostID: host, snapshot: snapshot, seq: 3)
        #expect(!String(decoding: try PercolatorJSON.encoder().encode(without), as: UTF8.self).contains("routes"))
    }

    @Test func welcomeWithoutRoutesDecodesAsNil() throws {
        let json = #"{"protocolVersion":18,"daemonVersion":"0.1.0","hostID":"h","snapshot":{"projects":[],"sessions":[]},"seq":1}"#
        #expect(try PercolatorJSON.decoder().decode(Welcome.self, from: Data(json.utf8)).routes == nil)
    }
}

@Suite(.timeLimit(.minutes(1))) struct TerminalEnvelopeTests {
    static let host = HostID(rawValue: "studio")
    static let terminal = TerminalID(host: host, local: "t1")
    static let session = SessionID(host: host, local: "s1")
    static let info = TerminalInfo(
        id: terminal, name: "zsh", command: nil, cwd: "/w", state: .running, createdAt: Date(timeIntervalSince1970: 1_792_000_000)
    )
    static let infoJSON = #"{"createdAt":"2026-10-14T17:46:40.000Z","cwd":"/w","id":"studio:t1","name":"zsh","state":"running"}"#

    func json(_ envelope: Envelope) throws -> String {
        String(decoding: try PercolatorJSON.encoder().encode(envelope), as: UTF8.self)
    }

    func check(_ envelope: Envelope, _ expected: String) throws {
        #expect(try json(envelope) == expected)
        #expect(try PercolatorJSON.decoder().decode(Envelope.self, from: Data(expected.utf8)) == envelope)
    }

    @Test func requestGoldens() throws {
        try check(.request(id: 1, .terminalOpen(TerminalOpenParams(sessionID: Self.session, preset: "dev", cols: 80, rows: 24))),
                  #"{"id":1,"method":"terminal.open","params":{"cols":80,"preset":"dev","rows":24,"sessionID":"studio:s1"},"type":"req"}"#)
        try check(.request(id: 2, .terminalClose(TerminalTarget(terminalID: Self.terminal))),
                  #"{"id":2,"method":"terminal.close","params":{"terminalID":"studio:t1"},"type":"req"}"#)
        try check(.request(id: 3, .terminalResize(TerminalResizeParams(terminalID: Self.terminal, cols: 100, rows: 30))),
                  #"{"id":3,"method":"terminal.resize","params":{"cols":100,"rows":30,"terminalID":"studio:t1"},"type":"req"}"#)
        try check(.request(id: 4, .terminalSubscribe(TerminalSubscribeParams(terminalID: Self.terminal, streamID: 9))),
                  #"{"id":4,"method":"terminal.subscribe","params":{"streamID":9,"terminalID":"studio:t1"},"type":"req"}"#)
        try check(.request(id: 5, .terminalUnsubscribe(TerminalTarget(terminalID: Self.terminal))),
                  #"{"id":5,"method":"terminal.unsubscribe","params":{"terminalID":"studio:t1"},"type":"req"}"#)
    }

    @Test func responseGoldens() throws {
        try check(.response(id: 6, .terminal(Self.info)),
                  #"{"id":6,"ok":true,"result":{"kind":"terminal","value":\#(Self.infoJSON)},"type":"res"}"#)
        let subscription = TerminalSubscription(terminalID: Self.terminal, streamID: 9, replayStart: 0, replayEnd: 42, cols: 80, rows: 24, info: Self.info)
        try check(.response(id: 7, .terminalStream(subscription)),
                  #"{"id":7,"ok":true,"result":{"kind":"terminalStream","value":{"cols":80,"info":\#(Self.infoJSON),"replayEnd":42,"replayStart":0,"rows":24,"streamID":9,"terminalID":"studio:t1"}},"type":"res"}"#)
    }

    @Test func noticeGolden() throws {
        try check(.terminalNotice(TerminalNotice(terminalID: Self.terminal, streamID: 9, kind: .inputDropped)),
                  #"{"payload":"inputDropped","stream":9,"terminal":"studio:t1","type":"tnote"}"#)
    }
}
