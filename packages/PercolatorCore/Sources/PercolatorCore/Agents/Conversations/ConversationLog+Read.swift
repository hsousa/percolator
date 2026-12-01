import Foundation
import PercolatorProtocol
internal import PercolatorStore

/// A `history.read` answer and the project its conversation belongs to (a tool's `project` access checks it).
struct HistoryReadAnswer: Sendable {
    var page: HistoryReadPage
    var projectID: String
}

extension ConversationLog {
    /// `history.read` (#1150, ADR 0037): applies everything queued first, then reads on the searcher's queue, off this
    /// actor, like a search.
    func read(_ params: HistoryReadParams) async throws -> HistoryReadAnswer {
        let request = try HistoryReader(params)
        await sync()
        guard let store else {
            throw ProtocolError(code: .invalidRequest, message: "History isn't available: this Mac's history database isn't open")
        }
        return try await searcher.read(request, in: store)
    }
}

extension HistorySearcher {
    func read(_ request: HistoryReader, in store: ConversationStore) throws -> HistoryReadAnswer {
        try Task.checkCancellation()
        return try request.run(in: store)
    }
}

/// A validated `history.read` request, and its caps: what one page may hold, so an answer fits an agent's context.
struct HistoryReader: Sendable {
    /// Characters of a prompt, reply or notice kept.
    static let entryTextLimit = 8000
    /// Characters of a tool call's input kept.
    static let toolInputLimit = 300
    /// Characters of a tool result kept.
    static let toolResultLimit = 1000
    /// UTF-8 bytes of text a page holds (its first entry always comes).
    static let pageByteBudget = 24 * 1024
    /// Rows read from the store at a time while a page fills.
    private static let chunk = 64

    enum Window: Sendable, Equatable {
        /// The newest entries.
        case latest
        /// Entries below this ordinal, newest kept.
        case before(Int)
        /// Entries from this ordinal on, oldest kept.
        case from(Int)
        /// This ordinal's entry (always kept), the entries after it up to half the page, earlier ones filling the rest.
        case around(Int)
    }

    let params: HistoryReadParams
    let window: Window
    let limit: Int

    init(_ params: HistoryReadParams) throws {
        func refuse(_ message: String) -> ProtocolError { ProtocolError(code: .invalidRequest, message: message) }
        guard params.sessionID != nil || params.agentID != nil || params.conversationID != nil else {
            throw refuse("A history read names a session, an agent or a conversation")
        }
        let anchors = [params.around, params.before, params.after].compactMap(\.self)
        guard anchors.count <= 1 else { throw refuse("A history read takes one of around, before or after") }
        limit = min(max(params.limit ?? HistoryReadParams.defaultLimit, 1), HistoryReadParams.maxLimit)
        if let around = params.around {
            guard around >= 0 else { throw refuse("around is a position (0 or more)") }
            window = .around(around)
        } else if let before = params.before {
            guard before >= 0 else { throw refuse("before is a position (0 or more)") }
            window = .before(before)
        } else if let after = params.after {
            guard after >= -1 else { throw refuse("after is a position, or -1 for the start") }
            window = .from(after + 1)
        } else {
            window = .latest
        }
        self.params = params
    }

    /// Blocking: runs on `HistorySearcher`'s queue.
    func run(in store: ConversationStore) throws -> HistoryReadAnswer {
        let record = try conversation(in: store)
        guard let agentID = AgentID(string: record.owner.agentID), let sessionID = SessionID(string: record.owner.sessionID) else {
            throw ProtocolError(code: .notFound, message: "That conversation isn't readable")
        }
        let total = try store.itemCount(of: record.id)
        let collected: Collected
        switch window {
        case .latest: collected = try backward(from: total, total: total, of: record.id, in: store)
        case .before(let before): collected = try backward(from: min(before, total), total: total, of: record.id, in: store)
        case .from(let start): collected = try forward(from: start, total: total, of: record.id, in: store)
        case .around(let anchor): collected = try around(anchor, total: total, of: record.id, in: store)
        }
        let entries = try withResults(collected.entries, of: record.id, in: store)
        let page = HistoryReadPage(
            agentID: agentID, sessionID: sessionID, conversationID: record.id, current: record.endedAt == nil, total: total,
            entries: entries, earlier: collected.start > 0 ? min(collected.start, total) : nil,
            later: collected.end < total ? collected.end - 1 : nil
        )
        return HistoryReadAnswer(page: page, projectID: record.owner.projectID)
    }

