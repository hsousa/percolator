import Foundation
import Testing
import Synchronization
import PercolatorProtocol
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct EventHubTests {
    static let project = Project(id: ProjectID(host: HostID(rawValue: "t"), local: "p"), name: "p", path: "/p", isGitRepository: false)

    @Test func eachHubHasItsOwnStableEpoch() {
        let first = EventHub()
        let second = EventHub()
        #expect(!first.epoch.isEmpty)
        let before = first.epoch
        first.publish(.projectUpserted(Self.project))
        #expect(first.epoch == before)
        #expect(first.epoch != second.epoch)
    }

    @Test func everySubscriberGetsSequencedEvents() async {
        let hub = EventHub()
        #expect(hub.lastSeq == 0)
        let first = hub.subscribe()
        let second = hub.subscribe()
        hub.publish(.projectUpserted(Self.project))
        let published = hub.publish(.projectUpserted(Self.project))
        #expect(published.seq == 2)
        #expect(hub.lastSeq == 2)

        var a = first.makeAsyncIterator()
        var b = second.makeAsyncIterator()
        #expect(await a.next()?.seq == 1)
        #expect(await a.next()?.seq == 2)
        #expect(await b.next() == SequencedEvent(seq: 1, event: .projectUpserted(Self.project)))
    }

    @Test func overflowingSubscriberIsCutOff() async {
        let hub = EventHub()
        let stream = hub.subscribe(capacity: 2)
        for _ in 0 ..< 3 {
            hub.publish(.projectUpserted(Self.project))
        }
        var iterator = stream.makeAsyncIterator()
        #expect(await iterator.next()?.seq == 1)
        #expect(await iterator.next()?.seq == 2)
        #expect(await iterator.next() == nil)
        #expect(hub.subscriberCount == 0)
    }

    /// #1257: a connection's cut-off subscription is reported with its label and how many events it had pending; one cut
    /// off from `subscribe` (no label) is reported too.
    @Test func anOverflowReportsTheSubscribersLabelAndPendingCount() async {
        let reports = Mutex<[String]>([])
        let hub = EventHub(overflowed: { label, pending in reports.withLock { $0.append("\(label) \(pending)") } })
        let shared = hub.subscribeShared(capacity: 2, label: "link 1a2b3c4d")
        let plain = hub.subscribe(capacity: 3)
        for _ in 0 ..< 4 {
            hub.publish(.projectUpserted(Self.project))
        }
        #expect(reports.withLock { $0 } == ["link 1a2b3c4d 2", "unnamed subscriber 3"])
        withExtendedLifetime((shared, plain)) {}
    }

    static func session(_ local: String, name: String) -> Session {
        Session(
            id: SessionID(host: HostID(rawValue: "t"), local: local), projectID: project.id, name: name, workspace: .root, status: .idle,
            agents: [], createdAt: Date(timeIntervalSince1970: 1), lastActivityAt: Date(timeIntervalSince1970: 1))
    }

    /// Applies up to `count` events (all until the end without one) the way a client mirror would (last write wins).
    static func drain(
        _ stream: AsyncStream<SequencedEvent>, count: Int = .max
    ) async -> (sessions: [SessionID: Session], events: [SequencedEvent]) {
        var sessions: [SessionID: Session] = [:]
        var events: [SequencedEvent] = []
        var iterator = stream.makeAsyncIterator()
        while events.count < count, let sequenced = await iterator.next() {
            events.append(sequenced)
            switch sequenced.event {
            case let .sessionUpserted(session): sessions[session.id] = session
            case let .sessionRemoved(removed): sessions[removed.sessionID] = nil
            default: break
            }
        }
        return (sessions, events)
    }

    /// #650: a stalled subscriber behind on upserts of few sessions keeps only each session's newest one and stays connected.
    @Test func aStalledSubscriberCoalescesUpsertsAndStaysConnected() async {
        let hub = EventHub()
        let stream = hub.subscribe(capacity: 4)
        var truth: [SessionID: Session] = [:]
        hub.publish(.projectUpserted(Self.project))
        for round in 0 ..< 50 {
            let session = Self.session(round.isMultiple(of: 2) ? "a" : "b", name: "n\(round)")
            truth[session.id] = session
            hub.publish(.sessionUpserted(session))
        }
        #expect(hub.subscriberCount == 1, "still connected")
        hub.publish(.projectUpserted(Self.project))
        let (sessions, events) = await Self.drain(stream, count: 4)
        #expect(sessions == truth)
        #expect(events.count == 4)
        #expect(events.first?.event == .projectUpserted(Self.project), "the oldest non-upsert keeps its place")
        #expect(events.last?.seq == hub.lastSeq)
        #expect(zip(events, events.dropFirst()).allSatisfy { $0.seq < $1.seq })
    }

    @Test func coalescingKeepsARemovalBetweenUpsertsInOrder() async {
        let hub = EventHub()
        let stream = hub.subscribe(capacity: 3)
        let removed = SessionRemoved(sessionID: Self.session("a", name: "x").id, projectID: Self.project.id)
        hub.publish(.sessionUpserted(Self.session("a", name: "1")))
        hub.publish(.sessionRemoved(removed))
        hub.publish(.sessionUpserted(Self.session("a", name: "2")))
        hub.publish(.sessionUpserted(Self.session("a", name: "3")))
        #expect(hub.subscriberCount == 1)
        let (sessions, events) = await Self.drain(stream, count: 3)
        #expect(events.map(\.seq) == [1, 2, 4], "the removal keeps the upsert before it")
        #expect(sessions == [removed.sessionID: Self.session("a", name: "3")])
    }

    /// An event about a session was sent after its upsert on purpose (it may name a tab only that upsert adds): the upsert
    /// before it stays, those after it still coalesce.
    @Test func anEventAboutASessionKeepsItsEarlierUpsert() async {
        let hub = EventHub()
        let stream = hub.subscribe(capacity: 3)
        let a = Self.session("a", name: "1")
        hub.publish(.sessionUpserted(a))
        hub.publish(.layoutRevealed(LayoutRevealParams(sessionID: a.id, surface: .diff)))
        hub.publish(.sessionUpserted(Self.session("a", name: "2")))
        hub.publish(.sessionUpserted(Self.session("a", name: "3")))
        #expect(hub.subscriberCount == 1)
        let (sessions, events) = await Self.drain(stream, count: 3)
        #expect(events.map(\.seq) == [1, 2, 4])
        #expect(sessions == [a.id: Self.session("a", name: "3")])
    }

    @Test func anEventAboutAnotherSessionIsNoBarrier() async {
        let hub = EventHub()
        let stream = hub.subscribe(capacity: 3)
        hub.publish(.sessionUpserted(Self.session("a", name: "1")))
        hub.publish(.layoutRevealed(LayoutRevealParams(sessionID: Self.session("b", name: "b").id, surface: .diff)))
        hub.publish(.sessionUpserted(Self.session("a", name: "2")))
        hub.publish(.sessionUpserted(Self.session("a", name: "3")))
        let (_, events) = await Self.drain(stream, count: 2)
        #expect(events.map(\.seq) == [2, 4])
    }

    @Test func aProjectRemovalKeepsEveryEarlierUpsert() async {
        let hub = EventHub()
        let stream = hub.subscribe(capacity: 3)
        hub.publish(.sessionUpserted(Self.session("a", name: "1")))
        hub.publish(.projectRemoved(ProjectRemoved(projectID: Self.project.id)))
        hub.publish(.sessionUpserted(Self.session("a", name: "2")))
        hub.publish(.sessionUpserted(Self.session("a", name: "3")))
        let (_, events) = await Self.drain(stream, count: 3)
        #expect(events.map(\.seq) == [1, 2, 4])
    }

    /// `agent.context` coalesces per agent; it is about its session, so the upsert before it stays.
    @Test func agentContextCoalescesPerAgentBehindItsSessionsUpsert() async {
        let hub = EventHub()
        let stream = hub.subscribe(capacity: 3)
        let a = Self.session("a", name: "1")
        let agent = AgentID(host: HostID(rawValue: "t"), local: "g")
        func context(_ used: Int) -> Event {
            .agentContext(AgentContext(sessionID: a.id, agentID: agent, context: ContextUsage(usedTokens: used)))
        }
        hub.publish(.sessionUpserted(a))
        // Full at each odd context: it supersedes both queued ones, leaving the upsert and itself.
        for used in 1 ... 21 {
            hub.publish(context(used))
        }
        #expect(hub.subscriberCount == 1)
        let (_, events) = await Self.drain(stream, count: 2)
        #expect(events.map(\.event) == [.sessionUpserted(a), context(21)])
    }

    @Test func eventsAboutASessionAreBarriersForItsUpserts() {
        let session = Self.session("a", name: "a").id
        let keys: [AnyHashable] = [EventHub.CoalescingKey.session(session)]
        let tabID = BrowserTabID(host: HostID(rawValue: "t"), local: "b")
        let tab = BrowserTab(id: tabID, url: "u", loading: false, contextID: nil)
        let viewer = BrowserViewerEvent(sessionID: session, tabID: tabID, kind: .cursor(2))
        let approval = BrowserApprovalRequest(id: "r", sessionID: session, project: "/p", site: "s")
        #expect(EventHub.coalescingBarrier(.browserViewer(viewer)) == .keys(keys))
        let pointer = BrowserAgentPointerEvent(sessionID: session, tabID: tabID, pointer: BrowserAgentPointer(kind: .click, x: 0, y: 0)!)
        #expect(EventHub.coalescingBarrier(.browserAgentPointer(pointer)) == .keys(keys))
        #expect(EventHub.coalescingKey(.browserAgentPointer(pointer)) == nil, "every click counts")
        let click = Event.browserSectionAction(BrowserSectionAction(sessionID: session, tabID: tabID, item: BrowserIssueSectionTests.issue))
        #expect(EventHub.coalescingBarrier(click) == .keys(keys) && EventHub.coalescingKey(click) == nil)
        #expect(EventHub.coalescingBarrier(.browserApprovalRequested(approval)) == .keys(keys))
        #expect(EventHub.coalescingBarrier(.browserTabState(BrowserTabState(sessionID: session, tab: tab))) == .keys(keys))
        #expect(EventHub.coalescingKey(.browserTabState(BrowserTabState(sessionID: session, tab: tab))) == .browserTab(tabID))
        let notes = BrowserNotes(sessionID: session, tabID: tabID, notes: [])
        #expect(EventHub.coalescingBarrier(.browserNotes(notes)) == .keys(keys))
        #expect(EventHub.coalescingKey(.browserNotes(notes)) == .browserNotes(tabID))
        let simulatorTab = SimulatorTabID(host: session.host, local: "m")
        let onApp = Event.simulatorNotes(SimulatorNotes(sessionID: session, tabID: simulatorTab, notes: []))
        #expect(EventHub.coalescingBarrier(onApp) == .keys(keys))
        #expect(EventHub.coalescingKey(onApp) == .simulatorNotes(simulatorTab))
        #expect(EventHub.coalescingBarrier(.sidebar(SidebarLayout())) == .all)
        #expect(EventHub.coalescingBarrier(.usageUpdated([:])) == HubBarrier.none)
        // #1591: the project's whole queue each time.
        let project = ProjectID(host: session.host, local: "p")
        #expect(EventHub.coalescingKey(.mergeQueueUpdated(ProjectMergeQueue(projectID: project))) == .mergeQueue(project))
        #expect(EventHub.coalescingKey(.usageUpdated([:])) == nil)
    }

    /// Coalescing must leave `capacity / 16` free, so a nearly full queue isn't rescanned on every publish.
    @Test func coalescingThatFreesTooLittleStillCutsOff() async {
        let hub = EventHub()
        let stream = hub.subscribe(capacity: 32)
        hub.publish(.sessionUpserted(Self.session("a", name: "1")))
        for index in 0 ..< 31 {
            hub.publish(.sessionUpserted(Self.session("b\(index)", name: "b")))
        }
        #expect(hub.subscriberCount == 1)
        hub.publish(.sessionUpserted(Self.session("a", name: "2")))
        #expect(hub.subscriberCount == 0, "dropping one upsert leaves 1 free, under 32 / 16")
        let (_, events) = await Self.drain(stream)
        #expect(events.count == 32)
    }

    @Test func aNonUpsertMakesRoomByCoalescingQueuedUpserts() async {
        let hub = EventHub()
        let stream = hub.subscribe(capacity: 2)
        hub.publish(.sessionUpserted(Self.session("a", name: "1")))
        hub.publish(.sessionUpserted(Self.session("a", name: "2")))
        hub.publish(.projectUpserted(Self.project))
        #expect(hub.subscriberCount == 1)
        let (_, events) = await Self.drain(stream, count: 2)
        #expect(events.map(\.seq) == [2, 3])
    }

    @Test func distinctSessionsBeyondCapacityStillCutOff() async {
        let hub = EventHub()
        let stream = hub.subscribe(capacity: 2)
        for local in ["a", "b", "c"] {
            hub.publish(.sessionUpserted(Self.session(local, name: local)))
        }
        #expect(hub.subscriberCount == 0)
        let (_, events) = await Self.drain(stream)
        #expect(events.map(\.seq) == [1, 2], "what was queued drains, then the stream ends")
    }

    @Test func aSharedSubscriberCoalescesToo() async {
        let hub = EventHub()
        let stream = hub.subscribeShared(capacity: 2)
        for round in 0 ..< 10 {
            hub.publish(.sessionUpserted(Self.session("a", name: "n\(round)")))
        }
        #expect(hub.subscriberCount == 1)
        hub.publish(.projectUpserted(Self.project))
        var iterator = stream.makeAsyncIterator()
        #expect(await iterator.next()?.sequenced.seq == 10)
        #expect(await iterator.next()?.sequenced.seq == 11)
    }

    @Test func cancellingAWaitingConsumerEndsItsIteration() async {
        let hub = EventHub()
        let stream = hub.subscribe()
        let consumer = Task {
            var count = 0
            for await _ in stream { count += 1 }
            return count
        }
        consumer.cancel()
        #expect(await untilCancelled(consumer) == 0)
        hub.publish(.projectUpserted(Self.project))
        #expect(hub.subscriberCount == 0, "a cancelled consumer is dropped at the next publish")
    }

    @Test func cancellingAConsumerParkedOnAnEmptyQueueEndsIt() async {
        let (subscriber, stream) = HubSubscriber<Int>.make(capacity: 4)
        let consumer = Task {
            var count = 0
            for await _ in stream { count += 1 }
            return count
        }
        #expect(subscriber.deliver(1) == .delivered)
        #expect(await waitFor { subscriber.hasWaiter })
        consumer.cancel()
        #expect(await untilCancelled(consumer) == 1)
        #expect(subscriber.isEnded)
        #expect(subscriber.deliver(2) == .ended)
    }

    @Test func aFinishedQueueDrainsThenEnds() async {
        let (subscriber, stream) = HubSubscriber<Int>.make(capacity: 4)
        #expect(subscriber.deliver(1) == .delivered)
        #expect(subscriber.deliver(2) == .delivered)
        subscriber.finish()
        #expect(subscriber.deliver(3) == .ended)
        var drained: [Int] = []
        for await value in stream { drained.append(value) }
        #expect(drained == [1, 2])
    }

    @Test func endedSubscriptionsAreRemoved() async {
        let hub = EventHub()
        do {
            let stream = hub.subscribe()
            _ = stream
        }
        // onTermination runs when the stream is released.
        #expect(hub.subscriberCount == 0)
    }
}
