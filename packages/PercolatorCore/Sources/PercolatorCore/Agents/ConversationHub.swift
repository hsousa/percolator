import Foundation
import os
import PercolatorProtocol
import Synchronization

/// Each agent's conversation plus its subscribers. Folding an event and fanning it out happen under one
/// lock, so a subscriber's snapshot and the events that follow it never overlap or leave a gap.
///
/// Separate from `EventHub` on purpose: agent output is high-volume (streamed text deltas) and only
/// matters to clients showing that agent, while `EventHub` carries small state changes to everyone.
///
/// Seq assignment, fold and fan-out, and a subscribe's snapshot plus registration, all happen under `channels`' lock.
/// A consumer can go away during a delivery made under that lock, so ending only flags its `HubSubscriber`; see there.
///
/// Bounds: a snapshot carries at most `ConversationWindow.snapshotByteBudget` of items and a history page
/// `ConversationWindow.byteBudget`, and a channel nobody follows is dropped (`evict`) and rebuilt from the transcript on
/// its next use (recent part first, the rest on demand: `Older`).
final class ConversationHub: Sendable {
    /// Events a subscriber may have queued before it is considered too slow and cut off.
    static let defaultCapacity = 4096

    /// Hands every channel its own `generation`, hub-wide (a dropped and recreated channel never repeats one).
    private static let generations = Atomic<UInt64>(0)

    /// The part of an agent's history a recent-first load (#648) left out: the provider's `OlderHistory`, read on demand.
    struct Older: Hashable, Sendable {
        var history: OlderHistory
        /// Turn results recorded before this belong to the older part (the loaded part's merge left them out); nil when
        /// the loaded part has no timed record.
        var turnsBefore: Date?
    }

    private struct Channel {
        /// Unique per channel: a conversation evicted, removed (archive, clear) and rebuilt comes back under another one.
        let generation = ConversationHub.generations.add(1, ordering: .relaxed).newValue
        let sizes: ItemSizes
        var conversation = Conversation()
        /// History older than `conversation` that isn't loaded yet; snapshots and pages say `hasMore` while it is set.
        var older: Older?
        var seq: UInt64 = 0
        /// Set once an event is published or a transcript seeded; a bare subscription doesn't count.
        var loaded = false
        var subscribers: [UUID: HubSubscriber<AgentStreamEvent>] = [:]
        /// Last publish, seed, subscribe, page, touch or follower leaving; eviction waits for it to age.
        var lastUsed = ContinuousClock.now

        /// Nobody follows the channel and it hasn't been used since `deadline`. Prunes ended subscribers first, so a
        /// follower whose stream went away doesn't keep the channel.
        mutating func isIdle(since deadline: ContinuousClock.Instant) -> Bool {
            pruneEnded()
            return lastUsed <= deadline && subscribers.isEmpty
        }

        /// Folds and fans out `event`; returns the subscribers that overflowed (already removed).
        mutating func append(_ event: AgentEvent, agent: AgentID) -> [HubSubscriber<AgentStreamEvent>] {
            conversation.apply(event)
            seq += 1
            loaded = true
            lastUsed = .now
            let streamed = AgentStreamEvent(agentID: agent, seq: seq, event: event)
            var overflowed: [HubSubscriber<AgentStreamEvent>] = []
            for (id, subscriber) in subscribers {
                switch subscriber.deliver(streamed) {
                case .delivered: break
                case .ended: subscribers[id] = nil
                case .overflowed:
                    subscribers[id] = nil
                    overflowed.append(subscriber)
                }
            }
            return overflowed
        }

        /// Drops ended subscribers. Losing a follower counts as a use, so the idle clock restarts when the last one
        /// leaves: an agent watched for longer than the timeout isn't evicted the moment its view closes.
        var context: ConversationWindow.Context { ConversationWindow.Context(sizes: sizes, hasOlder: older != nil) }

        mutating func pruneEnded() {
            let before = subscribers.count
            subscribers = subscribers.filter { !$0.value.isEnded }
            if subscribers.count < before { lastUsed = .now }
        }
    }

    /// Cuts a conversation into a window; `ConversationWindow.latest` unless a test holds it up.
    typealias WindowCut = @Sendable (Conversation, ConversationWindow.Context) -> (conversation: Conversation, hasMore: Bool)

    /// A subscription before its snapshot is cut: the stream is live and `conversation` is a copy taken at `seq`, so
    /// `snapshot()` matches the stream exactly. Cutting JSON-encodes up to `ConversationWindow.byteBudget` of items, so
    /// callers run it off the `AgentSupervisor` actor.
    struct Attachment: Sendable {
        let agentID: AgentID
        let conversation: Conversation
        let seq: UInt64
        let events: AsyncStream<AgentStreamEvent>
        fileprivate let context: ConversationWindow.Context
        fileprivate let cut: WindowCut

        func snapshot() -> ConversationSnapshot {
            let window = cut(conversation, context)
            return ConversationSnapshot(agentID: agentID, conversation: window.conversation, seq: seq, hasMore: window.hasMore)
        }
    }

