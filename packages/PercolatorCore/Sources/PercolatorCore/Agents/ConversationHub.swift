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
/// Bounds: a snapshot or history page carries at most `ConversationWindow.byteBudget` of items, and a channel nobody
/// follows is dropped (`evict`) and rebuilt from the transcript on its next use.
final class ConversationHub: Sendable {
    /// Events a subscriber may have queued before it is considered too slow and cut off.
    static let defaultCapacity = 4096

    /// Hands every channel its own `generation`, hub-wide (a dropped and recreated channel never repeats one).
    private static let generations = Atomic<UInt64>(0)

    private struct Channel {
        /// Unique per channel: a conversation evicted, removed (archive, clear) and rebuilt comes back under another one.
        let generation = ConversationHub.generations.add(1, ordering: .relaxed).newValue
        var conversation = Conversation()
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
        mutating func pruneEnded() {
            let before = subscribers.count
            subscribers = subscribers.filter { !$0.value.isEnded }
            if subscribers.count < before { lastUsed = .now }
        }
    }

    /// Cuts a conversation into a window; `ConversationWindow.latest` unless a test holds it up.
    typealias WindowCut = @Sendable (Conversation) -> (conversation: Conversation, hasMore: Bool)

    /// A subscription before its snapshot is cut: the stream is live and `conversation` is a copy taken at `seq`, so
    /// `snapshot()` matches the stream exactly. Cutting JSON-encodes up to `ConversationWindow.byteBudget` of items, so
    /// callers run it off the `AgentSupervisor` actor.
    struct Attachment: Sendable {
        let agentID: AgentID
        let conversation: Conversation
        let seq: UInt64
        let events: AsyncStream<AgentStreamEvent>
        fileprivate let cut: WindowCut

        func snapshot() -> ConversationSnapshot {
            let window = cut(conversation)
            return ConversationSnapshot(agentID: agentID, conversation: window.conversation, seq: seq, hasMore: window.hasMore)
        }
    }

    /// A history page before it is cut (`page()`), for the same reason as `Attachment`.
    struct PendingPage: Sendable {
        let agentID: AgentID
        let conversation: Conversation
        let before: Int
        let limit: Int?
        fileprivate let cut: PageCut

        func page() -> AgentHistoryPage {
            cut(conversation, agentID, before, limit)
        }
    }

    private let channels = Mutex<[AgentID: Channel]>([:])
    typealias PageCut = @Sendable (Conversation, AgentID, Int, Int?) -> AgentHistoryPage

    private let cut: WindowCut
    private let pageCut: PageCut

    /// The cuts are injectable so a test can hold one up.
    init(
        cut: @escaping WindowCut = { ConversationWindow.latest(of: $0) },
        pageCut: @escaping PageCut = { ConversationWindow.page(of: $0, agent: $1, before: $2, limit: $3) }
    ) {
        self.cut = cut
        self.pageCut = pageCut
    }

    /// Whether `agent` has state (an event was published or a transcript seeded) until evicted (`evictIdleConversations`).
    func isLoaded(_ agent: AgentID) -> Bool {
        channels.withLock { $0[agent]?.loaded ?? false }
    }

    /// Starts `agent` from `conversation` (e.g. rebuilt from its transcript) unless it already has state.
    /// Call before anyone subscribes: subscribers aren't told about seeded content.
    func seed(_ agent: AgentID, with conversation: Conversation) {
        channels.withLock { channels in
            guard !(channels[agent]?.loaded ?? false) else { return }
            channels[agent, default: Channel()].conversation = conversation
            channels[agent, default: Channel()].loaded = true
            channels[agent, default: Channel()].lastUsed = .now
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
        let overflowed = channels.withLock { $0[agent, default: Channel()].append(event, agent: agent) }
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
        let (conversation, seq) = channels.withLock { channels in
            channels[agent, default: Channel()].pruneEnded()
            channels[agent, default: Channel()].subscribers[UUID()] = subscriber
            channels[agent, default: Channel()].lastUsed = .now
            let channel = channels[agent, default: Channel()]
            return (channel.conversation, channel.seq)
        }
        return Attachment(agentID: agent, conversation: conversation, seq: seq, events: stream, cut: cut)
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
        let conversation = channels.withLock { channels -> Conversation in
            channels[agent]?.lastUsed = .now
            return channels[agent]?.conversation ?? Conversation()
        }
        return PendingPage(agentID: agent, conversation: conversation, before: before, limit: limit, cut: pageCut)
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
        let removed = channels.withLock { $0.removeValue(forKey: agent) }
        // Outside the lock: finishing resumes a waiting consumer.
        for subscriber in (removed?.subscribers ?? [:]).values {
            subscriber.finish()
        }
    }
}
