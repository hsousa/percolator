import Foundation
import OSLog
import PercolatorProtocol
import Synchronization

/// Fans out state-change events to every connected client, stamping a monotonically increasing `seq`.
/// Synchronous so `StateStore` can publish inside the same actor turn as the change it describes.
public final class EventHub: Sendable {
    private struct State {
        var lastSeq: UInt64 = 0
        var subscribers: [UUID: HubSubscriber<SequencedEvent>] = [:]
        /// Connections' forwarding loops (`subscribeShared`): one `SharedEvent` per event for all of them.
        var sharedSubscribers: [UUID: HubSubscriber<SharedEvent>] = [:]
        /// What the overflow log calls each shared subscriber (its connection, #1257).
        var labels: [UUID: String] = [:]
    }

    /// What a subscriber's overflow is logged as when it has no label.
    public static let unnamed = "unnamed subscriber"

    private let state = Mutex(State())

    /// Events a subscriber may have queued before it is considered too slow: its queue then keeps only the newest
    /// upsert per session (#650), and only if that leaves no room is it cut off.
    public static let defaultCapacity = 1024

    /// What a newer event supersedes in a full queue (#650).
    enum CoalescingKey: Hashable {
        /// `session.upserted` carries the whole session.
        case session(SessionID)
        /// `agent.context` carries the agent's whole context usage.
        case agentContext(AgentID)
        /// `browser.tabState` carries the whole tab.
        case browserTab(BrowserTabID)
        /// `browser.notes` carries all of the tab's notes (#1644).
        case browserNotes(BrowserTabID)
        /// `simulator.notes`, the same (#1648).
        case simulatorNotes(SimulatorTabID)
        /// `panel.view` carries the tab's whole view (#1416).
        case panelView(PanelTabID)
        /// `mergeQueue.updated` carries the project's whole queue (#1591).
        case mergeQueue(ProjectID)
    }

    static func coalescingKey(_ event: Event) -> CoalescingKey? {
        switch event {
        case let .sessionUpserted(session): .session(session.id)
        case let .agentContext(update): .agentContext(update.agentID)
        case let .browserTabState(state): .browserTab(state.tab.id)
        case let .browserNotes(notes): .browserNotes(notes.tabID)
        case let .simulatorNotes(notes): .simulatorNotes(notes.tabID)
        case let .panelView(view): .panelView(view.tabID)
        case let .mergeQueueUpdated(queue): .mergeQueue(queue.projectID)
        default: nil
        }
    }

    /// An event about a session keeps that session's older upserts: `StateStore.publish(_:)` sends it after them on purpose
    /// (it may name a tab or agent only they add). Events that may reference sessions without saying which keep all.
    static func coalescingBarrier(_ event: Event) -> HubBarrier {
        switch event {
        case let .agentContext(update): .keys([CoalescingKey.session(update.sessionID)])
        case let .browserTabState(state): .keys([CoalescingKey.session(state.sessionID)])
        case let .browserNotes(notes): .keys([CoalescingKey.session(notes.sessionID)])
        case let .simulatorNotes(notes): .keys([CoalescingKey.session(notes.sessionID)])
        case let .panelView(view): .keys([CoalescingKey.session(view.sessionID)])
        case let .layoutRevealed(reveal): .keys([CoalescingKey.session(reveal.sessionID)])
        case let .sessionRemoved(removed): .keys([CoalescingKey.session(removed.sessionID)])
        case let .browserViewer(viewer): .keys([CoalescingKey.session(viewer.sessionID)])
        case let .browserAgentPointer(event): .keys([CoalescingKey.session(event.sessionID)])
        case let .browserSectionAction(action): .keys([CoalescingKey.session(action.sessionID)])
        case let .browserApprovalRequested(request): .keys([CoalescingKey.session(request.sessionID)])
        case let .heldMessageHeld(held): .keys([CoalescingKey.session(held.from), CoalescingKey.session(held.to)])
        case let .mergeQueueUpdated(queue): .keys((queue.entries + queue.recent).map { CoalescingKey.session($0.sessionID) })
        case .projectRemoved, .sidebar, .personApprovalRequested: .all
        case .sessionUpserted, .projectUpserted, .accountsDefault, .accountsUpdated, .usageUpdated, .modelCatalogUpdated,
             .slashCommandsUpdated, .slashCommandUsageUpdated, .providersUpdated, .accountLoginNeedsCode, .accountLoginResult, .pairingRequested,
             .pairingResult, .devicesUpdated, .remoteStatusUpdated, .invitationResult, .daemonStopping, .daemonDrain,
             .hostAccessUpdated, .hostSettingsUpdated, .browserApprovalResolved, .personApprovalResolved, .heldMessageResolved, .diskLowSpace, .diskLowSpaceState, .simulatorHighCPU,
             .diskUsageProgress, .vmImageUpdated, .projectClones:
            .none
        }
    }

    static let coalescing = HubSubscriber<SequencedEvent>.Coalescing(
        key: { coalescingKey($0.event) }, barrier: { coalescingBarrier($0.event) })

