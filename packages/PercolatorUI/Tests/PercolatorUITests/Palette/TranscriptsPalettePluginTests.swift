import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// #871: the palette's "In transcripts" section over `history.search`.
@MainActor @Suite(.timeLimit(.minutes(1))) struct TranscriptsPalettePluginTests {
    typealias F = PaletteFixtures
    let source = FakePaletteSource()
    let actions = FakePaletteActions()
    let session = F.session("s1", name: "Fix login", project: "p1", provider: .claude)
    var agent: AgentID { session.agents[0].id }
    var plugin: TranscriptsPalettePlugin { TranscriptsPalettePlugin(source: source, actions: actions) }

    func hit(
        _ position: Int, session: Session? = nil, agent: AgentID? = nil, current: Bool = true, conversation: String = "c1",
        role: HistorySearchRole = .user, snippet: String = "the login bug"
    ) -> HistorySearchHit {
        let session = session ?? self.session
        return HistorySearchHit(
            agentID: agent ?? session.agents[0].id, sessionID: session.id, conversationID: conversation, current: current,
            position: position, role: role, time: nil, snippet: snippet, matches: [HistorySearchMatch(start: 4, length: 5)])
    }

    func context(scope: String? = nil, agent: AgentID? = nil) -> PaletteContext {
        var context = PaletteContext(windowHost: .local, hosts: F.hosts, session: session.id, agent: agent)
        context.scope = scope
        return context
    }

    func items(_ query: String = "login", in context: PaletteContext? = nil, on host: HostRef = .local) async -> [PaletteItem] {
        await plugin.asyncItems(matching: query, on: host, in: context ?? self.context())
    }

    @Test func theSectionIsAsyncAndComesAfterFiles() {
        #expect(plugin.sections.map(\.isAsync) == [true])
        #expect(TranscriptsPalettePlugin.section.order > FilesPalettePlugin.section.order)
        #expect(plugin.scopes.map(\.id) == ["transcripts", "transcripts-agent"])
        #expect(plugin.scopes.allSatisfy { $0.sections == ["transcripts"] })
    }

    @Test func aRootSearchAsksTheWholeHostForAFewHits() async {
        source.sessions[.local] = [session]
        _ = await items("login", in: context(agent: agent))
        #expect(source.historySearches == [HistorySearchParams(query: "login", limit: 10)])
    }

    @Test func theAgentScopeAsksOnlyThatAgentOnItsHost() async {
        source.sessions[.local] = [session]
        let scoped = context(scope: TranscriptsPalettePlugin.agentScope, agent: agent)
        _ = await items("login", in: scoped)
        _ = await items("login", in: scoped, on: F.studio)
        #expect(source.historySearches == [HistorySearchParams(query: "login", agentID: agent, limit: 50)])
    }

    @Test func theAllTranscriptsScopeSearchesTheHostForMore() async {
        _ = await items("login", in: context(scope: TranscriptsPalettePlugin.allScope, agent: agent))
        #expect(source.historySearches == [HistorySearchParams(query: "login", limit: 50)])
    }

    @Test func aLongQueryIsCutToTheWireLimit() async {
        _ = await items(String(repeating: "a", count: 300))
        #expect(source.historySearches.first?.query.count == HistorySearchParams.maxQueryLength)
    }

    @Test func onlyShortTermsSearchNothingAndSaySoWhenScoped() async {
        #expect(await items("ab c").isEmpty)
        #expect(await items("   ").isEmpty)
        let scoped = await items("ab c", in: context(scope: TranscriptsPalettePlugin.agentScope, agent: agent))
        #expect(scoped.map(\.title) == ["Type at least 3 characters"])
        #expect(scoped.allSatisfy { $0.actions.isEmpty })
        #expect(source.historySearches.isEmpty)
    }

    @Test func theShortTermHintShowsOnceAcrossHosts() async {
        var scoped = context(scope: TranscriptsPalettePlugin.allScope)
        scoped.hostScope = .all
        #expect(scoped.targetHosts.count > 1)
        var titles: [String] = []
        for host in scoped.targetHosts { titles += await items("ab", in: scoped, on: host).map(\.title) }
        #expect(titles.count == 1)
    }

    @Test func agentsOfOneProviderAreNumbered() async {
        var twice = session
        var second = twice.agents[0]
        second.id = AgentID(host: F.localID, local: "second")
        twice.agents.append(second)
        source.sessions[.local] = [twice]
        source.hits[.local] = [hit(1, agent: second.id)]
        #expect(await items().first?.subtitle == "You · Fix login › Claude 2")
    }

    @Test func aRowCarriesTheSnippetWhoSaidItAndWhere() async throws {
        source.sessions[.local] = [session]
        source.hits[.local] = [hit(7, role: .user)]
        let item = try #require(await items().first)
        #expect(item.title == "the login bug")
        #expect(item.snippet == PaletteSnippet(text: "the login bug", matches: [HistorySearchMatch(start: 4, length: 5)]))
        #expect(item.subtitle == "You · Fix login › Claude")
        #expect(item.section == "transcripts")
        #expect(item.host == .local)
        #expect(!item.recordsUse)
    }

    @Test func rolesReadAsWhoSaidIt() async {
        source.sessions[.local] = [session]
        source.hits[.local] = [hit(1, role: .assistant), hit(2, role: .tool), hit(3, role: .unknown)]
        let subtitles = await items().compactMap(\.subtitle)
        #expect(subtitles == [
            "Reply · Fix login › Claude", "Tool call · Fix login › Claude", "Fix login › Claude",
        ])
    }

    @Test func hitsThatCannotBeJumpedToAreDropped() async {
        source.sessions[.local] = [session]
        let other = F.session("gone", name: "Gone", project: "p1")
        source.hits[.local] = [
            hit(1, current: false), hit(2, session: other),
            hit(3, agent: AgentID(host: F.localID, local: "nobody")), hit(4),
        ]
        #expect(await items().map(\.id) == ["transcript:local:c1:4"])
    }

    @Test func repeatedHitsShowOnceAndForksStaySeparate() async {
        source.sessions[.local] = [session]
        source.hits[.local] = [hit(4), hit(4), hit(4, conversation: "c2")]
        #expect(await items().map(\.id) == ["transcript:local:c1:4", "transcript:local:c2:4"])
    }

    @Test func anArchivedSessionsHitSaysSo() async {
        var archived = session
        archived.status = .archived
        source.sessions[.local] = [archived]
        source.hits[.local] = [hit(4)]
        #expect(await items().first?.subtitle == "You · Fix login › Claude · Archived")
    }

    /// ADR 0056: finding a closed agent's conversation is a way to bring it back, so its hits stay and say so.
    @Test func aClosedAgentsHitsStayAndSaySo() async throws {
        var closed = session
        var second = closed.agents[0]
        second.id = AgentID(host: F.localID, local: "second")
        closed.closedAgents = [second]
        source.sessions[.local] = [closed]
        source.hits[.local] = [hit(1), hit(2, agent: second.id)]
        let items = await items()
        #expect(items.map(\.subtitle) == ["You · Fix login › Claude", "You · Fix login › Claude 2 · Closed"])
        #expect(try #require(items.last).run("open"))
        #expect(actions.log == ["transcript \(second.id) \(session.id) local @2 login"])
        // Archived: it comes back once the session is restored, as any of its agents.
        closed.status = .archived
        source.sessions[.local] = [closed]
        #expect(await self.items().last?.subtitle == "You · Fix login › Claude 2 · Archived")
    }

    @Test func aRowNamesItsAgentAsItsTabDoes() async {
        var several = session
        several.agents[0].name = "Reviewer"
        var second = several.agents[0]
        second.id = AgentID(host: F.localID, local: "second")
        second.name = nil
        second.title = "Fix the tests"
        several.closedAgents = [second]
        source.sessions[.local] = [several]
        source.hits[.local] = [hit(1), hit(2, agent: second.id)]
        #expect(await items().map(\.subtitle) == ["You · Fix login › Reviewer", "You · Fix login › Fix the tests · Closed"])
    }

    @Test func choosingARowOpensItsAgentAtThePosition() async throws {
        source.sessions[.local] = [session]
        source.hits[.local] = [hit(42)]
        let item = try #require(await items("login  bug").first)
        #expect(item.run("open"))
        #expect(actions.log == ["transcript \(agent) \(session.id) local @42 login+bug"])
    }

    // MARK: Snippet

    @Test func snippetRunsFollowUTF16Ranges() {
        let snippet = PaletteSnippet(text: "😀 fix the bug", matches: [
            HistorySearchMatch(start: 3, length: 3), HistorySearchMatch(start: 11, length: 3),
        ])
        #expect(snippet.runs.map(\.text) == ["😀 ", "fix", " the ", "bug"])
        #expect(snippet.runs.map(\.isMatch) == [false, true, false, true])
    }

    @Test func hostileRangesAreSkipped() {
        let snippet = PaletteSnippet(text: "😀abc", matches: [
            HistorySearchMatch(start: 1, length: 1), HistorySearchMatch(start: 2, length: 2),
            HistorySearchMatch(start: 3, length: 1), HistorySearchMatch(start: 4, length: 99),
            HistorySearchMatch(start: -1, length: 2), HistorySearchMatch(start: 4, length: 0),
            HistorySearchMatch(start: Int.max, length: Int.max),
        ])
        #expect(snippet.runs.map(\.text) == ["😀", "ab", "c"])
        #expect(snippet.runs.map(\.isMatch) == [false, true, false])
    }
}
