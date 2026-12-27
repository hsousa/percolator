import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// A session's name follows into its agents' Claude transcripts (#835): on rename, and after each turn when the transcript
/// (written only once the agent ran) doesn't say it yet.
@Suite(.timeLimit(.minutes(1))) struct ConversationTitleTests {
    static let conversation = "00000000-0000-4000-8000-0000000000aa"

    private static func seeded(_ f: ManagerFixture) async throws -> (Session, URL) {
        let root = try await f.rootSession(named: "Fix Things")
        let session = try await f.store.updateSession(root.id) { $0.agents[0].conversationID = conversation }
        let url = f.transcriptURL(for: conversation)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{\"type\":\"user\"}\n".utf8).write(to: url)
        return (session, url)
    }

    @Test func aRenameWritesTheNameIntoTheTranscript() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let (session, url) = try await Self.seeded(f)
        _ = try await f.manager.renameSession(SessionRenameParams(sessionID: session.id, name: "Queue Row Actions"))
        #expect(ClaudeTranscriptTitle.latest(in: url) == "Queue Row Actions")
        // A branch-only rename leaves it alone.
        let lines = try String(contentsOf: url, encoding: .utf8)
        _ = try? await f.manager.renameSession(SessionRenameParams(sessionID: session.id, branch: "other"))
        #expect(try String(contentsOf: url, encoding: .utf8) == lines)
    }

    /// #1634: a workspace's name is its project's.
    @Test func aProjectRenameRetitlesItsWorkspacesChats() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let (session, url) = try await Self.seeded(f)
        _ = try await f.store.updateProject(session.projectID) { $0.workspaceSessionID = session.id }
        _ = try await f.manager.renameProject(ProjectRenameParams(projectID: session.projectID, name: "Beta"))
        #expect(ClaudeTranscriptTitle.latest(in: url) == "Beta")
    }

    @Test func aSettledTurnWritesAMissingTitleOnce() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let (session, url) = try await Self.seeded(f)
        let agent = session.agents[0].id
        await f.manager.turnSettled(agent, session: session.id, succeeded: true)
        #expect(ClaudeTranscriptTitle.latest(in: url) == "Fix Things")
        let once = try String(contentsOf: url, encoding: .utf8)
        await f.manager.turnSettled(agent, session: session.id, succeeded: true)
        #expect(try String(contentsOf: url, encoding: .utf8) == once)
    }

    @Test func noTranscriptYetWritesNothing() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let root = try await f.rootSession(named: "Fix Things")
        let session = try await f.store.updateSession(root.id) { $0.agents[0].conversationID = Self.conversation }
        _ = try await f.manager.renameSession(SessionRenameParams(sessionID: session.id, name: "Queue Row Actions"))
        #expect(!FileManager.default.fileExists(atPath: f.transcriptURL(for: Self.conversation).path))
    }
}
