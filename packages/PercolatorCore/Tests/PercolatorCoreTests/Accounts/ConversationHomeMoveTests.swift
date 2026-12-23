import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// ADR 0054: the startup move of known conversations out of the person's real `~/.codex` / `~/.claude`.
@Suite(.timeLimit(.minutes(1))) struct ConversationHomeMoveTests {
    private let fm = FileManager.default
    private static let codexID = "01a2476a-6879-7973-8371-c10ec889fca5"
    private static let claudeID = "6b12bed0-0000-4000-8000-000000000001"

    private func write(_ text: String, to url: URL) throws {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func read(_ url: URL) -> String? { (try? Data(contentsOf: url)).map { String(decoding: $0, as: UTF8.self) } }

    private func rollout(_ id: String, under root: URL, day: String = "2026/12/05") -> URL {
        root.appending(path: "sessions/\(day)/rollout-2026-12-05T18-14-46-\(id).jsonl")
    }

    // MARK: Moving files

    @Test func aCodexRolloutMovesKeepingItsDatedPathAndOthersStay() throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        let home = f.base.appending(path: "system-codex")
        let other = "01a2476a-0000-7000-8000-000000000000"
        try write("mine", to: rollout(Self.codexID, under: f.sharedCodex))
        try write("theirs", to: rollout(other, under: f.sharedCodex))
        let archived = f.sharedCodex.appending(path: "archived_sessions/rollout-2026-11-01T10-00-00-\(Self.codexID).jsonl")
        try write("old", to: archived)

        let outcome = ConversationHomeMove.run(
            [.init(conversationID: Self.codexID, provider: .codex, home: home)], realCodex: f.sharedCodex, realClaude: f.shared)

        #expect(outcome == .init(moved: 2, skipped: 0, failed: 0))
        #expect(read(rollout(Self.codexID, under: home)) == "mine")
        #expect(read(home.appending(path: "archived_sessions/rollout-2026-11-01T10-00-00-\(Self.codexID).jsonl")) == "old")
        #expect(!fm.fileExists(atPath: rollout(Self.codexID, under: f.sharedCodex).path))
        #expect(!fm.fileExists(atPath: archived.path))
        #expect(read(rollout(other, under: f.sharedCodex)) == "theirs", "a conversation Percolator doesn't know stays")
    }

    /// Codex compresses rollouts (`.jsonl.zst`); they move like plain ones, other files with the id don't.
    @Test func aCompressedCodexRolloutMovesToo() throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        let home = f.base.appending(path: "system-codex")
        let compressed = f.sharedCodex.appending(path: "sessions/2026/12/08/rollout-2026-12-08T10-01-06-\(Self.codexID).jsonl.zst")
        let stray = f.sharedCodex.appending(path: "sessions/2026/12/08/rollout-2026-12-08T10-01-06-\(Self.codexID).txt")
        try write("zst", to: compressed)
        try write("stray", to: stray)

        let outcome = ConversationHomeMove.run(
            [.init(conversationID: Self.codexID, provider: .codex, home: home)], realCodex: f.sharedCodex, realClaude: f.shared)

        #expect(outcome == .init(moved: 1, skipped: 0, failed: 0))
        #expect(read(home.appending(path: "sessions/2026/12/08/rollout-2026-12-08T10-01-06-\(Self.codexID).jsonl.zst")) == "zst")
        #expect(!fm.fileExists(atPath: compressed.path))
        #expect(read(stray) == "stray")
    }

    @Test func aClaudeTranscriptMovesWithItsSidecarsIntoTheSameFolder() throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        let config = f.base.appending(path: "system-claude/config")
        let folder = "-Users-me-Code-app"
        let source = f.shared.appending(path: "projects/\(folder)")
        try write("transcript", to: source.appending(path: "\(Self.claudeID).jsonl"))
        try write("sub", to: source.appending(path: "\(Self.claudeID)/subagents/agent-1.jsonl"))
        try write("v1", to: f.shared.appending(path: "file-history/\(Self.claudeID)/abc@v1"))
        try write("other", to: source.appending(path: "11111111-1111-4111-8111-111111111111.jsonl"))

        let outcome = ConversationHomeMove.run(
            [.init(conversationID: Self.claudeID, provider: .claude, home: config)], realCodex: f.sharedCodex, realClaude: f.shared)

        #expect(outcome == .init(moved: 3, skipped: 0, failed: 0))
        #expect(read(config.appending(path: "projects/\(folder)/\(Self.claudeID).jsonl")) == "transcript")
        #expect(read(config.appending(path: "projects/\(folder)/\(Self.claudeID)/subagents/agent-1.jsonl")) == "sub")
        #expect(read(config.appending(path: "file-history/\(Self.claudeID)/abc@v1")) == "v1")
        #expect(!fm.fileExists(atPath: source.appending(path: "\(Self.claudeID).jsonl").path))
        #expect(fm.fileExists(atPath: source.appending(path: "11111111-1111-4111-8111-111111111111.jsonl").path))
    }

    @Test func anExistingTargetIsNeverOverwrittenAndItsSourceStays() throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        let home = f.base.appending(path: "system-codex")
        try write("real", to: rollout(Self.codexID, under: f.sharedCodex))
        try write("already", to: rollout(Self.codexID, under: home))

        let outcome = ConversationHomeMove.run(
            [.init(conversationID: Self.codexID, provider: .codex, home: home)], realCodex: f.sharedCodex, realClaude: f.shared)

        #expect(outcome == .init(moved: 0, skipped: 1, failed: 0))
        #expect(read(rollout(Self.codexID, under: home)) == "already")
        #expect(read(rollout(Self.codexID, under: f.sharedCodex)) == "real")
    }

    @Test func aMissingSourceOrRealHomeIsNothingToDo() throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        let items: [ConversationHomeMove.Item] = [
            .init(conversationID: Self.codexID, provider: .codex, home: f.base.appending(path: "c")),
            .init(conversationID: Self.claudeID, provider: .claude, home: f.base.appending(path: "d")),
        ]
        #expect(ConversationHomeMove.run(items, realCodex: f.base.appending(path: "none"), realClaude: f.shared) == .init())
    }

    @Test func aTargetThatCannotBeMadeFailsAndKeepsTheSource() throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        let home = f.base.appending(path: "system-codex")
        try write("real", to: rollout(Self.codexID, under: f.sharedCodex))
        try write("a file where the folder belongs", to: home.appending(path: "sessions"))

        let outcome = ConversationHomeMove.run(
            [.init(conversationID: Self.codexID, provider: .codex, home: home)], realCodex: f.sharedCodex, realClaude: f.shared)

        #expect(outcome == .init(moved: 0, skipped: 0, failed: 1))
        #expect(read(rollout(Self.codexID, under: f.sharedCodex)) == "real")
    }

    /// A hostile id never names a path outside the homes.
    @Test func anIDThatIsNotAPlainNameIsIgnored() throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        try write("x", to: f.shared.appending(path: "projects/p/..jsonl"))
        let items: [ConversationHomeMove.Item] = ["../x", ".", "", "a/b"].map {
            .init(conversationID: $0, provider: .claude, home: f.base.appending(path: "d"))
        }
        #expect(ConversationHomeMove.run(items, realCodex: f.sharedCodex, realClaude: f.shared) == .init())
    }

    /// Claude names a project folder after the whole workspace path, so it can be far longer than a plain file name.
    @Test func aLongProjectFolderNameStillMoves() throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        let config = f.base.appending(path: "system-claude/config")
        let folder = "-Users-me-Library-Mobile-Documents-com-apple-CloudDocs-" + String(repeating: "some-long-client-name-", count: 6)
        #expect(folder.utf8.count > 128)
        try write("transcript", to: f.shared.appending(path: "projects/\(folder)/\(Self.claudeID).jsonl"))

        let outcome = ConversationHomeMove.run(
            [.init(conversationID: Self.claudeID, provider: .claude, home: config)], realCodex: f.sharedCodex, realClaude: f.shared)

        #expect(outcome == .init(moved: 1, skipped: 0, failed: 0))
        #expect(read(config.appending(path: "projects/\(folder)/\(Self.claudeID).jsonl")) == "transcript")
    }

    /// A projects folder that exists but can't be listed is a failure (the next start retries), never "nothing to move".
    @Test func anUnreadableProjectsFolderFails() throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        let projects = f.shared.appending(path: "projects")
        try write("transcript", to: projects.appending(path: "p/\(Self.claudeID).jsonl"))
        try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: projects.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: projects.path) }

        let outcome = ConversationHomeMove.run(
            [.init(conversationID: Self.claudeID, provider: .claude, home: f.base.appending(path: "d"))], realCodex: f.sharedCodex, realClaude: f.shared)

        #expect(outcome.failed == 1)
    }

    // MARK: Which conversations go where

    private static let host = HostID(rawValue: "h")

    private func session(_ id: String, account: AccountID?, agents: [Agent]) -> Session {
        var agents = agents
        for index in agents.indices { agents[index].accountID = account }
        return Session(
            id: SessionID(host: Self.host, local: id), projectID: ProjectID(host: Self.host, local: "p"), name: id, workspace: .root,
            status: .idle, agents: agents, createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0)
        )
    }

    private func agent(_ conversation: String?, previous: [String] = [], provider: ProviderID?) -> Agent {
        var agent = Agent(id: AgentID(host: Self.host), conversationID: conversation, previousConversationIDs: previous)
        agent.provider = provider
        return agent
    }

    @Test func itemsSendEachConversationToItsAccountsHome() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        let store = f.store(); await store.load()
        let claudeWork = try await store.create(label: "Claude work")
        let codexWork = try await store.create(label: "Codex work", provider: .codex)
        let sessions = [
            session("s1", account: nil, agents: [agent("c-now", previous: ["c-old"], provider: .codex), agent("k-sys", provider: nil)]),
            session("s2", account: claudeWork.id, agents: [agent("k-work", provider: .claude), agent(nil, provider: .claude)]),
            session("s3", account: codexWork.id, agents: [agent("c-work", provider: .codex)]),
            session("s4", account: "removed", agents: [agent("k-gone", provider: .claude)]),
            session("s5", account: nil, agents: [agent("g-other", provider: ProviderID(rawValue: "gemini"))]),
        ]

        let plan = await ConversationHomeMove.items(for: sessions, accounts: store)
        let items = plan.items
        #expect(plan.unprepared == 0)

        let codexHome = await store.systemDirectory(.codex)
        let claudeSystem = await store.systemDirectory(.claude).appending(path: "config", directoryHint: .isDirectory)
        let claudeWorkConfig = await store.configDirectory(claudeWork.id)
        #expect(Set(items) == [
            .init(conversationID: "c-now", provider: .codex, home: codexHome),
            .init(conversationID: "c-old", provider: .codex, home: codexHome),
            .init(conversationID: "k-sys", provider: .claude, home: claudeSystem),
            .init(conversationID: "k-work", provider: .claude, home: claudeWorkConfig),
        ], "a stored Codex account was always private; a removed account or another provider has no home")
        // The extra account's older `projects` link into ~/.claude is gone, so the move lands in its own folder.
        #expect((try? fm.destinationOfSymbolicLink(atPath: claudeWorkConfig.appending(path: "projects").path)) == nil)
    }

    // MARK: Once

    @Test func runOnceMovesThenMarksAndNeverRunsAgain() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        let store = f.store(); await store.load()
        try write("mine", to: rollout(Self.codexID, under: f.sharedCodex))
        let sessions = [session("s1", account: nil, agents: [agent(Self.codexID, provider: .codex)])]

        await ConversationHomeMove.runOnce(sessions: sessions, accounts: store, realCodex: f.sharedCodex, realClaude: f.shared, marker: f.root)
        let home = await store.systemDirectory(.codex)
        #expect(read(rollout(Self.codexID, under: home)) == "mine")
        #expect(fm.fileExists(atPath: f.root.appending(path: ConversationHomeMove.markerName).path))

        // Resumed by hand in the real home since: the marker keeps it there.
        try write("again", to: rollout(Self.codexID, under: f.sharedCodex, day: "2026/12/06"))
        await ConversationHomeMove.runOnce(sessions: sessions, accounts: store, realCodex: f.sharedCodex, realClaude: f.shared, marker: f.root)
        #expect(read(rollout(Self.codexID, under: f.sharedCodex, day: "2026/12/06")) == "again")
    }

    @Test func aFailedMoveLeavesNoMarkerSoTheNextStartRetries() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        let store = f.store(); await store.load()
        try write("mine", to: rollout(Self.codexID, under: f.sharedCodex))
        let home = await store.systemDirectory(.codex)
        try write("blocker", to: home.appending(path: "sessions"))
        let sessions = [session("s1", account: nil, agents: [agent(Self.codexID, provider: .codex)])]

        await ConversationHomeMove.runOnce(sessions: sessions, accounts: store, realCodex: f.sharedCodex, realClaude: f.shared, marker: f.root)
        #expect(!fm.fileExists(atPath: f.root.appending(path: ConversationHomeMove.markerName).path))

        try fm.removeItem(at: home.appending(path: "sessions"))
        await ConversationHomeMove.runOnce(sessions: sessions, accounts: store, realCodex: f.sharedCodex, realClaude: f.shared, marker: f.root)
        #expect(read(rollout(Self.codexID, under: home)) == "mine")
        #expect(fm.fileExists(atPath: f.root.appending(path: ConversationHomeMove.markerName).path))
    }

    /// A home that can't be laid out moves nothing and counts as a failure: no marker, so the next start retries.
    @Test func aHomeThatCannotBeMadeLeavesNoMarker() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        let store = f.store(); await store.load()
        try write("transcript", to: f.shared.appending(path: "projects/p/\(Self.claudeID).jsonl"))
        try write("blocker", to: f.root.appending(path: "claude"))
        let sessions = [session("s1", account: nil, agents: [agent(Self.claudeID, provider: .claude)])]

        #expect(await ConversationHomeMove.items(for: sessions, accounts: store).unprepared == 1)
        await ConversationHomeMove.runOnce(sessions: sessions, accounts: store, realCodex: f.sharedCodex, realClaude: f.shared, marker: f.root)
        #expect(!fm.fileExists(atPath: f.root.appending(path: ConversationHomeMove.markerName).path))

        try fm.removeItem(at: f.root.appending(path: "claude"))
        await ConversationHomeMove.runOnce(sessions: sessions, accounts: store, realCodex: f.sharedCodex, realClaude: f.shared, marker: f.root)
        let config = await store.systemDirectory(.claude).appending(path: "config")
        #expect(read(config.appending(path: "projects/p/\(Self.claudeID).jsonl")) == "transcript")
        #expect(fm.fileExists(atPath: f.root.appending(path: ConversationHomeMove.markerName).path))
    }
}