    private func conversation(in store: ConversationStore) throws -> ConversationRecord {
        let missing = ProtocolError(code: .notFound, message: "No stored conversation matches that history read")
        if let id = params.conversationID {
            guard let record = try store.conversation(id),
                  params.agentID.map({ $0.description == record.owner.agentID }) ?? true,
                  params.sessionID.map({ $0.description == record.owner.sessionID }) ?? true
            else { throw missing }
            return record
        }
        if let agent = params.agentID {
            // The open conversation, else the one the agent cleared last.
            guard let record = try store.openConversation(agentID: agent.description) ?? store.conversations(agentID: agent.description).last,
                  params.sessionID.map({ $0.description == record.owner.sessionID }) ?? true
            else { throw missing }
            return record
        }
        guard let session = params.sessionID, let record = try store.latestConversation(sessionID: session.description) else { throw missing }
        return record
    }

    /// What a page covers: rendered entries and the ordinals `start..<end` read for them (rows it skipped included).
    private struct Collected {
        var entries: [Rendered] = []
        var start: Int
        var end: Int
        var bytes = 0
        /// Entries this scan may add.
        var limit: Int
        /// Whether its first entry comes whatever its size (a page's first entry always does).
        var firstAlwaysFits = true

        /// Whether `entry` still fits: the count, then the byte budget.
        func admits(_ entry: Rendered) -> Bool {
            entries.count < limit && ((entries.isEmpty && firstAlwaysFits) || bytes + entry.bytes <= HistoryReader.pageByteBudget)
        }
    }

    /// The entry at `anchor` and those after it (up to half the page), then earlier ones with what's left of the page.
    private func around(_ anchor: Int, total: Int, of id: String, in store: ConversationStore) throws -> Collected {
        let after = try forward(from: anchor, total: total, of: id, in: store, limit: limit - limit / 2)
        let before = try backward(
            from: min(anchor, total), total: total, of: id, in: store,
            seed: Collected(start: min(anchor, total), end: min(anchor, total), bytes: after.bytes, limit: limit - after.entries.count, firstAlwaysFits: after.entries.isEmpty)
        )
        return Collected(entries: before.entries + after.entries, start: before.start, end: after.end, bytes: before.bytes, limit: limit)
    }

    /// The newest entries below ordinal `end`; a page cut short starts at its oldest entry.
    private func backward(from end: Int, total: Int, of id: String, in store: ConversationStore, seed: Collected? = nil) throws -> Collected {
        var collected = seed ?? Collected(start: end, end: end, limit: limit)
        var cursor = end
        scan: while cursor > 0 {
            let first = max(0, cursor - Self.chunk)
            let rows = try store.items(of: id, fromOrdinal: first, count: cursor - first)
            for (offset, row) in rows.enumerated().reversed() {
                let ordinal = first + offset
                if let entry = Self.render(row, at: ordinal) {
                    guard collected.admits(entry) else { break scan }
                    collected.entries.insert(entry, at: 0)
                    collected.bytes += entry.bytes
                }
                collected.start = ordinal
            }
            cursor = first
        }
        return collected
    }

    /// The oldest entries from ordinal `start` on; a page cut short ends at its newest entry.
    private func forward(from start: Int, total: Int, of id: String, in store: ConversationStore, limit: Int? = nil) throws -> Collected {
        var collected = Collected(start: start, end: max(start, 0), limit: limit ?? self.limit)
        var cursor = start
        scan: while cursor < total {
            let rows = try store.items(of: id, fromOrdinal: cursor, count: Self.chunk)
            guard !rows.isEmpty else { break }
            for (offset, row) in rows.enumerated() {
                let ordinal = cursor + offset
                if let entry = Self.render(row, at: ordinal) {
                    guard collected.admits(entry) else { break scan }
                    collected.entries.append(entry)
                    collected.bytes += entry.bytes
                }
                collected.end = ordinal + 1
            }
            cursor += rows.count
        }
        // Past the end: nothing later, and `earlier` points at the newest page.
        collected.end = max(collected.end, min(start, total))
        if start > total { collected.start = total }
        return collected
    }

