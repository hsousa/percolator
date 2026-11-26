import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// Fork (#147) helpers: the recorded `transcript-interrupt-then-deny` Claude transcript installed as a session's
/// conversation (the fake `claude` writes none).
extension ManagerFixture {
    static let forkSourceID = "00000000-0000-4000-8000-0000000000f0"
    static let middleReply = "msg_011Cg6XT8Ykh5nna55ntQAhe"
    static let lastReply = "msg_011Cg6XTccxGtDJuywmcELpB"
    static let laterPrompt = "What file did I ask you to touch earlier? 5 words."

    /// Where Claude keeps `conversationID`'s transcript for a session working in `workspace`.
    func transcriptURL(for conversationID: String, workspace: URL) -> URL {
        claudeHome.appending(path: "projects", directoryHint: .isDirectory)
            .appending(path: ClaudeTranscripts.folderName(forWorkspace: workspace), directoryHint: .isDirectory)
            .appending(path: "\(conversationID).jsonl")
    }

    /// The session's working directory (project root or worktree).
    func workspaceURL(of session: Session) async throws -> URL {
        let project = try #require(await store.project(session.projectID))
        return session.workspace(in: project)
    }

    /// Points `session`'s first agent at the recorded fixture as `conversationID` (in its workspace's folder).
    func installForkSource(_ session: Session, conversationID: String = forkSourceID, data: Data? = nil) async throws {
        let url = transcriptURL(for: conversationID, workspace: try await workspaceURL(of: session))
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try (data ?? Data(contentsOf: ClaudeFixtures.url("transcript-interrupt-then-deny"))).write(to: url)
        try await store.updateSession(session.id) { $0.agents[0].conversationID = conversationID }
    }

    /// The source transcript's turns as the store holds them (#869: a fork's history is the store's copy of the
    /// source's rows): needs `make(recordConversations: true)`.
    func recordForkSourceRows(_ session: Session, then more: [AgentEvent] = []) {
        for event in ConversationRetentionTests.twoTurns() + more { agents.hub.publish(event, for: session.agents[0].id) }
    }

    func fork(
        _ session: Session, at messageID: String = middleReply, workspace: ForkWorkspace = .same, name: String = "forked"
    ) async throws -> SessionCreated {
        try await manager.forkSession(SessionForkParams(
            sessionID: session.id, agentID: session.agents[0].id, messageID: messageID, workspace: workspace, name: name
        ))
    }

    /// The assistant message ids and user texts of `agent`'s conversation as a subscriber gets it.
    func conversationShape(of agent: AgentID) async throws -> (replies: [String], prompts: [String]) {
        let (snapshot, _) = try await agents.subscribe(agent)
        var replies: [String] = [], prompts: [String] = []
        for item in snapshot.conversation.items {
            switch item {
            case .assistant(let message): replies.append(message.id)
            case .user(let message): prompts.append(message.text)
            default: break
            }
        }
        return (replies, prompts)
    }
}

/// The `ProtocolError` code `body` throws, nil when it succeeds or throws something else.
func forkErrorCode(_ body: () async throws -> some Any) async -> ProtocolError.Code? {
    do { _ = try await body(); return nil } catch let error as ProtocolError { return error.code } catch { return nil }
}
