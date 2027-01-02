import Foundation
import Testing
@testable import PercolatorCore

/// What each provider reads of its own conversation store (#1728): ids, folders and dates.
@Suite(.timeLimit(.minutes(1))) struct StoredConversationsTests {
    private func inTemp(_ body: (URL) throws -> Void) throws {
        let temp = try TempDir()
        defer { temp.remove() }
        try body(temp.url)
    }

    private func read(_ provider: some AgentProvider, _ home: URL) -> [StoredConversation] {
        provider.storedConversations(in: home) { _ in true }.sorted { $0.id < $1.id }
    }

    // MARK: Claude

    @Test func claudeAnswersTheFolderAConversationStartedIn() throws {
        try inTemp { home in
            try ConversationStores.claude(home, id: "a", folder: "/h/Code/app", days: 3)
            try ConversationStores.claude(home, id: "b", folder: "/h/Code/a \"b\" é", days: 4)
            #expect(read(ClaudeProvider(), home) == [
                StoredConversation(id: "a", folder: "/h/Code/app", lastUsed: ConversationStores.date(3)),
                StoredConversation(id: "b", folder: "/h/Code/a \"b\" é", lastUsed: ConversationStores.date(4)),
            ])
        }
    }

    /// A long first line (a pasted picture) is read past, and a last line may lack its newline.
    @Test func claudeReadsPastLongLines() throws {
        try inTemp { home in
            let long = #"{"type":"queue-operation","content":"\#(String(repeating: "x", count: 300_000))"}"#
            let url = try ConversationStores.claude(home, id: "a", folder: "/h/app", lines: [long])
            let line = Data(#"{"cwd":"/h/app","sessionId":"a","type":"user"}"#.utf8)
            try (Data(contentsOf: url) + line).write(to: url)
            #expect(read(ClaudeProvider(), home).map(\.folder) == ["/h/app"])
        }
    }

    @Test func claudeLeavesOutWhatIsNotAConversation() throws {
        try inTemp { home in
            try ConversationStores.claude(home, id: "subagent", folder: "/h/app", sidechain: true)
            // `--output-format stream-json`, saved there by something else.
            try ConversationStores.claude(home, id: "output", folder: "/h/app", lines: [#"{"type":"system","subtype":"init","cwd":"/h/app","session_id":"x"}"#])
            try ConversationStores.claude(home, id: "empty", folder: "/h/app", lines: [])
            try ConversationStores.claude(home, id: "changed", folder: "/h/app", lines: [#"{"cwd":{"path":"/h/app"},"sessionId":"x"}"#, "not json"])
            let real = try ConversationStores.claude(home.appending(path: "elsewhere"), id: "real", folder: "/h/app")
            try FileManager.default.createSymbolicLink(at: home.appending(path: "projects/-h-app/linked.jsonl"), withDestinationURL: real)
            try Data("x".utf8).write(to: home.appending(path: "projects/file"))
            #expect(read(ClaudeProvider(), home).isEmpty)
            #expect(read(ClaudeProvider(), home.appending(path: "missing")).isEmpty)
        }
    }

    @Test func anUnreadableStoreAnswersNothing() throws {
        try inTemp { home in
            let claude = try ConversationStores.claude(home, id: "a", folder: "/h/app")
            let codex = try ConversationStores.rollout(home, id: "b", folder: "/h/app")
            for url in [claude, codex] { try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: url.path) }
            #expect(read(ClaudeProvider(), home).isEmpty && read(CodexProvider(), home).isEmpty)
        }
    }

    // MARK: Codex

    @Test func codexReadsItsThreadDatabase() throws {
        try inTemp { home in
            try ConversationStores.threads(home, [.init(id: "old", folder: "/h/old")], version: 4)
            try ConversationStores.threads(home, [
                .init(id: "a", folder: "/h/app", days: 2), .init(id: "b", folder: "/h/web", days: 3, source: "exec"),
                .init(id: "c", folder: "/h/app", source: #"{"subagent":{"other":"review"}}"#),
                .init(id: "d", folder: "/h/web", days: 4, source: #"{"custom":"chatgpt"}"#),
                .init(id: "e", folder: "/h/app", source: #"{"internal":"memory"}"#),
            ], version: 12)
            // In the database already.
            try ConversationStores.rollout(home, id: "a", folder: "/h/app")
            #expect(read(CodexProvider(), home) == [
                StoredConversation(id: "a", folder: "/h/app", lastUsed: ConversationStores.date(2)),
                StoredConversation(id: "b", folder: "/h/web", lastUsed: ConversationStores.date(3)),
                StoredConversation(id: "d", folder: "/h/web", lastUsed: ConversationStores.date(4)),
            ])
        }
    }

    /// A store that may be a link into a guarded folder is asked about before it is opened, piece by piece.
    @Test func nothingIsReadPastARefusal() throws {
        try inTemp { home in
            try ConversationStores.claude(home, id: "a", folder: "/h/app", slug: "open")
            try ConversationStores.claude(home, id: "b", folder: "/h/web", slug: "closed")
            #expect(ClaudeProvider().storedConversations(in: home) { $0.lastPathComponent != "closed" }.map(\.id) == ["a"])
            #expect(ClaudeProvider().storedConversations(in: home) { $0.lastPathComponent != "projects" }.isEmpty)
            try ConversationStores.threads(home, [.init(id: "x", folder: "/h/x")])
            try ConversationStores.rollout(home, id: "c", folder: "/h/app")
            #expect(CodexProvider().storedConversations(in: home) { $0.pathExtension != "sqlite" }.map(\.id) == ["c"])
            #expect(CodexProvider().storedConversations(in: home) { !["sqlite", ""].contains($0.pathExtension) }.isEmpty)
        }
    }

    /// No database, one with another schema, or one that isn't one: the rollouts say it.
    @Test(arguments: ["none", "changed", "broken", "empty"]) func codexFallsBackToRollouts(database: String) throws {
        try inTemp { home in
            switch database {
            case "changed": try ConversationStores.threads(home, [.init(id: "x", folder: "/h/x")], folderColumn: "workdir")
            case "broken": try Data("nonsense".utf8).write(to: home.appending(path: "state_5.sqlite"))
            case "empty": try ConversationStores.threads(home, [])
            default: break
            }
            try ConversationStores.rollout(home, id: "a", folder: "/h/app", days: 2)
            try ConversationStores.rollout(home, id: "b", folder: "/h/web", days: 3, in: "archived_sessions")
            try ConversationStores.rollout(home, id: "c", folder: "/h/app", source: #"{"subagent":"review"}"#)
            try ConversationStores.rollout(home, id: "d", folder: "/h/app", source: "null")
            try ConversationStores.rollout(home, id: "f", folder: "/h/web", source: #"{"custom":"chatgpt"}"#)
            try ConversationStores.rollout(home, id: "e", folder: "/h/app", line: #"{"id":"e","instructions":"an older format"}"#)
            #expect(read(CodexProvider(), home) == [
                StoredConversation(id: "a", folder: "/h/app", lastUsed: ConversationStores.date(2)),
                StoredConversation(id: "b", folder: "/h/web", lastUsed: ConversationStores.date(3)),
                StoredConversation(id: "d", folder: "/h/app", lastUsed: ConversationStores.date(1)),
                StoredConversation(id: "f", folder: "/h/web", lastUsed: ConversationStores.date(1)),
            ])
        }
    }
}
