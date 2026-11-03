import Foundation
import PercolatorProtocol

/// A Codex thread's history, read through a short-lived app-server (`CodexAppServer`), never from rollout files (their
/// format is private), never with the deprecated full-history reads (`thread/read includeTurns`, a `thread/resume`
/// with turns) and never with a resume at all: Codex (0.165.0) refuses a second writer ("already has an active writer")
/// while the agent's own idle server or a `codex resume` TUI holds the thread, and its reads work from any process
/// without one. A metadata-only `thread/read` gives the thread's model and effort, `thread/items/list` pages its items
/// and `thread/turns/list` says how each turn ended. Items map through `CodexItemMapper`, as on a live turn.
enum CodexHistory {
    /// Items per `thread/items/list` page, turns per `thread/turns/list` page.
    static let pageSize = 100
    /// Pages read at most per listing (a cursor that never ends can't hold a read forever).
    static let maxPages = 1000
    /// Threads per `thread/list` page, and pages read at most for an adoption.
    static let threadPageSize = 50
    static let maxThreadPages = 4
    /// `model/list` pages read at most.
    static let maxModelPages = 8

    // MARK: Requests

    /// A metadata-only `thread/read` (no `includeTurns`): the thread's id, cwd, model and effort; an error for a thread
    /// Codex doesn't have ("thread not loaded").
    static func readParams(threadID: String) -> [String: JSONValue] {
        ["threadId": .string(threadID)]
    }

