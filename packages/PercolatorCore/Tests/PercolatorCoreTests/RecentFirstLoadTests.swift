import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// A conversation loaded from its transcript decodes only the newest part first and the rest when a page or the read
/// scope reaches it (#648).
@Suite(.timeLimit(.minutes(1))) struct RecentFirstLoadTests {
    typealias R = ConversationRebuildTests

    /// Turn `n`: prompt "p<n>" at t0 + 10n, a Read of `/tmp/file<n>.txt` (call and result), reply "r<n>" after.
    static func turn(_ n: Int) -> [String] {
        let at = R.t0 + Double(10 * n)
        return [
            R.user("p\(n)", at: at, uuid: "u-\(n)"),
            #"{"type":"assistant","timestamp":"\#(R.stamp(at + 1))","message":{"id":"msg_\#(n)t","role":"assistant","content":[{"type":"tool_use","id":"toolu_\#(n)","name":"Read","input":{"file_path":"/tmp/file\#(n).txt"}}]}}"#,
            #"{"type":"user","uuid":"r-\#(n)","timestamp":"\#(R.stamp(at + 2))","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_\#(n)","content":"contents \#(n)"}]}}"#,
            R.assistant("r\(n)", id: "msg_\(n)", at: at + 3),
        ]
    }

    static func transcript(_ turns: Range<Int>) -> Data {
        R.transcript(turns.flatMap(turn))
    }

    /// A session whose agent has `turns` turns on disk and their results in its log (each 5 s after its prompt); the
    /// supervisor reads the last `recentTurns` turns first.
    static func make(turns: Int, recentTurns: Int) async throws -> (f: ManagerFixture, session: Session, agent: AgentID) {
        let f = try await ManagerFixture.make(recordTurns: true, recentHistoryBytes: transcript(turns - recentTurns ..< turns).count)
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        try await R.install(transcript(0 ..< turns), for: session, in: f)
        for n in 0 ..< turns {
            try R.log(for: session, in: f).append(R.result("done \(n)"), at: R.t0 + Double(10 * n + 5), for: agent)
        }
        return (f, session, agent)
    }

    /// The same conversation rebuilt whole by a supervisor that reads everything at once.
    static func whole(_ f: ManagerFixture, agent: AgentID) async throws -> Conversation {
        let home = f.temp.url.path
        let fresh = AgentSupervisor(
            store: f.store, accounts: f.accounts, configs: ProjectConfigs(loader: ConfigLoader(paths: f.paths), worktrees: WorktreeService()),
            environment: { ["PATH": "/usr/bin:/bin", "HOME": home] }, paths: f.paths, recentHistoryBytes: .max
        )
        _ = try await fresh.subscribe(agent)
        #expect(fresh.hub.older(agent) == nil)
        return await fresh.conversation(of: agent)
    }

    @Test(.timeLimit(.minutes(1)))
    func theSnapshotShowsTheRecentTurnsAndPagingLoadsTheRestWithItsTurnResults() async throws {
        let (f, _, agent) = try await Self.make(turns: 6, recentTurns: 2)
        defer { f.temp.remove() }

        let (snapshot, _) = try await f.agents.subscribe(agent)
        #expect(snapshot.firstIndex == 0)
        #expect(snapshot.hasMore)
        #expect(R.userTexts(snapshot.conversation) == ["p4", "p5"])
        #expect(R.turnResults(snapshot.conversation).values.compactMap(\.text).sorted() == ["done 4", "done 5"])
        #expect(f.agents.hub.older(agent) != nil)

        let page = try await f.agents.history(agent, before: 0, limit: nil)
        #expect(f.agents.hub.older(agent) == nil)
        #expect(!page.hasMore)
        #expect(page.firstIndex < 0)
        #expect(page.firstIndex + page.items.count == 0)

        let paged = await f.agents.conversation(of: agent)
        let whole = try await Self.whole(f, agent: agent)
        #expect(paged.items == whole.items)
        #expect(paged.toolResults == whole.toolResults)
        #expect(paged.baseIndex == -page.items.count)
        #expect(R.turnResults(whole).count == 6)

        // What a client does with the page (#781: it refused one reaching below index 0, so its history never grew).
        var client = snapshot.conversation
        client.prepend(page.items, toolResults: page.toolResults)
        #expect(client.items == whole.items)
        #expect(client.baseIndex == page.firstIndex)
    }

    @Test(.timeLimit(.minutes(1)))
    func aPageThatDoesNotReachTheStartLeavesTheOlderPartUnread() async throws {
        let (f, _, agent) = try await Self.make(turns: 6, recentTurns: 3)
        defer { f.temp.remove() }
        let (snapshot, _) = try await f.agents.subscribe(agent)
        let end = snapshot.firstIndex + snapshot.conversation.items.count

        let page = try await f.agents.history(agent, before: end, limit: 2)
        #expect(page.firstIndex == end - 2)
        #expect(page.hasMore)
        #expect(f.agents.hub.older(agent) != nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func racingPagesLoadTheOlderPartOnce() async throws {
        let (f, _, agent) = try await Self.make(turns: 6, recentTurns: 2)
        defer { f.temp.remove() }
        _ = try await f.agents.subscribe(agent)

        async let first = f.agents.history(agent, before: 0, limit: nil)
        async let second = f.agents.history(agent, before: 0, limit: nil)
        let pages = try await [first, second]
        #expect(pages[0] == pages[1])
        #expect(await f.agents.conversation(of: agent).items == (try await Self.whole(f, agent: agent)).items)
    }

    /// ADR 0004: the read scope is every path the agent touched, not only the recent part's.
    @Test(.timeLimit(.minutes(1)))
    func theReadScopeLoadsTheOlderPart() async throws {
        let (f, session, agent) = try await Self.make(turns: 6, recentTurns: 2)
        defer { f.temp.remove() }
        _ = try await f.agents.subscribe(agent)

        let paths = await f.agents.touchedPaths(in: session.id)
        #expect(paths == Set((0 ..< 6).map { "/tmp/file\($0).txt" }))
        #expect(f.agents.hub.older(agent) == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func aTranscriptShortenedSinceTheLoadEndsTheHistoryAtTheRecentPart() async throws {
        let (f, _, agent) = try await Self.make(turns: 6, recentTurns: 2)
        defer { f.temp.remove() }
        _ = try await f.agents.subscribe(agent)
        try Self.transcript(4 ..< 6).write(to: f.transcriptURL(for: R.conversationID))

        let page = try await f.agents.history(agent, before: 0, limit: nil)
        #expect(page.items.isEmpty)
        #expect(!page.hasMore)
        #expect(f.agents.hub.older(agent) == nil)
        #expect(R.userTexts(await f.agents.conversation(of: agent)) == ["p4", "p5"])
    }

    /// The agent no longer points at the transcript (its id gone): nothing older can be read, so the history ends.
    @Test(.timeLimit(.minutes(1)))
    func anAgentWithoutItsConversationIDEndsTheHistoryAtTheRecentPart() async throws {
        let (f, session, agent) = try await Self.make(turns: 6, recentTurns: 2)
        defer { f.temp.remove() }
        _ = try await f.agents.subscribe(agent)
        try await f.store.updateSession(session.id) { $0.agents[0].conversationID = nil }

        let page = try await f.agents.history(agent, before: 0, limit: nil)
        #expect(page.items.isEmpty)
        #expect(!page.hasMore)
        #expect(f.agents.hub.older(agent) == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func aConversationEvictedWhileItsOlderPartLoadsIsLeftAlone() async throws {
        let (f, _, agent) = try await Self.make(turns: 6, recentTurns: 2)
        defer { f.temp.remove() }
        _ = try await f.agents.subscribe(agent)
        let (generation, older) = try #require(f.agents.hub.older(agent))

        await f.agents.discardConversation(agent)
        _ = try await f.agents.subscribe(agent)
        // The reloaded channel waits for the same range under another generation: the stale load must not land in it.
        #expect(!f.agents.hub.prependOlder(agent, generation: generation, older: older, conversation: Conversation()))
        #expect(f.agents.hub.older(agent)?.older == older)
    }
}
