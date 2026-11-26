import Foundation
import PercolatorProtocol

/// A Codex thread's history, read through a short-lived app-server (`CodexAppServer`), never from rollout files (their
/// format is private), never with the deprecated full-history reads (`thread/read includeTurns`, a `thread/resume`
/// with turns) and never with a resume at all: Codex (0.165.0) refuses a second writer ("already has an active writer")
/// while the agent's own idle server or another process holds the thread, and its reads work from any process
/// without one. A metadata-only `thread/read` gives the thread's model and effort, `thread/items/list` pages its items
/// and `thread/turns/list` says how each turn ended. Items map through `CodexItemMapper`, as on a live turn.
enum CodexHistory {
    /// Items per `thread/items/list` page, turns per `thread/turns/list` page.
    static let pageSize = 100
    /// Pages read at most per listing (a cursor that never ends can't hold a read forever).
    static let maxPages = 1000
    /// `model/list` pages read at most.
    static let maxModelPages = 8

    // MARK: Requests

    /// A metadata-only `thread/read` (no `includeTurns`): the thread's id, cwd, model and effort; an error for a thread
    /// Codex doesn't have ("thread not loaded").
    static func readParams(threadID: String) -> [String: JSONValue] {
        ["threadId": .string(threadID)]
    }

    /// One page of the thread's items, newest first, from `cursor` (an opaque string from an earlier page).
    static func itemsParams(threadID: String, cursor: String?) -> [String: JSONValue] {
        var params: [String: JSONValue] = [
            "threadId": .string(threadID), "limit": .number(Double(pageSize)), "sortDirection": .string("desc"),
        ]
        if let cursor { params["cursor"] = .string(cursor) }
        return params
    }

    /// One page of the thread's turns, newest first.
    static func turnsParams(threadID: String, cursor: String?) -> [String: JSONValue] {
        var params: [String: JSONValue] = [
            "threadId": .string(threadID), "limit": .number(Double(pageSize)), "sortDirection": .string("desc"),
        ]
        if let cursor { params["cursor"] = .string(cursor) }
        return params
    }

    /// One page of the model catalog (hidden models left out by Codex, and again by `models(from:)`).
    static func modelListParams(cursor: String?) -> [String: JSONValue] {
        var params: [String: JSONValue] = ["includeHidden": .bool(false)]
        if let cursor { params["cursor"] = .string(cursor) }
        return params
    }

    /// A page's `nextCursor`, nil at the end (or when it would read the same page again).
    static func nextCursor(of page: JSONValue, after cursor: String?) -> String? {
        guard let next = page["nextCursor"]?.stringValue, !next.isEmpty, next != cursor else { return nil }
        return next
    }

    // MARK: Rebuild

    /// The thread's history, at most about `byteBudget` bytes of its items from the end (always its newest item, even
    /// one bigger than the budget: `ConversationWindow` cuts what is shown): nil when the thread can't be read
    /// (`thread/read`) or its first page of items can't be (the conversation is then simply empty). No context usage: a
    /// read replays no token usage (the next turn reports it). The turn results are the history's own
    /// (`hasTurnResults`) only when every turn its items belong to was listed; otherwise it has none and the `TurnLog`
    /// supplies them.
    static func rebuild(threadID: String, server: CodexAppServer, byteBudget: Int, attachmentDirectory: URL? = nil) async -> RebuiltHistory? {
        guard let read = await server.request(CodexWire.threadRead, params: readParams(threadID: threadID)) else { return nil }
        var entries: [JSONValue] = []
        var bytes = 0
        var cursor: String?
        paging: for page in 0 ..< maxPages {
            guard let answer = await server.request(CodexWire.threadItemsList, params: itemsParams(threadID: threadID, cursor: cursor)) else {
                if page == 0 { return nil }
                break
            }
            for entry in answer["data"]?.arrayValue ?? [] {
                let size = CodexWire.line(entry).count
                if bytes + size > byteBudget, !entries.isEmpty { break paging }
                bytes += size
                entries.append(entry)
            }
            guard let next = nextCursor(of: answer, after: cursor) else { break }
            cursor = next
        }
        entries.reverse()
        let wanted = Set(entries.compactMap { $0["turnId"]?.stringValue })
        // Partly listed turns are no results at all: the `TurnLog` merge then supplies every one, none twice.
        let turns = await self.turns(threadID: threadID, covering: wanted, server: server).flatMap { wanted.isSubset(of: $0.keys) ? $0 : nil }
        let thread = CodexConnection.thread(from: read)
        let info = AgentSessionInfo(
            conversationID: thread.id ?? threadID, model: thread.model, cwd: thread.cwd, permissionMode: thread.mode, slashCommands: [],
            agentVersion: nil, effort: thread.effort
        )
        return RebuiltHistory(records: records(entries, turns: turns, attachmentDirectory: attachmentDirectory), info: info, contextUsage: server.lastContextTokens, hasTurnResults: turns != nil)
    }