    /// A history page before it is cut (`page()`), for the same reason as `Attachment`.
    struct PendingPage: Sendable {
        let agentID: AgentID
        let conversation: Conversation
        let before: Int
        let limit: Int?
        let context: ConversationWindow.Context
        fileprivate let cut: PageCut

        func page() -> AgentHistoryPage {
            cut(conversation, agentID, before, limit, context)
        }
    }

    private let channels = Mutex<[AgentID: Channel]>([:])
    typealias PageCut = @Sendable (Conversation, AgentID, Int, Int?, ConversationWindow.Context) -> AgentHistoryPage

    private let cut: WindowCut
    private let pageCut: PageCut
    private let measure: ItemSizes.Measure
    /// Sees every published event, in publish order, under the lock (ADR 0028: the store holds the live stream only;
    /// seeded and prepended history never reaches it). Nil = nothing recorded.
    private let recorder: ConversationRecorder?

    /// The cuts are injectable so a test can hold one up, the measure so a test can count it.
    init(
        cut: @escaping WindowCut = { ConversationWindow.latest(of: $0, context: $1) },
        pageCut: @escaping PageCut = { ConversationWindow.page(of: $0, agent: $1, before: $2, limit: $3, context: $4) },
        measure: @escaping ItemSizes.Measure = { ConversationWindow.measure($0, results: $1) },
        recorder: ConversationRecorder? = nil
    ) {
        self.cut = cut
        self.pageCut = pageCut
        self.measure = measure
        self.recorder = recorder
    }

    private func makeChannel() -> Channel {
        Channel(sizes: ItemSizes(measure: measure))
    }

    /// Whether `agent` has state (an event was published or a transcript seeded) until evicted (`evictIdleConversations`).
    func isLoaded(_ agent: AgentID) -> Bool {
        channels.withLock { $0[agent]?.loaded ?? false }
    }

    /// Starts `agent` from `conversation` (e.g. rebuilt from its transcript) unless it already has state; `older` names
    /// history before it that isn't loaded (`prependOlder`). Call before anyone subscribes: subscribers aren't told about
    /// seeded content.
    func seed(_ agent: AgentID, with conversation: Conversation, older: Older? = nil) {
        channels.withLock { channels in
            guard !(channels[agent]?.loaded ?? false) else { return }
            channels[agent, default: makeChannel()].conversation = conversation
            channels[agent, default: makeChannel()].older = older
            channels[agent, default: makeChannel()].loaded = true
            channels[agent, default: makeChannel()].lastUsed = .now
        }
    }

    /// The agent's history not loaded yet, with its channel's generation; nil when all of it is.
    func older(_ agent: AgentID) -> (generation: UInt64, older: Older)? {
        channels.withLock { channels in channels[agent].flatMap { channel in channel.older.map { (channel.generation, $0) } } }
    }

    /// Puts `conversation` (the history `older` named, rebuilt) before the agent's items: their absolute indices stay,
    /// the older ones take the indices below (negative for a channel seeded at 0), and its tool results and info fill in
    /// what the channel lacks. Followers aren't told: they page older items in. Only while the channel is the one
    /// `generation` names and still waits for exactly `older` (an eviction, clear, archive or another load got there
    /// first); true if prepended. An empty `conversation` just marks the older part gone (unreadable history).
    @discardableResult
    func prependOlder(_ agent: AgentID, generation: UInt64, older: Older, conversation: Conversation) -> Bool {
        channels.withLock { channels in
            guard var channel = channels[agent], channel.generation == generation, channel.older == older else { return false }
            // Taken out so the edit below doesn't copy the items.
            channels[agent] = nil
            channel.conversation.items.insert(contentsOf: conversation.items, at: 0)
            channel.conversation.baseIndex -= conversation.items.count
            channel.conversation.toolResults.merge(conversation.toolResults) { current, _ in current }
            if channel.conversation.info == nil { channel.conversation.info = conversation.info }
            channel.older = nil
            channel.lastUsed = .now
            channels[agent] = channel
            return true
        }
    }

    func conversation(_ agent: AgentID) -> Conversation {
        channels.withLock { $0[agent]?.conversation ?? Conversation() }
    }

    /// The agent's channel generation and conversation (`TouchedPathIndex`); nil without a channel.
    func generationAndConversation(_ agent: AgentID) -> (generation: UInt64, conversation: Conversation)? {
        channels.withLock { channels in channels[agent].map { ($0.generation, $0.conversation) } }
    }

    /// The agent's channel generation; nil without a channel.
    func generation(_ agent: AgentID) -> UInt64? {
        channels.withLock { $0[agent]?.generation }
    }

    func publish(_ event: AgentEvent, for agent: AgentID) {
        Perf.daemon.emitEvent(Perf.Name.agentFrame)
        // Mutated in place through the dictionary so the conversation isn't copied per event.
        let overflowed = channels.withLock { channels in
            recorder?.record(event, for: agent)
            return channels[agent, default: makeChannel()].append(event, agent: agent)
        }
        // Outside the lock: nothing needs it, and finishing resumes a waiting consumer.
        for subscriber in overflowed {
            subscriber.finish()
        }
    }

