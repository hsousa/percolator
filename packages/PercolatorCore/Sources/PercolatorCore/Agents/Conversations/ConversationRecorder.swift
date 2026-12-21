import Foundation
import PercolatorProtocol
import Synchronization

/// Turns each agent's published events into store writes (ADR 0028), in publish order. It folds the events of the
/// current turn only (from the last flush) into its own `Conversation`, so the hub's seeded or paged history never
/// enters it: the store holds the live stream only.
///
/// Write rule: an item is written once the next item starts (it is complete); an item changed after it was written (a
/// subagent's message streaming beside later items, a late `sentAt`) is written again at the next item start or flush;
/// turn end, exit, clear and `finish` flush every unwritten change. A tool result is written when it arrives.
///
/// `record` runs under `ConversationHub`'s lock: it only folds and yields, never waits.
final class ConversationRecorder: Sendable {
    enum Op: Sendable {
        /// Items of the agent's current turn by their index in it (`slot`): the log maps slots to store positions.
        case items(AgentID, [(slot: Int, item: ConversationItem)])
        /// `items` holding the prompt row of dispatched queued prompt `queued`: written in one transaction with its
        /// removal from the stored queue (#1002).
        case prompt(AgentID, [(slot: Int, item: ConversationItem)], queued: String)
        case toolResult(AgentID, ToolResult)
        case providerConversationID(AgentID, String)
        /// The session header a start reported (#869: a cold read shows it).
        case info(AgentID, AgentSessionInfo)
        /// The turn's items are all written: the next item starts a new turn's slots.
        case flush(AgentID)
        /// `agent.clear`: the agent's conversation ends; its next write opens a new one.
        case end(AgentID)
        /// Resumes once every op before it is applied (`ConversationLog.sync`).
        case barrier(@Sendable () -> Void)
    }

    private struct Turn {
        var fold = Conversation()
        /// Slots changed since they were last written.
        var dirty: Set<Int> = []
    }

    private let turns = Mutex<[AgentID: Turn]>([:])
    private let continuation: AsyncStream<Op>.Continuation
    let ops: AsyncStream<Op>

    init() {
        (ops, continuation) = AsyncStream.makeStream(of: Op.self)
    }

    // Every method yields inside the `turns` lock: a flush (`finish`, `finishAll`, not under the hub's lock) and a
    // late `record` must reach the stream in the order they changed the turn, or the log maps a new turn's slot 0 to
    // the old turn's position. A yield only enqueues: it never waits for the consumer.

    func record(_ event: AgentEvent, for agent: AgentID, queued: String? = nil) {
        turns.withLock { turns in
            var turn = turns.removeValue(forKey: agent) ?? Turn()
            defer { turns[agent] = turn.fold.items.isEmpty && turn.dirty.isEmpty ? nil : turn }
            var ops = Self.apply(event, to: &turn, agent: agent)
            if let queued, !turn.fold.items.isEmpty {
                // Written now, not at the next item: the prompt leaves the queue as its row appears. It stays dirty.
                let items = turn.dirty.union([turn.fold.items.count - 1])
                ops.append(.prompt(agent, Self.items(items, of: turn.fold), queued: queued))
            }
            for op in ops { continuation.yield(op) }
        }
    }

    /// Flushes the agent's unwritten items (archive, forget, shutdown).
    func finish(_ agent: AgentID) {
        turns.withLock { turns in
            guard var turn = turns.removeValue(forKey: agent) else { return }
            for op in Self.flush(&turn, agent: agent) { continuation.yield(op) }
        }
    }

    func finishAll() {
        turns.withLock { turns in
            for agent in Array(turns.keys).sorted(by: { $0.description < $1.description }) {
                guard var turn = turns.removeValue(forKey: agent) else { continue }
                for op in Self.flush(&turn, agent: agent) { continuation.yield(op) }
            }
        }
    }

    func enqueue(_ op: Op) {
        continuation.yield(op)
    }

    private static func apply(_ event: AgentEvent, to turn: inout Turn, agent: AgentID) -> [Op] {
        var out: [Op] = []
        switch event {
        case .conversationCleared:
            out = flush(&turn, agent: agent)
            out.append(.end(agent))
            return out
        case .toolResult(let result):
            out.append(.toolResult(agent, result))
        case .sessionStarted(let info):
            if !info.conversationID.isEmpty { out.append(.providerConversationID(agent, info.conversationID)) }
            out.append(.info(agent, info))
        default:
            break
        }
        let before = turn.fold.items.count
        turn.fold.apply(event)
        let after = turn.fold.items.count
        if let id = messageID(of: event),
           let index = turn.fold.items.lastIndex(where: { if case let .assistant(message) = $0 { message.id == id } else { false } }) {
            turn.dirty.insert(index)
        }
        // A quick reply (#1512) to a message of an earlier turn isn't stored: its turn's rows are written.
        if case .quickReply(let reply) = event,
           let index = turn.fold.items.lastIndex(where: { if case let .user(message) = $0 { message.id == reply.messageID } else { false } }) {
            turn.dirty.insert(index)
        }
        turn.dirty.formUnion(before..<after)
        switch event {
        case .turnCompleted, .processExited:
            out += flush(&turn, agent: agent)
        default:
            if after > before {
                // Everything but the newest item is complete; the newest waits for the next item or the turn's end.
                let ready = turn.dirty.filter { $0 < after - 1 }
                turn.dirty.subtract(ready)
                if let op = itemsOp(ready, of: turn.fold, agent: agent) { out.append(op) }
            }
        }
        return out
    }

    private static func flush(_ turn: inout Turn, agent: AgentID) -> [Op] {
        var out: [Op] = []
        if let op = itemsOp(turn.dirty, of: turn.fold, agent: agent) { out.append(op) }
        if !turn.fold.items.isEmpty { out.append(.flush(agent)) }
        turn = Turn()
        return out
    }

    private static func itemsOp(_ slots: Set<Int>, of fold: Conversation, agent: AgentID) -> Op? {
        let items = items(slots, of: fold)
        return items.isEmpty ? nil : .items(agent, items)
    }

    private static func items(_ slots: Set<Int>, of fold: Conversation) -> [(slot: Int, item: ConversationItem)] {
        slots.sorted().filter { $0 < fold.items.count }.map { (slot: $0, item: fold.items[$0]) }
    }

    private static func messageID(of event: AgentEvent) -> String? {
        switch event {
        case .messageStarted(let start): start.messageID
        case .blockStarted(let start): start.messageID
        case .blockDelta(let delta): delta.messageID
        case .assistantBlocks(let blocks): blocks.messageID
        default: nil
        }
    }
}
