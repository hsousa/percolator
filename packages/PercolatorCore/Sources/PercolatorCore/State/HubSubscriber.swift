import Synchronization

/// What an element keeps of the older ones a newer element with the same key would supersede (`HubSubscriber.Coalescing`).
enum HubBarrier: Equatable {
    case none
    /// Keeps older elements with these keys: this element must reach the consumer after them.
    case keys([AnyHashable])
    case all
}

/// One hub subscriber: its own bounded queue, read through an `AsyncStream`, plus an ended flag.
///
/// Hubs deliver under their lock, and the consumer can go away mid-delivery, so ending (stream released, consumer
/// cancelled) never takes the hub lock: it only flags the subscriber and empties its queue; the hub drops ended
/// subscribers the next time it holds its lock (publish, subscribe, count).
///
/// The queue is ours, not the stream's, so it can be rewritten on overflow (#650): with `Coalescing`, a full queue drops
/// every element a newer one with the same key supersedes (unless a barrier lies between them) and stays connected if
/// that leaves `capacity / 16` (at least 1) free, so a nearly full queue isn't rescanned on every delivery. With `Merge`,
/// an element delivered while the consumer isn't parked may fold into the newest unread one instead of queueing (#647);
/// `capacity` counts deliveries either way (a merged element weighs as many as it holds).
final class HubSubscriber<Element: Sendable>: Sendable {
    enum Delivery: Equatable {
        case delivered
        /// The consumer is gone; forget the subscriber.
        case ended
        /// The consumer fell more than its buffer behind; forget it and `finish()` it outside the lock.
        case overflowed
    }

    /// Which queued elements a newer one makes redundant.
    struct Coalescing: Sendable {
        /// Elements with the same non-nil key supersede each other: only the newest one matters to the consumer.
        let key: @Sendable (Element) -> AnyHashable?
        let barrier: @Sendable (Element) -> HubBarrier
    }

    private struct Queue {
        /// A queued element and how many deliveries it stands for (more than 1 once others merged into it).
        struct Slot {
            var element: Element
            var weight = 1
        }

        var slots: [Slot] = []
        /// Index of the oldest unread slot; the read prefix is dropped once it outgrows the rest.
        var head = 0
        /// Deliveries the unread slots stand for: what `capacity` bounds, so merging never lets a consumer fall further
        /// behind than without it.
        var weight = 0
        /// The consumer, parked in `next()` on an empty queue.
        var waiter: CheckedContinuation<Element?, Never>?
        /// No more deliveries; `next()` drains what is queued, then returns nil.
        var finished = false

        var isEmpty: Bool { head == slots.count }

        mutating func append(_ element: Element) {
            slots.append(Slot(element: element))
            weight += 1
        }

        /// Runs `merge` on the newest unread element; on true, `incoming` counts toward its weight.
        mutating func mergeIntoNewest(_ incoming: Element, with merge: Merge) -> Bool {
            guard !isEmpty, merge(&slots[slots.count - 1].element, incoming) else { return false }
            slots[slots.count - 1].weight += 1
            weight += 1
            return true
        }

        mutating func removeAll() {
            slots = []
            head = 0
            weight = 0
        }

        mutating func popFirst() -> Element? {
            guard head < slots.count else { return nil }
            let slot = slots[head]
            head += 1
            weight -= slot.weight
            if head == slots.count {
                slots.removeAll(keepingCapacity: true)
                head = 0
            } else if head > slots.count / 2 {
                slots.removeFirst(head)
                head = 0
            }
            return slot.element
        }

        /// Drops every queued element a later one (or `incoming`) supersedes with no barrier between them, keeping the
        /// order of the rest. Applies it and returns true only if that leaves `room` free under `capacity`.
        mutating func coalesce(before incoming: Element, capacity: Int, room: Int, rules: Coalescing) -> Bool {
            // Keys of a later kept element with no barrier since: an older element with one of them is redundant.
            var superseded = Set<AnyHashable>()
            if let incomingKey = rules.key(incoming) { superseded.insert(incomingKey) }
            var kept: [Slot] = []
            kept.reserveCapacity(slots.count - head)
            var keptWeight = 0
            for slot in slots[head...].reversed() {
                if let key = rules.key(slot.element), !superseded.insert(key).inserted { continue }
                kept.append(slot)
                keptWeight += slot.weight
                switch rules.barrier(slot.element) {
                case .none: break
                case let .keys(keys): superseded.subtract(keys)
                case .all: superseded.removeAll()
                }
            }
            guard keptWeight <= capacity - room else { return false }
            slots = kept.reversed()
            head = 0
            weight = keptWeight
            return true
        }
    }

