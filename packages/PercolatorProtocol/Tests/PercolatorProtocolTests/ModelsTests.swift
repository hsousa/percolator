import Foundation
import Testing
@testable import PercolatorProtocol

@Suite struct ModelsTests {
    static let host = HostID(rawValue: "studio")
    static let date = Date(timeIntervalSince1970: 1_792_000_000)

    @Test func projectGoldenJSON() throws {
        let project = Project(id: ProjectID(host: Self.host, local: "p1"), name: "snout", path: "/Users/me/snout", isGitRepository: true)
        let json = String(decoding: try PercolatorJSON.encoder().encode(project), as: UTF8.self)
        #expect(json == #"{"id":"studio:p1","isGitRepository":true,"name":"snout","path":"/Users/me/snout"}"#)
    }

    @Test func workspaceGoldenJSON() throws {
        let encoder = PercolatorJSON.encoder()
        #expect(String(decoding: try encoder.encode(Workspace.root), as: UTF8.self) == #"{"root":{}}"#)
        let worktree = Workspace.worktree(path: "/w/fix", branch: "hugo/fix", baseRef: "HEAD", owned: true)
        #expect(String(decoding: try encoder.encode(worktree), as: UTF8.self)
            == #"{"worktree":{"baseRef":"HEAD","branch":"hugo/fix","owned":true,"path":"/w/fix"}}"#)
    }

    @Test func sessionRoundTrips() throws {
        let session = Session(
            id: SessionID(host: Self.host, local: "s1"),
            projectID: ProjectID(host: Self.host, local: "p1"),
            name: "fix-sync",
            workspace: .worktree(path: "/w/fix-sync", branch: "fix-sync", baseRef: nil, owned: false),
            status: .idle,
            agents: [Agent(id: AgentID(host: Self.host, local: "a1"), claudeSessionID: "c1", previousClaudeSessionIDs: ["c0"])],
            createdAt: Self.date,
            lastActivityAt: Self.date
        )
        let data = try PercolatorJSON.encoder().encode(session)
        #expect(try PercolatorJSON.decoder().decode(Session.self, from: data) == session)
        #expect(String(decoding: data, as: UTF8.self).contains(#""createdAt":"2026-10-14T17:46:40Z""#))
        #expect(String(decoding: data, as: UTF8.self).contains(#""terminals":[]"#))
    }

    @Test func sessionWithoutTerminalsDecodesAsEmpty() throws {
        let json = #"{"agents":[],"createdAt":"2026-10-14T17:46:40Z","id":"studio:s1","lastActivityAt":"2026-10-14T17:46:40Z","name":"n","projectID":"studio:p1","status":"idle","workspace":{"root":{}}}"#
        let session = try PercolatorJSON.decoder().decode(Session.self, from: Data(json.utf8))
        #expect(session.terminals.isEmpty)
    }

    @Test func sessionWithTerminalsRoundTrips() throws {
        let info = TerminalInfo(id: TerminalID(host: Self.host, local: "t1"), name: "zsh", command: nil, cwd: "/w", createdAt: Self.date)
        let session = Session(
            id: SessionID(host: Self.host, local: "s1"), projectID: ProjectID(host: Self.host, local: "p1"), name: "n",
            workspace: .root, status: .idle, agents: [], terminals: [info], createdAt: Self.date, lastActivityAt: Self.date
        )
        #expect(try PercolatorJSON.decoder().decode(Session.self, from: PercolatorJSON.encoder().encode(session)) == session)
    }
}

@Test func unknownErrorCodeDecodesAsInternalError() throws {
    let json = Data(#"{"code":"from-the-future","message":"m"}"#.utf8)
    let error = try PercolatorJSON.decoder().decode(ProtocolError.self, from: json)
    #expect(error == ProtocolError(code: .internalError, message: "m"))
    let known = try PercolatorJSON.encoder().encode(ProtocolError(code: .gitFailed, message: "m"))
    #expect(String(decoding: known, as: UTF8.self) == #"{"code":"gitFailed","message":"m"}"#)
}
