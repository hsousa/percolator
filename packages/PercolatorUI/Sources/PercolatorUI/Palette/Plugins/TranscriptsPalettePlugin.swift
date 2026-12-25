import Foundation
import PercolatorClient
import PercolatorProtocol

/// The palette's "In transcripts" section (#871): `history.search` on each host in scope. A row jumps to its message; a
/// closed agent's brings the agent back first (ADR 0056: the only way back but Reopen Closed Tab). Hits that can't be jumped to (a cleared conversation, a session or agent the client doesn't know) are left out.
@MainActor public final class TranscriptsPalettePlugin: PalettePlugin {
    public static let section = PaletteSection(id: "transcripts", title: paletteText("In transcripts"), order: 70, isAsync: true)
    /// ⇥ on a hit: every transcript of the hosts in scope.
    public static let allScope = "transcripts"
    /// ⌘F: the transcript of the agent the palette was opened over.
    public static let agentScope = "transcripts-agent"
    public static let rootLimit = 10
    public static let scopedLimit = 50
    /// The daemon searches terms of this many characters; shorter ones only narrow them.
    static let minTermLength = 3

    public let id = "transcripts"
    public let sections = [TranscriptsPalettePlugin.section]
    /// All transcripts first: it is the one ⇥ enters.
    public let scopes = [
        PaletteScope(id: TranscriptsPalettePlugin.allScope, title: paletteText("Transcripts"), sections: ["transcripts"]),
        PaletteScope(id: TranscriptsPalettePlugin.agentScope, title: paletteText("Transcript"), sections: ["transcripts"]),
    ]
    private let source: any PaletteSource
    private let actions: any PaletteActions

    public init(source: any PaletteSource, actions: any PaletteActions) {
        self.source = source
        self.actions = actions
    }

    public func asyncItems(matching query: String, on host: HostRef, in context: PaletteContext) async -> [PaletteItem] {
        let scoped = context.scope == Self.agentScope || context.scope == Self.allScope
        var agent: AgentID?
        if context.scope == Self.agentScope {
            guard host == context.windowHost, let target = context.agent else { return [] }
            agent = target
        }
        let query = String(query.prefix(HistorySearchParams.maxQueryLength))
        let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard terms.contains(where: { $0.count >= Self.minTermLength }) else {
            // Once, however many hosts are asked.
            let hints = context.scope == Self.agentScope || host == context.targetHosts.first
            guard scoped, hints, !terms.isEmpty else { return [] }
            return [PaletteItem(
                id: "transcript-hint:\(host.rawValue)", title: paletteText("Type at least 3 characters"), symbol: "info.circle",
                section: Self.section.id, actions: [], recordsUse: false)]
        }
        let params = HistorySearchParams(query: query, agentID: agent, limit: scoped ? Self.scopedLimit : Self.rootLimit)
        guard let hits = await source.searchHistory(params, on: host) else { return [] }
        let sessions = Dictionary(source.sessions(on: host).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let spaces = source.spaces(on: host)
        var seen = Set<String>()
        return hits.compactMap { hit in
            guard hit.current, let session = sessions[hit.sessionID], let agent = session.ownedAgents.first(where: { $0.id == hit.agentID })
            else { return nil }
            let id = "transcript:\(host.rawValue):\(hit.conversationID):\(hit.position)"
            guard seen.insert(id).inserted else { return nil }
            return item(id, hit: hit, session: session, space: spaces?.name(of: session.projectID), agent: agent, terms: terms, host: host)
        }
    }

    private func item(
        _ id: String, hit: HistorySearchHit, session: Session, space: String?, agent: Agent, terms: [String], host: HostRef
    ) -> PaletteItem {
        let actions = actions
        let target = TranscriptTarget(position: hit.position, role: hit.role, terms: terms)
        let place = "\(session.name) › \(Self.name(of: agent, in: session))"
        let subtitle = [
            Self.speaker(hit.role), space, place, hit.time?.formatted(.relative(presentation: .named)),
            session.status == .archived ? paletteText("Archived")
                : session.closedAgents?.contains { $0.id == agent.id } == true ? paletteText("Closed") : nil,
        ].compactMap(\.self).joined(separator: " · ")
        return PaletteItem(
            id: id, title: hit.snippet, subtitle: subtitle, symbol: "text.magnifyingglass", section: Self.section.id, host: host,
            actions: [
                PaletteAction(id: "open", title: paletteText("Show in Transcript"), symbol: "arrow.right.circle") {
                    actions.openTranscript(target, agent: hit.agentID, in: hit.sessionID, on: host)
                },
            ],
            snippet: PaletteSnippet(text: hit.snippet, matches: hit.matches), recordsUse: false)
    }

    private static func speaker(_ role: HistorySearchRole) -> String? {
        switch role {
        case .user: paletteText("You")
        case .assistant: paletteText("Reply")
        case .tool: paletteText("Tool call")
        case .unknown: nil
        }
    }

    /// What its tab says (`Session.name(of:)`), closed agents counted; without a name of its own its provider, numbered
    /// when the session has more than one of it.
    private static func name(of agent: Agent, in session: Session) -> String {
        var session = session
        if session.closedAgents?.contains(where: { $0.id == agent.id }) == true { session.agents = session.ownedAgents }
        if let name = session.name(of: agent.id) { return name }
        let provider = agent.resolvedProvider
        let name = provider == .claude ? ProviderDisplay.claudeName : provider.rawValue
        let alike = session.agents.filter { $0.resolvedProvider == provider }
        guard alike.count > 1, let index = alike.firstIndex(where: { $0.id == agent.id }) else { return name }
        return "\(name) \(index + 1)"
    }
}
