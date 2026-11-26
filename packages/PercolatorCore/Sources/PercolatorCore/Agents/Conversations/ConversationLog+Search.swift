import Foundation
import PercolatorProtocol
internal import PercolatorStore

extension ConversationLog {
    /// `history.search` (#870) over every stored conversation: applies everything queued first, then reads on a database
    /// reader, off this actor, so a slow search never holds up writes.
    func search(_ params: HistorySearchParams) async throws -> HistorySearchResults {
        let query = try HistoryQuery(params)
        await sync()
        guard let store else {
            throw ProtocolError(code: .invalidRequest, message: "History search isn't available: this Mac's history database isn't open")
        }
        return try await searcher.run(query, in: store)
    }

    /// Derives every row's searchable text from its payload again and refills the index.
    func rebuildSearchIndex() async throws {
        await sync()
        guard let store else { return }
        try await BlockingIO.run {
            let decoder = PercolatorJSON.decoder()
            try store.rebuildSearchIndex { _, payload in
                (try? decoder.decode(ConversationItem.self, from: payload)).map(ConversationRows.searchColumns) ?? StoredSearchColumns()
            }
        }
    }
}

/// Runs searches one at a time: each holds a database reader while it ranks, and the log's own reads need the rest.
actor HistorySearcher {
    private let queue = DispatchSerialQueue(label: "dev.percolator.history-search", qos: .userInitiated)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    func run(_ query: HistoryQuery, in store: ConversationStore) throws -> HistorySearchResults {
        // A request dropped while it waited its turn costs nothing.
        try Task.checkCancellation()
        return try query.run(in: store)
    }
}

/// A validated `history.search` request.
struct HistoryQuery: Sendable {
    let terms: [String]
    let scope: StoredSearchScope
    let limit: Int
    /// Hits already answered, and the newest row the first page saw (`<offset>.<row id>` on the wire).
    let offset: Int
    let newestRowID: Int64?

    init(_ params: HistorySearchParams) throws {
        func refuse(_ message: String) -> ProtocolError { ProtocolError(code: .invalidRequest, message: message) }
        guard params.query.count <= HistorySearchParams.maxQueryLength else { throw refuse("That search is too long") }
        // Control characters separate terms too: SQLite would end a string at a NUL.
        // Composed: the index drops diacritics, so a decomposed term would count marks it can't match.
        terms = params.query.split { $0.isWhitespace || $0.unicodeScalars.allSatisfy { $0.properties.generalCategory == .control } }
            .map { String($0).precomposedStringWithCanonicalMapping }
        let scopes = [
            params.projectID.map { StoredSearchScope.project($0.description) },
            params.sessionID.map { .session($0.description) }, params.agentID.map { .agent($0.description) },
        ].compactMap(\.self)
        guard scopes.count <= 1 else { throw refuse("A search takes one of a project, a session or an agent") }
        scope = scopes.first ?? .everything
        limit = min(max(params.limit ?? HistorySearchParams.defaultLimit, 1), HistorySearchParams.maxLimit)
        guard let cursor = params.cursor else {
            offset = 0
            newestRowID = nil
            return
        }
        let parts = cursor.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2, let offset = Int(parts[0]), offset >= 0, let newest = Int64(parts[1]), newest >= 0 else {
            throw refuse("That search page is no longer available")
        }
        self.offset = offset
        newestRowID = newest
    }

    /// Blocking: runs on `HistorySearcher`'s queue.
    func run(in store: ConversationStore) throws -> HistorySearchResults {
        let page = try store.search(terms: terms, scope: scope, limit: limit, offset: offset, newestRowID: newestRowID)
        // Ids this build can't read name nothing a client could open.
        let hits = page.hits.compactMap(hit)
        return HistorySearchResults(hits: hits, nextCursor: page.hasMore ? "\(offset + page.hits.count).\(page.newestRowID)" : nil)
    }

    private func hit(_ stored: StoredSearchHit) -> HistorySearchHit? {
        guard let agentID = AgentID(string: stored.agentID), let sessionID = SessionID(string: stored.sessionID) else { return nil }
        let long = terms.filter { $0.unicodeScalars.count >= ConversationStore.minimumTermLength }
        let text = stored.columns.text ?? ""
        let tools = [stored.columns.toolNames, stored.columns.toolInputs].compactMap(\.self).joined(separator: " ")
        // The reply's own words when they hold a term, else the tool call that matched.
        let inText = !text.isEmpty && (tools.isEmpty || long.contains { HistorySnippet.find($0, in: text[...]) != nil })
        let role: HistorySearchRole = stored.kind == "user" ? .user : inText ? .assistant : .tool
        let (snippet, matches) = HistorySnippet.cut(inText ? text : tools, around: terms)
        return HistorySearchHit(
            agentID: agentID, sessionID: sessionID, conversationID: stored.conversationID, current: stored.isOpen,
            position: stored.ordinal, role: role, time: stored.time, snippet: snippet, matches: matches
        )
    }
}

/// One line of a hit's text around its first match, with the matched ranges.
enum HistorySnippet {
    /// Most characters of source text in a snippet (the `…` of a cut end not counted).
    static let length = 160
    /// Characters kept before the first match.
    private static let lead = 40

    /// `term`'s first occurrence, case and diacritics ignored (as the index matches).
    static func find(_ term: String, in text: Substring) -> Range<String.Index>? {
        text.range(of: term, options: [.caseInsensitive, .diacriticInsensitive])
    }

    static func cut(_ source: String, around terms: [String]) -> (String, [HistorySearchMatch]) {
        // Around what the index found: a short filter word often sits far from it.
        let long = terms.filter { $0.unicodeScalars.count >= ConversationStore.minimumTermLength }
        func earliest(_ terms: [String]) -> String.Index? { terms.compactMap { find($0, in: source[...])?.lowerBound }.min() }
        let first = earliest(long) ?? earliest(terms) ?? source.startIndex
        var start = source.index(first, offsetBy: -lead, limitedBy: source.startIndex) ?? source.startIndex
        let end = source.index(start, offsetBy: length, limitedBy: source.endIndex) ?? source.endIndex
        // A match near the end takes its room from before it.
        if end == source.endIndex {
            start = source.index(end, offsetBy: -length, limitedBy: source.startIndex) ?? source.startIndex
        }
        let line = String(source[start..<end].map { $0.isWhitespace || $0.isNewline ? " " : $0 })
        let snippet = (start > source.startIndex ? "…" : "") + line + (end < source.endIndex ? "…" : "")
        return (snippet, matches(of: terms, in: snippet))
    }

    /// Every occurrence of every term, overlaps and neighbours merged, in UTF-16 units.
    private static func matches(of terms: [String], in snippet: String) -> [HistorySearchMatch] {
        var ranges: [Range<Int>] = []
        for term in terms {
            var rest = snippet[...]
            while let found = find(term, in: rest), !found.isEmpty {
                ranges.append(found.lowerBound.utf16Offset(in: snippet)..<found.upperBound.utf16Offset(in: snippet))
                // From the next character, so a term overlapping itself marks its whole run.
                rest = snippet[snippet.index(after: found.lowerBound)...]
            }
        }
        var merged: [Range<Int>] = []
        for range in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = merged.last, range.lowerBound <= last.upperBound {
                merged[merged.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound)
            } else {
                merged.append(range)
            }
        }
        return merged.map { HistorySearchMatch(start: $0.lowerBound, length: $0.count) }
    }
}
