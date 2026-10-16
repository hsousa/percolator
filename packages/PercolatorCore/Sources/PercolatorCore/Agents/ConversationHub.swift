import Foundation
import PercolatorProtocol
import Synchronization

/// Each agent's conversation plus its subscribers. Folding an event and fanning it out happen under one
/// lock, so a subscriber's snapshot and the events that follow it never overlap or leave a gap.
///
/// Separate from `EventHub` on purpose: agent output is high-volume (streamed text deltas) and only
/// matters to clients showing that agent, while `EventHub` carries small state changes to everyone.
final class ConversationHub: Sendable {
    /// Events a subscriber may have queued before it is considered too slow and cut off.
    static let defaultCapacity = 4096

    private struct Channel {
        var conversation = Conversation()
        var seq: UInt64 = 0
        /// Set once an event is published or a transcript seeded; a bare subscription doesn't count.
        var loaded = false
        var subscribers: [UUID: AsyncStream<AgentStreamEvent>.Continuation] = [:]

        /// Folds and fans out `event`; returns the subscribers that overflowed (already removed).
        mutating func append(_ event: AgentEvent, agent: AgentID) -> [AsyncStream<AgentStreamEvent>.Continuation] {
            conversation.apply(event)
            seq += 1
            loaded = true
            let streamed = AgentStreamEvent(agentID: agent, seq: seq, event: event)
            var overflowed: [AsyncStream<AgentStreamEvent>.Continuation] = []
            for (id, continuation) in subscribers {
                if case .dropped = continuation.yield(streamed) {
                    subscribers[id] = nil
                    overflowed.append(continuation)
                }
            }
            return overflowed
        }
    }

    private let channels = Mutex<[AgentID: Channel]>([:])

    /// Whether `agent` has state this daemon run (an event was published or a transcript seeded).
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
        }
    }

    func conversation(_ agent: AgentID) -> Conversation {
        channels.withLock { $0[agent]?.conversation ?? Conversation() }
    }

    func publish(_ event: AgentEvent, for agent: AgentID) {
        // Mutated in place through the dictionary so the conversation isn't copied per event.
        let overflowed = channels.withLock { $0[agent, default: Channel()].append(event, agent: agent) }
        // Outside the lock: finishing runs onTermination, which takes the lock.
        for continuation in overflowed {
            continuation.finish()
        }
    }

    /// The conversation so far and a stream of every later event. The stream ends if the subscriber falls
    /// more than `capacity` events behind; it should then resubscribe for a fresh snapshot.
    func subscribe(_ agent: AgentID, capacity: Int = ConversationHub.defaultCapacity) -> (snapshot: ConversationSnapshot, events: AsyncStream<AgentStreamEvent>) {
        precondition(capacity > 0, "capacity must be positive")
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(of: AgentStreamEvent.self, bufferingPolicy: .bufferingOldest(capacity))
        continuation.onTermination = { [weak self] _ in
            self?.unsubscribe(id, from: agent)
        }
        let snapshot = channels.withLock { channels in
            channels[agent, default: Channel()].subscribers[id] = continuation
            let channel = channels[agent, default: Channel()]
            return ConversationSnapshot(agentID: agent, conversation: channel.conversation, seq: channel.seq)
        }
        return (snapshot, stream)
    }

    func subscriberCount(_ agent: AgentID) -> Int {
        channels.withLock { $0[agent]?.subscribers.count ?? 0 }
    }

    /// Ordering invariant: seq assignment, fold and fan-out (`Channel.append`) and the subscribe snapshot +
    /// registration all happen under `channels`' lock, so they stay atomic and per-agent ordered. That means
    /// yields run under the lock, so `onTermination` (which can fire inside a yield) must not block on it;
    /// see `LockFallback`. Overflow `finish()` calls run outside the lock.
    private func unsubscribe(_ id: UUID, from agent: AgentID) {
        LockFallback.run({ channels.withLockIfAvailable { _ = $0[agent]?.subscribers.removeValue(forKey: id) } }) { [weak self] in
            _ = self?.channels.withLock { $0[agent]?.subscribers.removeValue(forKey: id) }
        }
    }
}
