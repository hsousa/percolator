import Foundation
import PercolatorProtocol
import Synchronization

enum TerminalDelivery: Sendable, Equatable {
    case bytes(start: UInt64, Data)
    case ended(TerminalNoticeKind)
}

/// One attached client's bounded, coalescing queue. The hub fills it under the hub lock (`offer`/`end`,
/// which never yield); the drain side is woken by `signal()`, which callers invoke outside every lock.
final class TerminalSubscriber: Sendable {
    private struct Pending {
        var start: UInt64
        var data = Data()
        var end: TerminalNoticeKind?
    }

    private let pending: Mutex<Pending>
    private let limit: Int
    private let wake: AsyncStream<Void>
    private let waker: AsyncStream<Void>.Continuation

    init(start: UInt64, limit: Int) {
        precondition(limit > 0, "limit must be positive")
        pending = Mutex(Pending(start: start))
        self.limit = limit
        (wake, waker) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
    }

    /// Hub-only, under the hub lock; never yields. Returns true when this subscriber overflowed (its queue
    /// is dropped and it is ended with `.overflow`).
    func offer(_ bytes: Data, at offset: UInt64) -> Bool {
        pending.withLock { p in
            guard p.end == nil else { return false }
            if p.data.isEmpty { p.start = offset }
            if p.data.count + bytes.count > limit {
                p.data = Data()
                p.end = .overflow
                return true
            }
            p.data.append(bytes)
            return false
        }
    }

    /// First end wins. Does not signal.
    func end(_ kind: TerminalNoticeKind) {
        pending.withLock { if $0.end == nil { $0.end = kind } }
    }

    /// Wakes `drain`. Call outside any lock.
    func signal() { waker.yield() }

    /// Finishes `drain` without a delivery. Call outside any lock.
    func cancel() { waker.finish() }

    private func take(_ maxChunk: Int) -> TerminalDelivery? {
        pending.withLock { p in
            if !p.data.isEmpty {
                let chunk = Data(p.data.prefix(maxChunk))
                let start = p.start
                p.data = Data(p.data.dropFirst(chunk.count))
                p.start += UInt64(chunk.count)
                return .bytes(start: start, chunk)
            }
            return p.end.map { .ended($0) }
        }
    }

    /// Delivers coalesced chunks (at most `maxChunk` bytes) in order, then one `.ended`, then returns.
    /// Also returns on `cancel()`.
    func drain(maxChunk: Int = TerminalData.maxChunk, deliver: (TerminalDelivery) async throws -> Void) async rethrows {
        precondition(maxChunk > 0, "maxChunk must be positive")
        for await _ in wake {
            while let next = take(maxChunk) {
                try await deliver(next)
                if case .ended = next { return }
            }
        }
    }
}

struct TerminalReplay: Sendable {
    let subscriber: TerminalSubscriber
    let replayStart: UInt64
    let replay: Data
    let replayEnd: UInt64
}

/// Each terminal's scrollback ring plus its subscribers. Appending and fanning out, and a subscribe's
/// replay read plus registration, happen under one lock so replay and live bytes never gap or overlap.
/// Nothing yields, finishes, signals or cancels a stream while that lock (or a subscriber's) is held:
/// wake-ups are collected under the lock and sent after it is released.
final class TerminalOutputHub: Sendable {
    static let defaultScrollbackCapacity = 2 * 1024 * 1024
    static let defaultPendingLimit = 1024 * 1024

    private struct Channel {
        var ring: ByteRing
        var subscribers: [UUID: TerminalSubscriber] = [:]
        var ended: TerminalNoticeKind?
    }

    private let channels = Mutex<[TerminalID: Channel]>([:])

    /// Starts a channel at `endOffset`, optionally with persisted scrollback `seed`. Replaces any existing one
    /// (its subscribers are ended `.closed`).
    func open(_ id: TerminalID, capacity: Int = defaultScrollbackCapacity, endOffset: UInt64 = 0, seed: Data = Data()) {
        var channel = Channel(ring: ByteRing(capacity: capacity, endOffset: endOffset))
        channel.ring.append(seed)
        let replaced = channels.withLock { $0.updateValue(channel, forKey: id) }
        endAll(replaced?.subscribers, .closed)
    }