    static let sharedCoalescing = HubSubscriber<SharedEvent>.Coalescing(
        key: { coalescingKey($0.sequenced.event) },
barrier: { coalescingBarrier($0.sequenced.event) })

    /// Identifies this hub, hence one run of the daemon: `lastSeq` restarts at 0 with every new hub, so clients pair
    /// a remembered seq with this epoch before trusting it.
    public let epoch = UUID().uuidString

    /// Told the label and pending count of each subscriber cut off as overflowed (#1257).
    typealias OverflowSink = @Sendable (_ label: String, _ pending: Int) -> Void

    /// Logs it (`links`, notice): the connection's close line says why it ended, this how far behind it was.
    static let logOverflow: OverflowSink = { label, pending in
        LinkTrace.logger.notice("\(label, privacy: .public): event subscription overflowed with \(pending, privacy: .public) events pending")
    }

    private let overflowed: OverflowSink

    public convenience init() { self.init(overflowed: EventHub.logOverflow) }

    init(overflowed: @escaping OverflowSink) {
        self.overflowed = overflowed
    }

    /// Seq of the most recently published event (0 before any).
    public var lastSeq: UInt64 {
        state.withLock { $0.lastSeq }
    }

    var subscriberCount: Int {
        state.withLock { state in
            state.subscribers = state.subscribers.filter { !$0.value.isEnded }
            state.sharedSubscribers = state.sharedSubscribers.filter { !$0.value.isEnded }
            return state.subscribers.count + state.sharedSubscribers.count
        }
    }

    public func subscribe(capacity: Int = EventHub.defaultCapacity) -> AsyncStream<SequencedEvent> {
        precondition(capacity > 0, "capacity must be positive")
        let (subscriber, stream) = HubSubscriber<SequencedEvent>.make(capacity: capacity, coalescing: Self.coalescing)
        state.withLock { state in
            state.subscribers = state.subscribers.filter { !$0.value.isEnded }
            state.subscribers[UUID()] = subscriber
        }
        return stream
    }

    /// For a connection's forwarding loop (#630): the same events as `subscribe`, each as one `SharedEvent` every such
    /// subscriber shares, so its frame is encoded once per form however many connections send it.
    /// `label` names the subscriber in the overflow log (`LinkTrace.label`).
    public func subscribeShared(capacity: Int = EventHub.defaultCapacity, label: String = EventHub.unnamed) -> AsyncStream<SharedEvent> {
        precondition(capacity > 0, "capacity must be positive")
        let (subscriber, stream) = HubSubscriber<SharedEvent>.make(capacity: capacity, coalescing: Self.sharedCoalescing)
        state.withLock { state in
            state.sharedSubscribers = state.sharedSubscribers.filter { !$0.value.isEnded }
            state.labels = state.labels.filter { state.sharedSubscribers[$0.key] != nil }
            let id = UUID()
            state.sharedSubscribers[id] = subscriber
            state.labels[id] = label
        }
        return stream
    }

    /// State-bearing events must only be published from inside a `StateStore` actor turn,
    /// or the Welcome watermark invariant (snapshot reflects exactly seq <= lastSeq) breaks.
    /// `only`: the one connection that sends it on (#1707); the daemon's own subscribers get it too.
    @discardableResult
    func publish(_ event: Event, only connection: UUID? = nil) -> SequencedEvent {
        // Yield under the lock so concurrent publishers can't deliver out of seq order.
        let (sequenced, overflowed, sharedOverflowed) = state.withLock { state in
            state.lastSeq += 1
            let sequenced = SequencedEvent(seq: state.lastSeq, event: event)
            let overflowed = Self.deliver(sequenced, to: &state.subscribers)
            let shared = state.sharedSubscribers.isEmpty ? [] : Self.deliver(SharedEvent(sequenced, only: connection), to: &state.sharedSubscribers)
            let labelled = shared.map { (id, subscriber) in (subscriber, state.labels.removeValue(forKey: id) ?? Self.unnamed) }
            return (sequenced, overflowed, labelled)
        }
        // Coalescing left no room: the client sees its stream end, gets disconnected, and resyncs on reconnect.
        for (_, subscriber) in overflowed {
            self.overflowed(Self.unnamed, subscriber.pending)
            subscriber.finish()
        }
        for (subscriber, label) in sharedOverflowed {
            self.overflowed(label, subscriber.pending)
            subscriber.finish()
        }
        return sequenced
    }

    /// Yields `element` to each subscriber, dropping ended and overflowed ones; returns the overflowed (to report and finish
    /// outside the lock).
    private static func deliver<Element>(
        _ element: Element, to subscribers: inout [UUID: HubSubscriber<Element>]
    ) -> [(UUID, HubSubscriber<Element>)] {
        var overflowed: [(UUID, HubSubscriber<Element>)] = []
        for (id, subscriber) in subscribers {
            switch subscriber.deliver(element) {
            case .delivered: break
            case .ended: subscribers[id] = nil
            case .overflowed:
                subscribers[id] = nil
                overflowed.append((id, subscriber))
            }
        }
        return overflowed
    }
}
