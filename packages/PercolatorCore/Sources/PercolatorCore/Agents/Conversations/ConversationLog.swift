import Foundation
import os
import PercolatorProtocol
internal import PercolatorStore

/// The daemon's conversation store (ADR 0026/0028): the one writer of the database's conversation tables. Applies the
/// recorder's ops in order on its own serial queue (writes are most of its calls), runs fork copies and deletes after
/// every op queued before them (`sync`), and the daily backups.
///
/// Never in the way of agent work: without a database (newer schema, open failure) or after a failed write it runs on,
/// and each agent gets one warning notice per daemon run.
actor ConversationLog {
    /// Who owns an agent's conversation, and the provider's conversation id if the agent has one; nil = no such agent
    /// (removed, never existed): its rows are dropped.
    typealias OwnerLookup = @Sendable (AgentID) async -> (owner: ConversationOwner, providerConversationID: String?)?
    /// Publishes a notice in the agent's conversation.
    typealias Warn = @Sendable (AgentID, AgentNotice) async -> Void

    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "conversations")

    private let queue = DispatchSerialQueue(label: "dev.percolator.conversations", qos: .utility)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    nonisolated let recorder = ConversationRecorder()
    nonisolated let searcher = HistorySearcher()
    nonisolated let database: DaemonDatabase?
    let store: ConversationStore?
    private let backups: URL?
    /// Said once to every agent that writes, when set: the database is missing or was restored.
    private let problem: String?
    private let owner: OwnerLookup
    private var warn: Warn?
    private let now: @Sendable () -> Date

    private struct AgentState {
        var conversationID: String
        var nextPosition: Int
        /// Store position of each slot of the agent's current turn (`ConversationRecorder.Op.items`).
        var slots: [Int: Int] = [:]
    }

    private var agents: [AgentID: AgentState] = [:]
    private var warned: Set<AgentID> = []
    private var loop: Task<Void, Never>?
    private var backupLoop: Task<Void, Never>?
    /// Set at `shutdown`: the maintenance pass under way stops its long work early.
    private nonisolated let stopping = OSAllocatedUnfairLock(initialState: false)

    init(
        database: DaemonDatabase?, backups: URL?, problem: String?, owner: @escaping OwnerLookup,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.database = database
        store = database.map(ConversationStore.init)
        self.backups = backups
        self.problem = problem
        self.owner = owner
        self.now = now
    }

    /// No database at all (tests that don't record; the recorder's ops are applied and dropped).
    static func disabled() -> ConversationLog {
        ConversationLog(database: nil, backups: nil, problem: nil, owner: { _ in nil })
    }

    /// Opens `paths.databaseFile` (`DaemonDatabaseOpening`); never throws: a database that can't be used gives a log
    /// without one, whose warning says why.
    static func open(paths: PercolatorPaths, owner: @escaping OwnerLookup, now: @escaping @Sendable () -> Date = { Date() }) -> ConversationLog {
        ConversationLog(opened: DaemonDatabaseOpening.open(paths: paths, now: now()), owner: owner, now: now)
    }

    /// A log on the daemon's shared database (`Daemon` opens it once for every store).
    init(opened: DaemonDatabaseOpening, owner: @escaping OwnerLookup, now: @escaping @Sendable () -> Date = { Date() }) {
        switch opened.failure {
        case nil:
            self.init(
                database: opened.database, backups: opened.backups, problem: opened.recovery.map(Self.wording), owner: owner, now: now
            )
        case .newerSchema:
            let text = "Percolator isn't saving this conversation, projects or sessions: a newer version of Percolator wrote its database."
            self.init(database: nil, backups: nil, problem: text, owner: owner, now: now)
        case .openFailed(let reason):
            let text = "Percolator isn't saving this conversation, projects or sessions: its database couldn't be opened (\(reason))."
            self.init(database: nil, backups: nil, problem: text, owner: owner, now: now)
        }
    }

    /// The owner lookup over the daemon's sessions: the session holding the agent, its project and the agent's provider.
    static func owners(in store: StateStore) -> OwnerLookup {
        { [weak store] agent in
            guard let session = await store?.session(owningAgent: agent),
                  let found = session.ownedAgents.first(where: { $0.id == agent }) else { return nil }
            let owner = ConversationOwner(
                agentID: agent.description, sessionID: session.id.description, projectID: session.projectID.description,
                provider: found.resolvedProvider.rawValue
            )
            return (owner, found.conversationID)
        }
    }

    static func wording(_ recovery: DatabaseRecovery) -> String {
        switch recovery {
        case let .restored(backup, damaged):
            "Percolator's database was damaged and was restored from its backup \(backup.lastPathComponent): history, " +
                "projects and sessions after it are lost, and devices must be paired again. " +
                "The damaged file is kept at \(damaged.path)."
        case .startedEmpty(let damaged):
            "Percolator's database was damaged and no backup could be restored, so history, projects, sessions, accounts, " +
                "and paired devices start empty. The damaged file is kept at \(damaged.path)."
        }
    }

    /// Starts applying the recorder's ops; `warn` publishes the notices.
    func start(warn: @escaping Warn) {
        self.warn = warn
        guard loop == nil else { return }
        let ops = recorder.ops
        loop = Task { [weak self] in
            for await op in ops {
                guard let self else { return }
                await self.apply(op)
            }
        }
    }

    /// Returns once every op queued before the call is applied (none queued, or not started: at once).
    func sync() async {
        guard loop != nil else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            recorder.enqueue(.barrier { continuation.resume() })
        }
    }

    /// Flushes every agent's open turn, applies everything queued and stops backups (daemon shutdown); returns once no
    /// backup is writing (one under way finishes first).
    func shutdown() async {
        recorder.finishAll()
        await sync()
        let backups = backupLoop
        backupLoop = nil
        stopping.withLock { $0 = true }
        backups?.cancel()
        await backups?.value
    }

    // MARK: Ops

    private func apply(_ op: ConversationRecorder.Op) async {
        switch op {
        case .barrier(let resume):
            resume()
        case let .items(agent, items):
            guard let (id, writes) = await rows(items, of: agent) else { return }
            await perform(for: agent) { try $0.write(writes, to: id) }
        case let .prompt(agent, items, queued):
            guard let (id, writes) = await rows(items, of: agent), let database, let found = await owner(agent),
                  let session = SessionID(string: found.owner.sessionID) else { return }
            await perform(for: agent) { _ in
                try database.write { tx in
                    try tx.writeConversation(writes, to: id)
                    try tx.dequeuePrompt(queued, of: agent, in: session)
                }
            }
        case let .toolResult(agent, result):
            guard let state = await state(for: agent) else { return }
            await perform(for: agent) { try $0.write([.toolResult(try ConversationRows.row(result, at: now()))], to: state.conversationID) }
        case let .providerConversationID(agent, id):
            guard let state = await state(for: agent) else { return }
            await perform(for: agent) { try $0.setProviderConversationID(id, of: state.conversationID) }
        case let .info(agent, info):
            guard let state = await state(for: agent) else { return }
            await perform(for: agent) { try $0.setInfo(try ConversationRows.encoder().encode(info), of: state.conversationID) }
        case .flush(let agent):
            agents[agent]?.slots = [:]
        case .end(let agent):
            let known = agents.removeValue(forKey: agent)?.conversationID
            let date = now()
            await perform(for: agent) { store in
                guard let id = try known ?? store.openConversation(agentID: agent.description)?.id else { return }
                try store.endConversation(id, at: date)
            }
        }
    }

    /// The writes for `items` of the agent's current turn, each at its slot's store position; nil without a conversation.
    private func rows(
        _ items: [(slot: Int, item: ConversationItem)], of agent: AgentID
    ) async -> (conversationID: String, writes: [ConversationWrite])? {
        guard var state = await state(for: agent) else { return nil }
        var writes: [ConversationWrite] = []
        for (slot, item) in items {
            let position = state.slots[slot] ?? state.nextPosition
            if state.slots[slot] == nil {
                state.slots[slot] = position
                state.nextPosition += 1
            }
            do { writes.append(.item(try ConversationRows.row(item, at: position))) } catch {
                Self.logger.error("Couldn't encode an item: \(error.localizedDescription, privacy: .public)")
            }
        }
        agents[agent] = state
        return (state.conversationID, writes)
    }

    /// The agent's open conversation, opened (or created) at its first write this run; nil without a database or owner.
    private func state(for agent: AgentID) async -> AgentState? {
        if let state = agents[agent] { return state }
        if let problem { await warnOnce(agent, problem) }
        guard let store, let found = await owner(agent) else { return nil }
        // Re-checked after the await: another op may have opened it meanwhile.
        if let state = agents[agent] { return state }
        do {
            let record = try store.openConversation(for: found.owner, newID: UUID().uuidString.lowercased(), at: now())
            if let providerID = found.providerConversationID, record.providerConversationID == nil {
                try store.setProviderConversationID(providerID, of: record.id)
            }
            let state = AgentState(conversationID: record.id, nextPosition: try store.nextPosition(of: record.id))
            agents[agent] = state
            return state
        } catch {
            await failed(agent, error)
            return nil
        }
    }

    /// Runs `work` on the store, once more if it throws (a busy database); then drops it and warns.
    private func perform(for agent: AgentID, _ work: (ConversationStore) throws -> Void) async {
        guard let store else { return }
        do {
            try work(store)
        } catch {
            do { try work(store) } catch { await failed(agent, error) }
        }
    }

    private func failed(_ agent: AgentID, _ error: any Error) async {
        Self.logger.error("Couldn't save \(agent, privacy: .public)'s conversation: \(error.localizedDescription, privacy: .public)")
        await warnOnce(agent, "Part of this conversation couldn't be saved to history (\(error.localizedDescription)).")
    }

    private func warnOnce(_ agent: AgentID, _ text: String) async {
        guard let warn, warned.insert(agent).inserted else { return }
        await warn(agent, AgentNotice(level: .warning, text: text, sentAt: now()))
    }

    // MARK: Fork, deletes

    /// Copies the rows of `source`'s conversation holding reply `messageID` through the end of its turn into a new open
    /// conversation of `owner` (the fork's agent) with the fork's provider id. Without such rows (a conversation from
    /// before the store) the fork starts empty. Never throws: the provider fork already succeeded.
    func fork(
        source: AgentID, messageID: String, into agent: AgentID, of session: Session, providerConversationID: String
    ) async {
        let owner = ConversationOwner(
            agentID: agent.description, sessionID: session.id.description, projectID: session.projectID.description,
            provider: (session.agents.first { $0.id == agent }?.resolvedProvider ?? .claude).rawValue
        )
        await sync()
        guard let store else { return }
        let date = now()
        do {
            let record = ConversationRecord(
                id: UUID().uuidString.lowercased(), owner: owner, providerConversationID: providerConversationID, startedAt: date
            )
            if let found = try store.locate(messageID: messageID, agentID: source.description) {
                try store.fork(found.conversationID, through: try Self.turnEnd(after: found, in: store), into: record)
            } else {
                _ = try store.openConversation(for: owner, newID: record.id, at: date)
                try store.setProviderConversationID(providerConversationID, of: record.id)
            }
        } catch {
            Self.logger.error("Couldn't copy \(source, privacy: .public)'s rows to its fork: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// The last position of the turn holding `found`: its result or exit, or the item before the next turn's prompt
    /// (a turn interrupted without a result), whichever comes first; else the conversation's last item (the provider fork keeps no more).
    private static func turnEnd(after found: (conversationID: String, position: Int), in store: ConversationStore) throws -> Int {
        let id = found.conversationID
        let end = try store.firstPosition(of: ["turnResult", "processExit"], from: found.position, in: id)
        // A subagent's prompt and a message the running turn read (#1512) are `.user` items inside the turn, not the next turn's.
        let decoder = PercolatorJSON.decoder()
        let nextPrompt = try store.items(of: id, kind: "user", from: found.position + 1).first { row in
            guard case .user(let message) = try? decoder.decode(ConversationItem.self, from: row.payload) else { return false }
            return message.startsTurn
        }.map { $0.position - 1 }
        if let cut = [end, nextPrompt].compactMap(\.self).min() { return cut }
        return try store.nextPosition(of: id) - 1
    }

    /// Deletes the project's conversations (`removeProject`) once everything queued is applied.
    func deleteConversations(projectID: ProjectID) async {
        await sync()
        dropState { $0.projectID == projectID.description }
        await deleteLogged { try $0.deleteConversations(projectID: projectID.description) }
    }

    /// Deletes the session's conversations (a failed create's `removeSession`).
    func deleteConversations(sessionID: SessionID) async {
        await sync()
        dropState { $0.sessionID == sessionID.description }
        await deleteLogged { try $0.deleteConversations(sessionID: sessionID.description) }
    }

    private func dropState(where matches: (ConversationOwner) -> Bool) {
        guard let store else { return }
        for (agent, state) in agents {
            if let record = try? store.conversation(state.conversationID), matches(record.owner) { agents[agent] = nil }
        }
    }

    private func deleteLogged(_ work: (ConversationStore) throws -> Int) async {
        guard let store else { return }
        do { _ = try work(store) } catch {
            Self.logger.error("Couldn't delete conversations: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: Reads (#869)

    /// A stored part of a conversation: its items from `conversation.baseIndex` (= their ordinals: rows below them, never
    /// their positions, which may have gaps), their tool results and the stored header. `hasOlder`: rows exist below it.
    struct StoredWindow: Sendable, Equatable {
        var conversationID: String
        var conversation: Conversation
        var hasOlder: Bool
    }

    /// The newest rows of the agent's open conversation within `maxBytes` of payload (the newest row always); nil without
    /// a database or an open conversation (cleared, never written). Applies everything queued first. Throws when the
    /// store can't be read: an empty window would hide the stored rows until the next eviction.
    func recent(of agent: AgentID, maxBytes: Int) async throws -> StoredWindow? {
        await sync()
        guard let store else { return nil }
        guard let record = try Self.logged(agent.description, { try store.openConversation(agentID: agent.description) }) else { return nil }
        var window = try Self.window(of: record.id, before: nil, maxCount: nil, maxBytes: maxBytes, in: store)
        window.conversation.info = record.info.flatMap { try? PercolatorJSON.decoder().decode(AgentSessionInfo.self, from: $0) }
        return window
    }

    /// Up to `maxCount` rows of conversation `id` just below ordinal `before`, within `maxBytes` of payload (the newest row
    /// always); empty below the first row; nil without a database or on a read failure.
    func page(_ id: String, before: Int, maxCount: Int, maxBytes: Int) async -> StoredWindow? {
        guard let store else { return nil }
        return try? Self.window(of: id, before: before, maxCount: maxCount, maxBytes: maxBytes, in: store)
    }

    /// The stored results of calls `ids` of conversation `id`, by tool-use id (#1704); nil without a database or on a read
    /// failure (an id with no row is just absent).
    func toolResults(_ id: String, ids: [String]) async -> [String: ToolResult]? {
        guard let store else { return nil }
        return try? Self.logged(id) {
            let rows = try store.toolResults(of: id, toolUseIDs: ids)
            return ConversationRows.conversation(items: [], results: rows) { try? store.blob($0) }.toolResults
        }
    }

    /// The newest prompt that starts a turn among conversation `id`'s rows below ordinal `before`, and the ordinal of the
    /// newest turn result after it (#1610); nil without one, without a database or on a read failure.
    func lastTurn(_ id: String, before: Int) async -> CutTurn? {
        guard let store else { return nil }
        return try? Self.logged(id) {
            let decoder = PercolatorJSON.decoder()
            var prompt: UserMessage?
            guard let start = try store.lastOrdinal(of: id, kind: "user", beforeOrdinal: before, where: { row in
                guard case .user(let message) = try? decoder.decode(ConversationItem.self, from: row.payload), message.startsTurn,
                      !message.isInterruptMarker else { return false }
                prompt = message
                return true
            }), let prompt else { return nil }
            let result = try store.lastOrdinal(of: id, kind: "turnResult", beforeOrdinal: before) { _ in true }
            return CutTurn(prompt: prompt, resultIndex: result.flatMap { $0 > start ? $0 : nil })
        }
    }

    /// Up to `limit` assistant rows of conversation `id` below ordinal `before` and above position `after`, decoded, with
    /// the last row's position to continue from; nil without a database or on a read failure. The touched-paths scan
    /// reads the rows below the hub in chunks this way: only assistant items carry tool uses, and no tool result,
    /// picture or blob is read.
    func assistantItems(_ id: String, before: Int, after: Int?, limit: Int) async -> (items: [ConversationItem], last: Int?)? {
        guard let store else { return nil }
        guard let rows = try? Self.logged(id, { try store.items(of: id, kind: "assistant", beforeOrdinal: before, after: after, limit: limit) }) else {
            return nil
        }
        let decoder = PercolatorJSON.decoder()
        return (rows.compactMap { try? decoder.decode(ConversationItem.self, from: $0.payload) }, rows.last?.position)
    }

    /// The newest turn result of the agent's open conversation (idle compaction arms from it at startup); nil without one.
    func lastTurnResult(of agent: AgentID) async -> TurnResult? {
        await sync()
        guard let store, let record = try? store.openConversation(agentID: agent.description),
              let row = try? store.lastItem(of: record.id, kind: "turnResult"),
              case .turnResult(let result) = try? PercolatorJSON.decoder().decode(ConversationItem.self, from: row.payload) else { return nil }
        return result
    }

    private static func window(of id: String, before: Int?, maxCount: Int?, maxBytes: Int, in store: ConversationStore) throws -> StoredWindow {
        try logged(id) {
            let (first, items) = try store.items(of: id, beforeOrdinal: before, maxBytes: maxBytes, maxCount: maxCount)
            var conversation = ConversationRows.conversation(items: items, results: []) { _ in nil }
            conversation.baseIndex = first
            let ids = conversation.items.flatMap(ConversationWindow.toolUseIDs(in:))
            let results = try store.toolResults(of: id, toolUseIDs: ids)
            conversation.toolResults = ConversationRows.conversation(items: [], results: results) { try? store.blob($0) }.toolResults
            return StoredWindow(conversationID: id, conversation: conversation, hasOlder: first > 0)
        }
    }

    /// Runs a read of conversation (or agent) `id`, logging a failure before rethrowing it.
    private static func logged<T>(_ id: String, _ read: () throws -> T) throws -> T {
        do { return try read() } catch {
            Self.logger.error("Couldn't read conversation \(id, privacy: .public): \(error.localizedDescription, privacy: .public)")
            throw error
        }
    }

    // MARK: Reads (tests)

    /// The agent's stored conversations, oldest first, each rebuilt (`ConversationRows.conversation`).
    func conversations(of agent: AgentID) async -> [(record: ConversationRecord, conversation: Conversation)] {
        await sync()
        guard let store, let records = try? store.conversations(agentID: agent.description) else { return [] }
        return records.map { record in
            let items = (try? store.items(of: record.id)) ?? []
            let results = (try? store.toolResults(of: record.id)) ?? []
            return (record, ConversationRows.conversation(items: items, results: results) { try? store.blob($0) })
        }
    }

    // MARK: Backups

    /// One maintenance pass: `database` into the backup folder at `now`; `stopping` turns true at shutdown (work that may
    /// stop half-way checks it). Blocking: runs on `BlockingIO`.
    typealias BackUp = @Sendable (_ database: DaemonDatabase, _ backups: URL, _ now: Date, _ stopping: @Sendable () -> Bool) throws -> Void

    /// How long tool output is kept (#1278); older results keep their row and call, the output goes.
    static let toolOutputRetention: TimeInterval = 30 * 24 * 60 * 60

    /// The hourly pass: ages out tool output past `toolOutputRetention` (stops between chunks at shutdown), then backs
    /// up when due (a smaller copy); no backup once stopping.
    static let maintain: BackUp = { database, backups, now, stopping in
        do {
            let aged = try ConversationStore(database).ageOutToolResults(
                writtenBefore: now.addingTimeInterval(-toolOutputRetention), stop: stopping, replace: ConversationRows.agedOut
            )
            if aged > 0 { logger.log("Aged out the output of \(aged, privacy: .public) tool results") }
        } catch {
            // Never in the way of the backup.
            logger.error("Tool output age-out failed: \(error.localizedDescription, privacy: .public)")
        }
        guard !stopping() else { return }
        try backUpWhenDue(database, backups, now, stopping)
    }

    /// Backs up when the newest backup is a day old, rotating out the oldest.
    static let backUpWhenDue: BackUp = { database, backups, now, _ in
        guard BackupRotation.isDue(in: backups, now: now) else { return }
        _ = try BackupRotation.backUp(database, into: backups, now: now)
    }

    /// Runs `backUp` (default `maintain`: age-out, then a backup whenever the newest is a day old) every `interval` on
    /// `clock`, until `shutdown`.
    func startBackups(clock: any Clock<Duration>, interval: Duration = .seconds(3600), backUp: @escaping BackUp = maintain) {
        guard backupLoop == nil, let database, let backups else { return }
        let now = now
        let stopping = stopping
        backupLoop = Task {
            while !Task.isCancelled {
                // Run to completion even when cancelled (#1054): `shutdown` awaits this loop, so a stopped daemon's
                // `.partial` is renamed or removed before the home's lock goes. Long work checks `stopping` instead.
                let result = await BlockingIO.runToCompletion {
                    Result { try backUp(database, backups, now()) { stopping.withLock { $0 } } }
                }
                if case .failure(let error) = result {
                    Self.logger.error("Database backup failed: \(error.localizedDescription, privacy: .public)")
                }
                do { try await clock.sleep(for: interval) } catch { return }
            }
        }
    }

    /// Allocated bytes of the database (file + WAL companions) and of its backup folder; nil for what doesn't exist.
    /// Blocking: callers run it on `BlockingIO`.
    nonisolated static func sizes(paths: PercolatorPaths) -> (database: Int64?, backups: Int64?) {
        let manager = FileManager.default
        let files = [paths.databaseFile.path, paths.databaseFile.path + "-wal", paths.databaseFile.path + "-shm"]
            .filter { manager.fileExists(atPath: $0) }
        let backups = paths.databaseBackupsRoot.path
        return (
            files.isEmpty ? nil : files.map { DiskSizer.allocatedBytes(of: $0) }.reduce(0, +),
            manager.fileExists(atPath: backups) ? DiskSizer.allocatedBytes(of: backups) : nil
        )
    }
}