    /// An entry before its tool results are joined.
    private struct Rendered {
        var entry: HistoryReadEntry
        /// Tool calls, by id, in order.
        var uses: [ToolUse]

        /// What the page budget counts: the entry's text and its tool inputs (results join later, capped).
        var bytes: Int {
            entry.text.utf8.count + (entry.tools ?? []).reduce(0) { $0 + $1.input.utf8.count + Self.resultAllowance }
        }

        /// A result's share of the budget, before it is read: its cap's worth of ASCII.
        static let resultAllowance = HistoryReader.toolResultLimit
    }

    /// A prompt, a reply (its text and tool calls) or a notice; nil for what a reader skips: a subagent's items, turn
    /// ends, exits and rows this build can't read.
    private static func render(_ row: StoredItem, at ordinal: Int) -> Rendered? {
        guard let item = try? PercolatorJSON.decoder().decode(ConversationItem.self, from: row.payload) else { return nil }
        switch item {
        case .user(let message) where message.parentToolUseID == nil:
            let (text, omitted) = cut(message.text, to: entryTextLimit)
            return Rendered(entry: HistoryReadEntry(position: ordinal, role: .user, time: message.sentAt, text: text, omittedBytes: omitted), uses: [])
        case .assistant(let message) where message.parentToolUseID == nil:
            let texts = message.blocks.compactMap { if case .text(let text) = $0 { text } else { nil } }
            let uses = message.blocks.compactMap { if case .toolUse(let use) = $0 { use } else { nil } }
            let (text, omitted) = cut(texts.joined(separator: "\n"), to: entryTextLimit)
            let tools = uses.map { use -> HistoryReadTool in
                let (input, inputOmitted) = cut(compact(use.input), to: toolInputLimit)
                return HistoryReadTool(name: use.name, input: input, omittedBytes: inputOmitted)
            }
            let entry = HistoryReadEntry(
                position: ordinal, role: .assistant, time: message.sentAt, text: text, tools: tools.isEmpty ? nil : tools, omittedBytes: omitted
            )
            return Rendered(entry: entry, uses: uses)
        case .notice(let notice):
            let (text, omitted) = cut(notice.text, to: entryTextLimit)
            return Rendered(entry: HistoryReadEntry(position: ordinal, role: .notice, time: notice.sentAt, text: text, omittedBytes: omitted), uses: [])
        case .user, .assistant, .turnResult, .processExit, .unrecognized:
            return nil
        }
    }

    /// The entries with each tool call's result (cut) joined.
    private func withResults(_ rendered: [Rendered], of id: String, in store: ConversationStore) throws -> [HistoryReadEntry] {
        let ids = rendered.flatMap { $0.uses.map(\.id) }
        let decoder = PercolatorJSON.decoder()
        var results: [String: ToolResult] = [:]
        for row in try store.toolResults(of: id, toolUseIDs: ids) {
            guard let payload = try? decoder.decode(ConversationRows.ResultPayload.self, from: row.payload) else { continue }
            results[payload.result.toolUseID] = payload.result
        }
        return rendered.map { item in
            var entry = item.entry
            guard var tools = entry.tools else { return entry }
            for (index, use) in item.uses.enumerated() where index < tools.count {
                guard let result = results[use.id] else { continue }
                let (text, omitted) = Self.cut(result.content, to: Self.toolResultLimit)
                tools[index].result = text
                tools[index].isError = result.isError ? true : nil
                let total = (tools[index].omittedBytes ?? 0) + (omitted ?? 0)
                tools[index].omittedBytes = total > 0 ? total : nil
            }
            entry.tools = tools
            return entry
        }
    }

    /// `text` cut to `limit` characters with `…` appended, and the UTF-8 bytes left out (nil when whole).
    static func cut(_ text: String, to limit: Int) -> (String, Int?) {
        guard let end = text.index(text.startIndex, offsetBy: limit, limitedBy: text.endIndex), end < text.endIndex else {
            return (text, nil)
        }
        return (String(text[..<end]) + "…", text[end...].utf8.count)
    }

    /// A tool input as compact JSON, keys sorted.
    private static func compact(_ input: JSONValue) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(input)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
    }
}
