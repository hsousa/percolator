import Foundation
import PercolatorProtocol

/// Stored attachments' bytes by (agent, id) (thumbnails, Quick Look), per host; in memory only, a real LRU (a hit
/// refreshes the entry) bounded by `capacity` entries and `byteBudget` bytes of data (answers without data cost nothing).
/// Not observable: callers ask (`outcome`) and keep the answer; `cached` is a synchronous peek.
@MainActor
public final class AttachmentPreviews {
    public enum Outcome: Hashable, Sendable { case data(AttachmentData), tooLarge, missing, unavailable }

    private struct Key: Hashable { let agent: AgentID; let id: AttachmentID }

    private let fetch: @MainActor (AgentID, AttachmentID) async throws -> AttachmentData
    /// The agent's session topic, held around each fetch (a remote daemon answers `attachment.read` only on a connection
    /// that joined it); nil = none (tests, a caller that joins by hand).
    private let topic: @MainActor (AgentID) -> SessionTopic?
    private let capacity: Int
    private let byteBudget: Int
    private var cache: [Key: Outcome] = [:]
    /// Least recently used first.
    private var order: [Key] = []
    private var bytes = 0
    private var inFlight: [Key: Task<Outcome, Never>] = [:]

    public init(
        capacity: Int = 64, byteBudget: Int = 64 << 20, topic: @escaping @MainActor (AgentID) -> SessionTopic? = { _ in nil },
        fetch: @escaping @MainActor (AgentID, AttachmentID) async throws -> AttachmentData
    ) {
        self.capacity = capacity
        self.byteBudget = byteBudget
        self.topic = topic
        self.fetch = fetch
    }

    /// Over `store`'s client, holding the agent's session topic (resolved from the mirror) for each read.
    public convenience init(store: DaemonStore) {
        self.init(
            topic: { agent in SessionTopic(store, session: { store.sessionID(forAgent: agent) }) },
            fetch: { agent, id in
                guard let client = store.client else { throw ClientError.connectionClosed }
                return try await client.readAttachment(agent: agent, id: id)
            }
        )
    }

    /// The remembered answer, without refreshing it.
    public func cached(agent: AgentID, id: AttachmentID) -> Outcome? { cache[Key(agent: agent, id: id)] }

    public func outcome(agent: AgentID, id: AttachmentID) async -> Outcome {
        let key = Key(agent: agent, id: id)
        if let cached = cache[key] {
            touch(key)
            return cached
        }
        if let running = inFlight[key] { return await running.value }
        let hold = TopicHold(topic(agent))
        let task = Task { [fetch] () -> Outcome in
            await hold.join()
            let result: Result<AttachmentData, any Error>
            do {
                result = .success(try await fetch(agent, id))
            } catch let error as ProtocolError where error.code == .notSubscribed {
                // The `sub` failed or the session only now resolved: one more `sub`, then one retry.
                await hold.rejoin()
                do { result = .success(try await fetch(agent, id)) } catch { result = .failure(error) }
            } catch {
                result = .failure(error)
            }
            await hold.leave()
            do { return .data(try result.get()) } catch let error as ProtocolError {
                switch error.code {
                case .attachmentNotFound: return .missing
                case .attachmentTooLarge: return .tooLarge
                default: return .unavailable
                }
            } catch { return .unavailable }
        }
        inFlight[key] = task
        let outcome = await task.value
        inFlight[key] = nil
        if outcome != .unavailable { store(outcome, for: key) }
        return outcome
    }

    /// An upload of `id` to `agent` finished: it exists there now, so that agent's remembered `.missing` for it is stale
    /// (another agent's answer is its own).
    public func noteStored(_ id: AttachmentID, agent: AgentID) {
        let key = Key(agent: agent, id: id)
        if cache[key] == .missing { remove(key) }
    }

    private func touch(_ key: Key) {
        order.removeAll { $0 == key }
        order.append(key)
    }

    private func cost(_ outcome: Outcome) -> Int {
        if case .data(let data) = outcome { data.data.count } else { 0 }
    }

    private func remove(_ key: Key) {
        guard let old = cache.removeValue(forKey: key) else { return }
        bytes -= cost(old)
        order.removeAll { $0 == key }
    }

    private func store(_ outcome: Outcome, for key: Key) {
        remove(key)
        // One answer over the whole budget is returned but not kept (it would evict everything else).
        guard cost(outcome) <= byteBudget else { return }
        cache[key] = outcome
        bytes += cost(outcome)
        order.append(key)
        while order.count > capacity || bytes > byteBudget, let oldest = order.first { remove(oldest) }
    }
}
