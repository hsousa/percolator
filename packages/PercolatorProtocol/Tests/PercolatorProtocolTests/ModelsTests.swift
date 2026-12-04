import Foundation
import Testing
@testable import PercolatorProtocol

@Suite(.timeLimit(.minutes(1))) struct ModelsTests {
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
            agents: [Agent(id: AgentID(host: Self.host, local: "a1"), conversationID: "c1", previousConversationIDs: ["c0"])],
            createdAt: Self.date,
            lastActivityAt: Self.date
        )
        let data = try PercolatorJSON.encoder().encode(session)
        #expect(try PercolatorJSON.decoder().decode(Session.self, from: data) == session)
        #expect(String(decoding: data, as: UTF8.self).contains(#""createdAt":"2026-10-14T17:46:40.000Z""#))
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
    @Test func projectTrustGoldenJSONAndOlderFilesDecode() throws {
        let trusted = Project(id: ProjectID(host: Self.host, local: "p1"), name: "snout", path: "/s", isGitRepository: true, trustedConfigHash: "abc")
        let json = String(decoding: try PercolatorJSON.encoder().encode(trusted), as: UTF8.self)
        #expect(json == #"{"id":"studio:p1","isGitRepository":true,"name":"snout","path":"/s","trustedConfigHash":"abc"}"#)
        // A project.json from before trust existed.
        let old = try PercolatorJSON.decoder().decode(Project.self, from: Data(#"{"id":"studio:p1","isGitRepository":true,"name":"snout","path":"/s"}"#.utf8))
        #expect(old.trustedConfigHash == nil)
    }

    @Test func trustMessagesRoundTripAndHaveAPinnedShape() throws {
        let status = ProjectTrustStatus(
            projectID: ProjectID(host: Self.host, local: "p1"), state: .changed, hash: "h",
            items: [TrustItem(file: ".percolator.json", key: "terminals.build.command", value: "make")]
        )
        let encoder = PercolatorJSON.encoder()
        #expect(String(decoding: try encoder.encode(status), as: UTF8.self)
            == #"{"hash":"h","items":[{"file":".percolator.json","key":"terminals.build.command","value":"make"}],"projectID":"studio:p1","state":"changed"}"#)
        for envelope in [
            Envelope.request(id: 1, .projectTrust(ProjectTrustTarget(projectID: status.projectID))),
            .request(id: 2, .projectSetTrust(SetTrustParams(projectID: status.projectID, hash: "h"))),
            .request(id: 3, .projectSetTrust(SetTrustParams(projectID: status.projectID, hash: nil))),
            .response(id: 1, .projectTrust(status)),
        ] {
            let data = try encoder.encode(envelope)
            #expect(try PercolatorJSON.decoder().decode(Envelope.self, from: data) == envelope)
        }
        #expect(try PercolatorJSON.decoder().decode(TrustState.self, from: Data(#""from-the-future""#.utf8)) == .untrusted)
    }

    @Test func previewWorkspaceMessagesRoundTripAndHaveAPinnedShape() throws {
        let projectID = ProjectID(host: Self.host, local: "p1")
        let encoder = PercolatorJSON.encoder()
        let preview = WorkspacePreview(kind: .worktree, branch: "percolator/fix-bug-2", directoryName: "fix-bug-2")
        #expect(String(decoding: try encoder.encode(preview), as: UTF8.self)
            == #"{"branch":"percolator/fix-bug-2","directoryName":"fix-bug-2","kind":"worktree"}"#)
        #expect(String(decoding: try encoder.encode(WorkspacePreview(kind: .root)), as: UTF8.self) == #"{"kind":"root"}"#)
        for envelope in [
            Envelope.request(id: 1, .sessionPreviewWorkspace(SessionPreviewParams(projectID: projectID, name: "fix bug", workspace: nil))),
            .request(id: 2, .sessionPreviewWorkspace(SessionPreviewParams(projectID: projectID, name: "", workspace: .newWorktree(branch: "b", baseRef: nil)))),
            .response(id: 1, .workspacePreview(preview)),
            .response(id: 2, .workspacePreview(WorkspacePreview(kind: .root))),
        ] {
            let data = try encoder.encode(envelope)
            #expect(try PercolatorJSON.decoder().decode(Envelope.self, from: data) == envelope)
        }
    }

    @Test func workspacePreviewWithoutNameAndAutoNamedDecodes() throws {
        let preview = try PercolatorJSON.decoder().decode(WorkspacePreview.self, from: Data(#"{"kind":"worktree","branch":"b","directoryName":"d"}"#.utf8))
        #expect(preview.name == nil && preview.autoNamed == nil)
        let full = WorkspacePreview(kind: .worktree, branch: "b", directoryName: "d", name: "Fix it", autoNamed: true)
        #expect(try PercolatorJSON.decoder().decode(WorkspacePreview.self, from: PercolatorJSON.encoder().encode(full)) == full)
    }

    @Test func sessionPreviewParamsWithoutPromptDecodes() throws {
        let params = try PercolatorJSON.decoder().decode(SessionPreviewParams.self, from: Data(#"{"projectID":"h:p","name":"n"}"#.utf8))
        #expect(params.prompt == nil && params.workspace == nil)
        let full = SessionPreviewParams(projectID: params.projectID, name: "n", workspace: .existingBranch(name: "b"), prompt: "p")
        #expect(try PercolatorJSON.decoder().decode(SessionPreviewParams.self, from: PercolatorJSON.encoder().encode(full)) == full)
    }

    @Test func workspacePreviewDecodesWithUnknownExtraFields() throws {
        let preview = try PercolatorJSON.decoder().decode(
            WorkspacePreview.self, from: Data(#"{"kind":"worktree","branch":"b","directoryName":"d","baseRef":"main","future":{"x":1}}"#.utf8)
        )
        #expect(preview == WorkspacePreview(kind: .worktree, branch: "b", directoryName: "d"))
        // A newer daemon's result with a field this client doesn't know yet.
        let sent = Envelope.response(id: 3, .workspacePreview(WorkspacePreview(kind: .root)))
        let json = String(decoding: try PercolatorJSON.encoder().encode(sent), as: UTF8.self)
        #expect(json.contains(#""kind":"root""#))
        let withExtra = json.replacingOccurrences(of: #""kind":"root""#, with: #""extra":true,"kind":"root""#)
        #expect(try PercolatorJSON.decoder().decode(Envelope.self, from: Data(withExtra.utf8)) == sent)
    }

    @Test func olderStateDecodesWithDefaultsForV7Fields() throws {
        // A sessions.json entry and a project.json from before unread and tint existed.
        let session = try PercolatorJSON.decoder().decode(Session.self, from: Data(
            #"{"agents":[{"id":"studio:a1","previousConversationIDs":[]}],"createdAt":"2026-10-14T17:46:40Z","id":"studio:s1","lastActivityAt":"2026-10-14T17:46:40Z","name":"n","projectID":"studio:p1","status":"idle","terminals":[{"command":null,"createdAt":"2026-10-14T17:46:40Z","cwd":"/w","id":"studio:t1","name":"zsh","state":"running"}],"workspace":{"root":{}}}"#.utf8
        ))
        #expect(session.unread == false)
        let project = try PercolatorJSON.decoder().decode(Project.self, from: Data(#"{"id":"studio:p1","isGitRepository":true,"name":"snout","path":"/s"}"#.utf8))
        #expect(project.tint == nil)
    }

    @Test func v7FieldsRoundTrip() throws {
        let session = Session(
            id: SessionID(host: Self.host, local: "s1"), projectID: ProjectID(host: Self.host, local: "p1"), name: "n",
            workspace: .root, status: .idle,
            agents: [Agent(id: AgentID(host: Self.host, local: "a1"), conversationID: "c1", previousConversationIDs: [])],
            terminals: [], createdAt: Self.date, lastActivityAt: Self.date, unread: true
        )
        #expect(try PercolatorJSON.decoder().decode(Session.self, from: PercolatorJSON.encoder().encode(session)) == session)
        let project = Project(id: ProjectID(host: Self.host, local: "p1"), name: "n", path: "/", isGitRepository: false)
        #expect(try PercolatorJSON.decoder().decode(Project.self, from: PercolatorJSON.encoder().encode(project)) == project)
    }

    /// 142 (#997): an older store's retired agent and terminal keys are ignored and never written back.
    @Test func retiredTerminalModeKeysDecodeAndAreDropped() throws {
        func keys(_ value: some Encodable) throws -> Set<String> {
            Set((try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any] ?? [:]).keys)
        }
        let agent = try PercolatorJSON.decoder().decode(
            Agent.self, from: Data(#"{"id":"studio:a1","conversationID":"c1","mode":"terminal","previousConversationIDs":[]}"#.utf8))
        #expect(agent.conversationID == "c1")
        #expect(try !keys(agent).contains("mode"))
        let terminal = try PercolatorJSON.decoder().decode(TerminalInfo.self, from: Data(
            #"{"agentID":"studio:a1","createdAt":"2026-10-14T17:46:40Z","cwd":"/w","id":"studio:t1","name":"claude","state":"running"}"#.utf8))
        #expect(terminal.name == "claude")
        #expect(try !keys(terminal).contains("agentID"))
    }

    @Test func agentTurnIsOptionalTolerantAndRoundTrips() throws {
        let decoder = PercolatorJSON.decoder()
        let old = try decoder.decode(Agent.self, from: Data(#"{"id":"studio:a1","previousConversationIDs":[]}"#.utf8))
        #expect(old.turn == nil)
        let newer = try decoder.decode(Agent.self, from: Data(#"{"id":"studio:a1","turn":"thinking","previousConversationIDs":[]}"#.utf8))
        #expect(newer.turn == nil)
        let waiting = Agent(id: AgentID(host: Self.host, local: "a1"), conversationID: nil, previousConversationIDs: [], turn: .waiting)
        #expect(try decoder.decode(Agent.self, from: PercolatorJSON.encoder().encode(waiting)) == waiting)
    }

    @Test func agentDecodesLegacyConversationKeys() throws {
        let json = #"{"id":"studio:a1","claudeSessionID":"c1","previousClaudeSessionIDs":["c0"]}"#
        let agent = try PercolatorJSON.decoder().decode(Agent.self, from: Data(json.utf8))
        #expect(agent.conversationID == "c1")
        #expect(agent.previousConversationIDs == ["c0"])
    }

    @Test func agentEncodesOnlyNeutralConversationKeys() throws {
        let agent = Agent(id: AgentID(host: Self.host, local: "a1"), conversationID: "c1", previousConversationIDs: ["c0"])
        let data = try PercolatorJSON.encoder().encode(agent)
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["conversationID"] as? String == "c1")
        #expect(object["previousConversationIDs"] as? [String] == ["c0"])
        #expect(object["claudeSessionID"] == nil)
        #expect(object["previousClaudeSessionIDs"] == nil)
    }

    @Test func agentNeutralKeysWinOverLegacy() throws {
        let json = #"{"id":"studio:a1","conversationID":"new","claudeSessionID":"old","previousConversationIDs":["n0"],"previousClaudeSessionIDs":["o0"]}"#
        let agent = try PercolatorJSON.decoder().decode(Agent.self, from: Data(json.utf8))
        #expect(agent.conversationID == "new")
        #expect(agent.previousConversationIDs == ["n0"])
    }

    @Test func agentWithNeitherConversationKeyDecodesEmpty() throws {
        let agent = try PercolatorJSON.decoder().decode(Agent.self, from: Data(#"{"id":"studio:a1"}"#.utf8))
        #expect(agent.conversationID == nil)
        #expect(agent.previousConversationIDs.isEmpty)
    }

    @Test func agentMixesANeutralKeyWithTheOtherLegacyKey() throws {
        let decoder = PercolatorJSON.decoder()
        let newID = try decoder.decode(Agent.self, from: Data(#"{"id":"studio:a1","conversationID":"n","previousClaudeSessionIDs":["o0"]}"#.utf8))
        #expect(newID.conversationID == "n")
        #expect(newID.previousConversationIDs == ["o0"])
        let newList = try decoder.decode(Agent.self, from: Data(#"{"id":"studio:a1","claudeSessionID":"o","previousConversationIDs":["n0"]}"#.utf8))
        #expect(newList.conversationID == "o")
        #expect(newList.previousConversationIDs == ["n0"])
    }

    @Test func agentExplicitNullNeutralKeyFallsBackToLegacy() throws {
        let json = #"{"id":"studio:a1","conversationID":null,"claudeSessionID":"o","previousConversationIDs":null,"previousClaudeSessionIDs":["o0"]}"#
        let agent = try PercolatorJSON.decoder().decode(Agent.self, from: Data(json.utf8))
        #expect(agent.conversationID == "o")
        #expect(agent.previousConversationIDs == ["o0"])
    }

    @Test func agentWrongTypedNeutralKeyThrowsRatherThanFallingBack() {
        let decoder = PercolatorJSON.decoder()
        #expect(throws: DecodingError.self) {
            try decoder.decode(Agent.self, from: Data(#"{"id":"studio:a1","conversationID":5,"claudeSessionID":"o"}"#.utf8))
        }
        #expect(throws: DecodingError.self) {
            try decoder.decode(Agent.self, from: Data(#"{"id":"studio:a1","previousConversationIDs":"x","previousClaudeSessionIDs":["o0"]}"#.utf8))
        }
    }
}

@Test(.timeLimit(.minutes(1))) func unknownErrorCodeDecodesAsInternalError() throws {
    let json = Data(#"{"code":"from-the-future","message":"m"}"#.utf8)
    let error = try PercolatorJSON.decoder().decode(ProtocolError.self, from: json)
    #expect(error == ProtocolError(code: .internalError, message: "m"))
    let known = try PercolatorJSON.encoder().encode(ProtocolError(code: .gitFailed, message: "m"))
    #expect(String(decoding: known, as: UTF8.self) == #"{"code":"gitFailed","message":"m"}"#)

}