    /// Appends `bytes` and offers them to every subscriber; returns how many took them (one that overflowed didn't), so
    /// the caller knows whether any client got them live (the mirror answers queries only when none did, #1385).
    @discardableResult func append(_ bytes: Data, to id: TerminalID) -> Int {
        guard !bytes.isEmpty else { return 0 }
        let (toSignal, delivered): ([TerminalSubscriber], Int) = channels.withLock { channels in
            guard var channel = channels.removeValue(forKey: id) else { return ([], 0) }
            defer { channels[id] = channel }
            guard channel.ended == nil else { return ([], 0) }
            let offset = channel.ring.endOffset
            channel.ring.append(bytes)
            var woken: [TerminalSubscriber] = []
            for (key, subscriber) in channel.subscribers {
                if subscriber.offer(bytes, at: offset) { channel.subscribers[key] = nil }
                woken.append(subscriber)
            }
            return (woken, channel.subscribers.count)
        }
        for subscriber in toSignal { subscriber.signal() }
        return delivered
    }

    /// The offset just past `id`'s last byte; nil for an unknown terminal.
    func endOffset(_ id: TerminalID) -> UInt64? {
        channels.withLock { $0[id]?.ring.endOffset }
    }

    /// The scrollback so far plus a subscriber for every later byte; nil for an unknown terminal. On an
    /// ended terminal the subscriber is already ended (and signalled) so `drain` delivers `.ended` at once.
    func subscribe(_ id: TerminalID, pendingLimit: Int = defaultPendingLimit) -> TerminalReplay? {
        let result: (TerminalReplay, ended: Bool)? = channels.withLock { channels in
            guard var channel = channels.removeValue(forKey: id) else { return nil }
            defer { channels[id] = channel }
            let read = channel.ring.read(from: 0)
            let subscriber = TerminalSubscriber(start: channel.ring.endOffset, limit: pendingLimit)
            if let ended = channel.ended {
                subscriber.end(ended)
            } else {
                channel.subscribers[UUID()] = subscriber
            }
            let replay = TerminalReplay(subscriber: subscriber, replayStart: read.start, replay: read.data, replayEnd: channel.ring.endOffset)
            return (replay, channel.ended != nil)
        }
        guard let result else { return nil }
        if result.ended { result.0.subscriber.signal() }
        return result.0
    }

    func unsubscribe(_ subscriber: TerminalSubscriber, from id: TerminalID) {
        channels.withLock { channels in
            guard var channel = channels.removeValue(forKey: id) else { return }
            channel.subscribers = channel.subscribers.filter { $0.value !== subscriber }
            channels[id] = channel
        }
        subscriber.cancel()
    }

    /// Ends every subscriber with `kind`; the scrollback stays so a later attach still replays it.
    func finish(_ id: TerminalID, _ kind: TerminalNoticeKind) {
        let taken: [UUID: TerminalSubscriber]? = channels.withLock { channels in
            guard var channel = channels.removeValue(forKey: id) else { return nil }
            defer { channels[id] = channel }
            if channel.ended == nil { channel.ended = kind }
            let taken = channel.subscribers
            channel.subscribers = [:]
            return taken
        }
        endAll(taken, kind)
    }

    /// Lets an ended terminal produce output again (a restart): the scrollback stays, new subscribers attach live.
    func resume(_ id: TerminalID) {
        channels.withLock { channels in
            guard var channel = channels.removeValue(forKey: id) else { return }
            channel.ended = nil
            channels[id] = channel
        }
    }

    /// `finish(.closed)` and drop the channel.
    func remove(_ id: TerminalID) {
        let removed = channels.withLock { $0.removeValue(forKey: id) }
        endAll(removed?.subscribers, .closed)
    }

    /// The end offset and scrollback bytes, for persistence.
    func snapshot(_ id: TerminalID) -> (endOffset: UInt64, data: Data)? {
        channels.withLock { channels in
            guard let ring = channels[id]?.ring else { return nil }
            return (ring.endOffset, ring.read(from: 0).data)
        }
    }

    /// How many clients are attached to `id` right now; 0 for an unknown terminal.
    func subscriberCount(_ id: TerminalID) -> Int {
        channels.withLock { $0[id]?.subscribers.count ?? 0 }
    }

    /// Outside the hub lock: ends and signals each subscriber.
    private func endAll(_ subscribers: [UUID: TerminalSubscriber]?, _ kind: TerminalNoticeKind) {
        for subscriber in (subscribers ?? [:]).values {
            subscriber.end(kind)
            subscriber.signal()
        }
    }
}