    /// The newest part of the conversation (`ConversationWindow.latest`) and a stream of every later event. The stream
    /// ends if the subscriber falls more than `capacity` events behind; it should then resubscribe for a fresh snapshot.
    func subscribe(_ agent: AgentID, capacity: Int = ConversationHub.defaultCapacity) -> (snapshot: ConversationSnapshot, events: AsyncStream<AgentStreamEvent>) {
        let attachment = attach(agent, capacity: capacity)
        return (attachment.snapshot(), attachment.events)
    }

    /// Registers a subscriber and copies the conversation at the same instant, without cutting it.
    func attach(_ agent: AgentID, capacity: Int = ConversationHub.defaultCapacity) -> Attachment {
        precondition(capacity > 0, "capacity must be positive")
        let (subscriber, stream) = HubSubscriber<AgentStreamEvent>.make(capacity: capacity, merge: Self.mergeDelta)
        let (conversation, seq, context) = channels.withLock { channels in
            channels[agent, default: makeChannel()].pruneEnded()
            channels[agent, default: makeChannel()].subscribers[UUID()] = subscriber
            channels[agent, default: makeChannel()].lastUsed = .now
            let channel = channels[agent, default: makeChannel()]
            return (channel.conversation, channel.seq, channel.context)
        }
        return Attachment(agentID: agent, conversation: conversation, seq: seq, events: stream, context: context, cut: cut)
    }

    /// UTF-8 bytes of text a merged delta may reach; past it the next delta is queued apart, so a slow consumer's frames
    /// stay small and a merge copies little under the lock.
    static let maxMergedDeltaBytes = 64 * 1024

    /// A subscriber's merge rule (#647; a subscriber holds one agent): a delta queued behind a busy consumer joins the previous one when both stream
    /// the same block (message, index, kind) and the text stays within `maxMergedDeltaBytes`. The merged event takes the
    /// newer seq (clients only drop seqs at or below the last seen) and folds to the same conversation as the two.
    static func mergeDelta(_ queued: inout AgentStreamEvent, with incoming: AgentStreamEvent) -> Bool {
        guard case var .blockDelta(head) = queued.event, case let .blockDelta(next) = incoming.event,
              head.messageID == next.messageID, head.index == next.index, head.kind == next.kind,
              head.text.utf8.count + next.text.utf8.count <= maxMergedDeltaBytes else { return false }
        // Drop the queued copy so the text is referenced once and grows in place.
        queued.event = .conversationCleared
        head.text += next.text
        queued.event = .blockDelta(head)
        queued.seq = incoming.seq
        return true
    }

    func subscriberCount(_ agent: AgentID) -> Int {
        channels.withLock { channels in
            channels[agent]?.pruneEnded()
            return channels[agent]?.subscribers.count ?? 0
        }
    }

    /// The page of items just before absolute index `before` (`ConversationWindow.page`).
    func page(_ agent: AgentID, before: Int, limit: Int?) -> AgentHistoryPage {
        pendingPage(agent, before: before, limit: limit).page()
    }

    /// Copies the conversation for a page without cutting it.
    func pendingPage(_ agent: AgentID, before: Int, limit: Int?) -> PendingPage {
        let (conversation, context) = channels.withLock { channels -> (Conversation, ConversationWindow.Context) in
            channels[agent]?.lastUsed = .now
            return (channels[agent]?.conversation ?? Conversation(), channels[agent]?.context ?? ConversationWindow.Context())
        }
        return PendingPage(agentID: agent, conversation: conversation, before: before, limit: limit, context: context, cut: pageCut)
    }

    /// Marks the channel as used now, so eviction leaves it alone for another timeout.
    func touch(_ agent: AgentID) {
        channels.withLock { $0[agent]?.lastUsed = .now }
    }

    /// Agents whose channel nobody follows and nobody has used for `timeout`.
    func idleAgents(idleFor timeout: Duration) -> [AgentID] {
        let deadline = ContinuousClock.now - timeout
        return channels.withLock { channels in
            var idle: [AgentID] = []
            for agent in Array(channels.keys) where channels[agent]?.isIdle(since: deadline) == true {
                idle.append(agent)
            }
            return idle
        }
    }

    /// Drops the agent's channel if it is still idle for `timeout` (re-checked under the lock). The next subscribe or
    /// history call rebuilds it from the transcript. True if dropped.
    @discardableResult
    func evict(_ agent: AgentID, idleFor timeout: Duration) -> Bool {
        let deadline = ContinuousClock.now - timeout
        return channels.withLock { channels in
            guard channels[agent]?.isIdle(since: deadline) == true else { return false }
            channels[agent] = nil
            return true
        }
    }

    /// Drops the agent's channel and ends its subscribers' streams (archive).
    func remove(_ agent: AgentID) {
        let removed = channels.withLock { channels in
            // The agent's open turn is written before anything later (`forget`'s deletes) runs.
            recorder?.finish(agent)
            return channels.removeValue(forKey: agent)
        }
        // Outside the lock: finishing resumes a waiting consumer.
        for subscriber in (removed?.subscribers ?? [:]).values {
            subscriber.finish()
        }
    }
}