    /// One page of the thread's items, `descending` newest first (default: oldest first), from `cursor` (an opaque string
    /// from an earlier page).
    static func itemsParams(threadID: String, descending: Bool, cursor: String?, limit: Int = pageSize) -> [String: JSONValue] {
        var params: [String: JSONValue] = [
            "threadId": .string(threadID), "limit": .number(Double(limit)), "sortDirection": .string(descending ? "desc" : "asc"),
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

    /// One page of the threads whose cwd is one of `cwds`, newest first by creation.
    static func threadListParams(cwds: [String], cursor: String?) -> [String: JSONValue] {
        var params: [String: JSONValue] = [
            "cwd": .array(cwds.map(JSONValue.string)), "limit": .number(Double(threadPageSize)),
            "sortKey": .string("created_at"), "sortDirection": .string("desc"),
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
            guard let answer = await server.request(CodexWire.threadItemsList, params: itemsParams(threadID: threadID, descending: true, cursor: cursor)) else {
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

    // MARK: Adoption

    /// The threads in `cwds` created at or after `since` (to the second Codex keeps), newest first, minus `excluding`;
    /// nil when the list can't be read.
    static func threadsCreated(since: Date, cwds: [String], excluding: Set<String>, server: CodexAppServer) async -> [String]? {
        let floor = since.timeIntervalSince1970.rounded(.down)
        var found: [String] = []
        var cursor: String?
        for page in 0 ..< maxThreadPages {
            guard let answer = await server.request(CodexWire.threadList, params: threadListParams(cwds: cwds, cursor: cursor)) else {
                return page == 0 ? nil : found
            }
            var older = false
            for thread in answer["data"]?.arrayValue ?? [] {
                guard let id = thread["id"]?.stringValue, let created = thread["createdAt"]?.doubleValue else { continue }
                guard created >= floor else {
                    older = true
                    continue
                }
                if !excluding.contains(id), CodexProvider.isValidConversationID(id), !found.contains(id) { found.append(id) }
            }
            // Newest first: once a page reaches older threads, the rest are older still.
            guard !older, let next = nextCursor(of: answer, after: cursor) else { break }
            cursor = next
        }
        return found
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

/// Follows a Codex thread during a hand-off (`codex resume` in a terminal writes it): `start()` opens a short-lived
/// app-server and reads the thread's newest page with nothing before it (a resume would be refused while the TUI is
/// the thread's writer; `thread/items/list` sees what another process writes) (already in the conversation: every item on it counts as
/// seen, a tool item left unfinished by an earlier turn included), then every `interval` (`CodexProvider` makes it at
/// least `mirrorMinimumInterval`) pages `thread/items/list` forward (oldest first) from there, publishing each item it
/// hasn't seen. A tool item still running waits until it completes, holding the cursor, but only while its turn is the
/// newest: once a later item of another turn is listed its turn has ended, and it is published as the rebuild shows it
/// (the open row, closed `unfinished(.turnEnded(status: nil))`). Caught up (the last page, nothing waiting), it re-anchors
/// at the newest item (`sortDirection: desc, limit: 1`, whose `backwardsCursor` includes that item, as its `nextCursor`
/// doesn't) when that item is one it has seen, so the next poll re-reads one item rather than the whole page. A forward
/// page from a `backwardsCursor` starts with that anchor item again: it is skipped as seen, never waited on. `stop()` cancels a start still under
/// way, makes one last read and terminates the process. Nothing is spawned before `start()`; a stopped mirror never
/// starts again.
actor CodexHistoryMirror: HistoryMirror {
    private let configuration: ProcessConfiguration
    private let threadID: String
    private let interval: Duration
    private let timeout: Duration
    private let registry: ProcessGroupRegistry
    private let attachmentDirectory: URL?
    private let publish: @Sendable (AgentEvent) -> Void

    private var server: CodexAppServer?
    private var started = false
    private var stopped = false
    /// The thread's end is known: polls may run.
    private var ready = false
    private var startup: Task<Void, Never>?
    private var polling: Task<Void, Never>?
    /// Where the next forward page starts (nil: from the thread's first item).
    private var cursor: String?
    private var seen: Set<String> = []

    init(
        configuration: ProcessConfiguration, threadID: String, interval: Duration, timeout: Duration, registry: ProcessGroupRegistry, attachmentDirectory: URL? = nil,
        publish: @escaping @Sendable (AgentEvent) -> Void
    ) {
        self.configuration = configuration
        self.threadID = threadID
        self.interval = interval
        self.timeout = timeout
        self.registry = registry
        self.attachmentDirectory = attachmentDirectory
        self.publish = publish
    }

    func start() async {
        guard !started, !stopped else { return }
        started = true
        let task = Task { await self.open() }
        startup = task
        await task.value
        guard ready, !stopped else { return }
        let interval = interval
        polling = Task {
            while !Task.isCancelled {
                do { try await Task.sleep(for: interval) } catch { return }
                await self.poll()
            }
        }
    }

    /// Opens the server and marks the thread's newest page as seen (no resume: the TUI is the thread's writer).
    private func open() async {
        guard let server = await CodexAppServer.open(configuration, timeout: timeout, registry: registry) else { return }
        self.server = server
        guard !stopped,
              let newest = await server.request(
                  CodexWire.threadItemsList, params: CodexHistory.itemsParams(threadID: threadID, descending: true, cursor: nil)
              ) else { return }
        // All of it is in the conversation already, an item an earlier turn left unfinished too (the agent was idle, so
        // that turn ended and the conversation closed the row): the forward read from the anchor lists the newest again.
        for entry in newest["data"]?.arrayValue ?? [] {
            if let id = entry["item"]?["id"]?.stringValue { seen.insert(id) }
        }
        // The newest item's position, for reading forward: the `backwardsCursor` (it includes that item; the page's
        // `nextCursor` reads on to older ones). nil for an empty thread: from its start.
        cursor = newest["backwardsCursor"]?.stringValue
        ready = !stopped
    }

    /// A tool item still running, and the cursor of the page that listed it.
    private struct Waiting {
        var entry: JSONValue
        var turnID: String?
        var pageCursor: String?
    }

    /// Reads forward from `cursor`, publishing what is new. The cursor moves on to the first page still holding an item
    /// of the newest turn that runs, else to the newest item (`reanchor`), else to the last page read.
    private func poll() async {
        guard ready, let server else { return }
        var pageCursor = cursor
        var waiting: [String: Waiting] = [:]
        var order: [String] = []
        var published = false
        var lastPageCount = 0
        var pages = 0
        defer {
            let held = order.compactMap { waiting[$0] }.first
            if let held { cursor = held.pageCursor } else if pages > 0 { cursor = pageCursor }
        }
        for _ in 0 ..< CodexHistory.maxPages {
            guard let page = await server.request(
                CodexWire.threadItemsList, params: CodexHistory.itemsParams(threadID: threadID, descending: false, cursor: pageCursor)
            ) else { return }
            let data = page["data"]?.arrayValue ?? []
            lastPageCount = data.count
            for entry in data {
                let turnID = entry["turnId"]?.stringValue
                // A later item of another turn: the running items' turns have ended.
                for id in order where waiting[id].map({ $0.turnID != turnID }) == true {
                    if let ended = waiting.removeValue(forKey: id) { publishEnded(ended.entry, id: id) }
                    published = true
                }
                order.removeAll { waiting[$0] == nil }
                let item = entry["item"] ?? .null
                guard let id = item["id"]?.stringValue, !seen.contains(id) else { continue }
                if CodexHistory.isUnfinished(item) {
                    if waiting[id] == nil {
                        waiting[id] = Waiting(entry: entry, turnID: turnID, pageCursor: pageCursor)
                        order.append(id)
                    }
                    continue
                }
                seen.insert(id)
                published = true
                for event in CodexHistory.events(for: entry, turnStatus: nil, attachmentDirectory: attachmentDirectory).events { publish(event) }
            }
            pages += 1
            guard let next = CodexHistory.nextCursor(of: page, after: pageCursor) else { break }
            pageCursor = next
        }
        // Caught up with nothing running: re-anchor at the newest item, unless the poll only re-read it.
        guard waiting.isEmpty, published || pages > 1 || lastPageCount > 1, let anchor = await reanchor(server) else { return }
        pageCursor = anchor
    }

    /// The newest item's `backwardsCursor` (`desc`, one item) when that item is one already seen, so reading forward from
    /// it loses nothing; nil otherwise (an item arrived since the forward read: the next poll reads it from where it is).
    private func reanchor(_ server: CodexAppServer) async -> String? {
        guard let latest = await server.request(
            CodexWire.threadItemsList, params: CodexHistory.itemsParams(threadID: threadID, descending: true, cursor: nil, limit: 1)
        ), let newest = latest["data"]?.arrayValue?.first?["item"]?["id"]?.stringValue, seen.contains(newest),
        let anchor = latest["backwardsCursor"]?.stringValue, !anchor.isEmpty else { return nil }
        return anchor
    }

    /// A running tool item whose turn has ended, as the rebuild shows it: the open row, closed as unfinished.
    private func publishEnded(_ entry: JSONValue, id: String) {
        seen.insert(id)
        for event in CodexHistory.events(for: entry, turnStatus: nil, attachmentDirectory: attachmentDirectory).events { publish(event) }
        publish(.toolResult(CodexItemMapper.unfinished(toolUseID: id, reason: .turnEnded(status: nil))))
    }

    func stop() async {
        guard !stopped else { return }
        stopped = true
        // A start still waiting on a hung server gives up now rather than after its timeouts.
        startup?.cancel()
        await startup?.value
        polling?.cancel()
        await polling?.value
        polling = nil
        // What the TUI wrote just before it went.
        if ready { await poll() }
        ready = false
        await server?.close()
        server = nil
    }
}