    /// The listed turns by id, newest pages first, until every id in `wanted` is found or the list ends; nil when the
    /// first page can't be read (the rebuild then has no turn results of its own).
    static func turns(threadID: String, covering wanted: Set<String>, server: CodexAppServer) async -> [String: JSONValue]? {
        var found: [String: JSONValue] = [:]
        var cursor: String?
        for page in 0 ..< maxPages where !wanted.isSubset(of: found.keys) {
            guard let answer = await server.request(CodexWire.threadTurnsList, params: turnsParams(threadID: threadID, cursor: cursor)) else {
                return page == 0 ? nil : found
            }
            for turn in answer["data"]?.arrayValue ?? [] {
                if let id = turn["id"]?.stringValue { found[id] = turn }
            }
            guard let next = nextCursor(of: answer, after: cursor) else { break }
            cursor = next
        }
        return found
    }

    /// `entries` with each turn's items together, turns in the order they first appear, items in listed order within a
    /// turn. Codex lists items by completion, so an item finishing after the next turn started (an interrupted turn's
    /// command, killed late) is listed among that turn's items; the live view showed it in its own turn. Entries without
    /// a turn id keep their place.
    static func groupedByTurn(_ entries: [JSONValue]) -> [JSONValue] {
        var byTurn: [String: [JSONValue]] = [:]
        var result: [JSONValue] = []
        var placed = Set<String>()
        for entry in entries {
            guard let turn = entry["turnId"]?.stringValue else { continue }
            byTurn[turn, default: []].append(entry)
        }
        for entry in entries {
            guard let turn = entry["turnId"]?.stringValue else {
                result.append(entry)
                continue
            }
            guard placed.insert(turn).inserted else { continue }
            result += byTurn[turn] ?? []
        }
        return result
    }

    /// The records for `entries` (oldest first): one per item, and with `turns` the turn's result after its last item
    /// once the turn has ended (`turns` nil: no results; a turn not listed: none for it). A turn's items are put together
    /// first (`groupedByTurn`), so each turn has one result.
    static func records(_ entries: [JSONValue], turns: [String: JSONValue]?, attachmentDirectory: URL? = nil) -> [HistoryRecord] {
        let entries = groupedByTurn(entries)
        var records: [HistoryRecord] = []
        var lastAgentText: String?
        for (index, entry) in entries.enumerated() {
            let turnID = entry["turnId"]?.stringValue
            let turn = turnID.flatMap { turns?[$0] }
            let item = entry["item"] ?? .null
            if CodexItemMapper.kind(of: item) == .agentMessage { lastAgentText = CodexItemMapper.agentText(item) }
            let (events, timestamp) = Self.events(for: entry, turnStatus: turn?["status"]?.stringValue, attachmentDirectory: attachmentDirectory)
            if !events.isEmpty { records.append(HistoryRecord(events: events, timestamp: timestamp)) }
            let turnEnds = index == entries.count - 1 || entries[index + 1]["turnId"]?.stringValue != turnID
            guard turnEnds else { continue }
            defer { lastAgentText = nil }
            guard let turn, let status = turn["status"]?.stringValue, status != "inProgress" else { continue }
            let result = CodexItemMapper.turnResult(
                status: status, durationMs: turn["durationMs"]?.intValue, finalText: lastAgentText,
                errorMessage: turn["error"]?["message"]?.stringValue
            )
            records.append(HistoryRecord(events: [.turnCompleted(result)], timestamp: turn["completedAt"]?.doubleValue.map { Date(timeIntervalSince1970: $0) } ?? timestamp))
        }
        return records
    }