    /// Folds `incoming` into `queued` (the newest unread element) and returns true, or returns false to queue it apart.
    typealias Merge = @Sendable (_ queued: inout Element, _ incoming: Element) -> Bool

    private let capacity: Int
    private let coalescing: Coalescing?
    private let merge: Merge?
    private let queue = Mutex(Queue())
    private let ended = Atomic<Bool>(false)

    private init(capacity: Int, coalescing: Coalescing?, merge: Merge?) {
        self.capacity = capacity
        self.coalescing = coalescing
        self.merge = merge
    }

    var isEnded: Bool { ended.load(ordering: .acquiring) }

    /// Deliveries queued and not yet read (what `capacity` bounds).
    var pending: Int { queue.withLock { $0.weight } }

    func deliver(_ element: Element) -> Delivery {
        if isEnded { return .ended }
        let (delivery, waiter): (Delivery, CheckedContinuation<Element?, Never>?) = queue.withLock { queue in
            if queue.finished { return (.ended, nil) }
            if let waiter = queue.waiter {
                queue.waiter = nil
                return (.delivered, waiter)
            }
            // The consumer is busy: fold into the newest unread element when the rule allows (#647). It still counts toward
            // `capacity`, so a stuck consumer is cut off after as many deliveries as without merging.
            if queue.weight < capacity, let merge, queue.mergeIntoNewest(element, with: merge) {
                return (.delivered, nil)
            }
            if queue.weight >= capacity {
                guard let coalescing,
                      queue.coalesce(before: element, capacity: capacity, room: max(1, capacity / 16), rules: coalescing) else {
                    return (.overflowed, nil)
                }
            }
            queue.append(element)
            return (.delivered, nil)
        }
        waiter?.resume(returning: element)
        return delivery
    }

    /// Ends deliveries; the consumer still reads what is queued, then its stream ends.
    func finish() {
        let waiter = queue.withLock { queue in
            queue.finished = true
            return queue.waiter.take()
        }
        waiter?.resume(returning: nil)
    }

    /// The consumer is gone (stream released, iteration cancelled): flag it for the hub and drop what is queued.
    func end() {
        ended.store(true, ordering: .releasing)
        let waiter = queue.withLock { queue in
            queue.finished = true
            queue.removeAll()
            return queue.waiter.take()
        }
        waiter?.resume(returning: nil)
    }

    /// A consumer parked on an empty queue (tests).
    var hasWaiter: Bool { queue.withLock { $0.waiter != nil } }

    /// Cancellation: the stream's `onCancel` calls `end()`, which resumes a parked waiter or makes the next call nil.
    private func next() async -> Element? {
        await withCheckedContinuation { (continuation: CheckedContinuation<Element?, Never>) in
            let ready: Element?? = queue.withLock { queue in
                if let element = queue.popFirst() { return .some(element) }
                if queue.finished { return .some(nil) }
                precondition(queue.waiter == nil, "a hub stream has one consumer")
                queue.waiter = continuation
                return nil
            }
            if let ready { continuation.resume(returning: ready) }
        }
    }

    /// Ends its subscriber when the stream (holding it through the unfolding closure) is released.
    private final class Lifetime: Sendable {
        let subscriber: HubSubscriber
        init(_ subscriber: HubSubscriber) { self.subscriber = subscriber }
        deinit { subscriber.end() }
    }

    /// A subscriber queueing at most `capacity` elements, ended when its stream is released or its consumer cancelled.
    static func make(
        capacity: Int, coalescing: Coalescing? = nil, merge: Merge? = nil
    ) -> (subscriber: HubSubscriber<Element>, stream: AsyncStream<Element>) {
        let subscriber = HubSubscriber(capacity: capacity, coalescing: coalescing, merge: merge)
        let lifetime = Lifetime(subscriber)
        let stream = AsyncStream<Element>(
            unfolding: { await lifetime.subscriber.next() }, onCancel: { lifetime.subscriber.end() })
        return (subscriber, stream)
    }
}