    /// What one listed item shows, the way a live turn shows it once the item completed, and when it happened (its
    /// `completedAtMs`, else `startedAtMs`). A prompt (`userMessage`) is a user message; a tool item still in progress is
    /// an open row, closed as unfinished when its turn has ended (`turnStatus`).
    static func events(for entry: JSONValue, turnStatus: String?, attachmentDirectory: URL? = nil) -> (events: [AgentEvent], timestamp: Date?) {
        let started = entry["startedAtMs"]?.doubleValue.map { Date(timeIntervalSince1970: $0 / 1000) }
        let completed = entry["completedAtMs"]?.doubleValue.map { Date(timeIntervalSince1970: $0 / 1000) }
        let timestamp = completed ?? started
        let item = entry["item"] ?? .null
        guard let kind = CodexItemMapper.kind(of: item), let id = item["id"]?.stringValue else {
            return ([.unrecognized(CodexWire.capped(item))], timestamp)
        }
        switch kind {
        case .userMessage:
            let text = CodexItemMapper.userText(item)
            guard text != nil || CodexItemMapper.hasImages(item) else { return ([], timestamp) }
            let images = CodexItemMapper.userImages(item, directory: attachmentDirectory)
            return ([.userMessage(UserMessage(
                id: id, text: text ?? "", parentToolUseID: nil, sentAt: started ?? completed, attachments: images.isEmpty ? nil : images
            ))], timestamp)
        case .agentMessage, .reasoning:
            return (CodexItemMapper.finalBlocks(item, sentAt: completed).map { [.assistantBlocks($0)] } ?? [], timestamp)
        case .tool:
            if isUnfinished(item), let toolUse = CodexItemMapper.toolUse(item) {
                var events: [AgentEvent] = [.assistantBlocks(AssistantBlocks(messageID: id, parentToolUseID: nil, startIndex: 0, blocks: [.toolUse(toolUse)]))]
                if let turnStatus, turnStatus != "inProgress" {
                    events.append(.toolResult(CodexItemMapper.unfinished(toolUseID: id, reason: .turnEnded(status: turnStatus))))
                }
                return (events, timestamp)
            }
            return (CodexItemMapper.toolEvents(item, sentAt: completed) ?? [], timestamp)
        }
    }

    /// A tool item that hasn't completed yet.
    static func isUnfinished(_ item: JSONValue) -> Bool {
        guard case .tool = CodexItemMapper.kind(of: item) else { return false }
        return item["status"]?.stringValue == "inProgress"
    }

    // MARK: Catalog

    /// The visible models of one `model/list` page: id, display name, description and reasoning efforts, the default
    /// model first (`ModelInfo` has no default flag).
    static func models(from page: JSONValue) -> [ModelInfo] {
        let listed = (page["data"]?.arrayValue ?? []).compactMap { model -> (info: ModelInfo, isDefault: Bool)? in
            guard model["hidden"]?.boolValue != true, let id = model["id"]?.stringValue, !id.isEmpty else { return nil }
            let efforts = (model["supportedReasoningEfforts"]?.arrayValue ?? []).compactMap { $0["reasoningEffort"]?.stringValue }
            let info = ModelInfo(
                value: id, resolvedModel: model["model"]?.stringValue, displayName: model["displayName"]?.stringValue ?? id,
                description: model["description"]?.stringValue, effortLevels: efforts.isEmpty ? nil : efforts
            )
            return (info, model["isDefault"]?.boolValue == true)
        }
        return listed.filter(\.isDefault).map(\.info) + listed.filter { !$0.isDefault }.map(\.info)
    }

    /// The whole catalog, page by page; nil when the first page can't be read.
    static func catalog(server: CodexAppServer) async -> [ModelInfo]? {
        var models: [ModelInfo] = []
        var cursor: String?
        for page in 0 ..< maxModelPages {
            guard let answer = await server.request(CodexWire.modelList, params: modelListParams(cursor: cursor)) else {
                return page == 0 ? nil : models
            }
            for model in Self.models(from: answer) where !models.contains(where: { $0.value == model.value }) { models.append(model) }
            guard let next = nextCursor(of: answer, after: cursor) else { break }
            cursor = next
        }
        return models
    }
}
