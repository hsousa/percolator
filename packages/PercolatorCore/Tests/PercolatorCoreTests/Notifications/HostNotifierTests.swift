import Foundation
import Synchronization
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// What a `HostNotifier` seeds from: the sessions set here and the hub's watermark; while held, seeding waits.
actor SeedSource {
    private(set) var sessions: [Session]
    private(set) var calls = 0
    private var held = false
    /// The seq the seed claims to reflect; nil = the hub's at release.
    private var pinnedSeq: UInt64?
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(_ sessions: [Session]) { self.sessions = sessions }

    func set(_ sessions: [Session]) { self.sessions = sessions }
    func hold() { held = true }
    func pin(seq: UInt64) { pinnedSeq = seq }
    func release() {
        held = false
        waiters.forEach { $0.resume() }
        waiters = []
    }

    func seed(hub: EventHub) async -> (sessions: [Session], seq: UInt64) {
        calls += 1
        if held { await withCheckedContinuation { waiters.append($0) } }
        return (sessions, pinnedSeq ?? hub.lastSeq)
    }
}

/// A subscription's notifications, pumped in order; `finished` once its stream ends.
actor Collected {
    private(set) var items: [HostNotification] = []
    private(set) var finished = false

    func add(_ item: HostNotification) { items.append(item) }
    func finish() { finished = true }

    static func pump(_ subscription: NotificationSubscription) -> Collected {
        let collected = Collected()
        Task {
            for await item in subscription.events { await collected.add(item) }
            await collected.finish()
        }
        return collected
    }
}

@Suite(.timeLimit(.minutes(1))) struct HostNotifierTests {
    static let host = HostID(rawValue: "h")
    static let project = ProjectID(host: host, local: "p")
    static let other = ProjectID(host: host, local: "q")
    static let all = Set(NotificationKind.allCases)

    static func session(_ local: String, status: SessionStatus = .idle, unread: Bool = false, project: ProjectID = project) -> Session {
        Session(
            id: SessionID(host: host, local: local), projectID: project, name: local, workspace: .root, status: status,
            agents: [Agent(id: AgentID(host: host, local: "a-\(local)"), conversationID: nil, previousConversationIDs: [])],
            createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0), unread: unread
        )
    }

    struct Rig {
        let hub: EventHub
        let source: SeedSource
        let notifier: HostNotifier

        /// The notifier's clock (seconds since 1970), 1000 unless a test moves it.
        let clock: Clock

        final class Clock: Sendable {
            let seconds = Mutex<TimeInterval>(1_000)
        }

        init(_ seed: [Session], hubCapacity: Int = EventHub.defaultCapacity, held: Bool = false) async {
            let hub = EventHub()
            let clock = Clock()
            self.clock = clock
            let source = SeedSource(seed)
            if held { await source.hold() }
            let counter = Mutex(0)
            self.hub = hub
            self.source = source
            notifier = HostNotifier(
                hub: hub, initialSessions: { await source.seed(hub: hub) }, now: { Date(timeIntervalSince1970: clock.seconds.withLock { $0 }) },
                id: {
                    counter.withLock { value in
                        value += 1
                        return "n\(value)"
                    }
                },
                hubCapacity: hubCapacity
            )
            await notifier.start()
            if !held { await notifier.settled(through: hub.lastSeq) }
        }

        @discardableResult
        func upsert(_ session: Session) async -> UInt64 {
            let seq = hub.publish(.sessionUpserted(session)).seq
            await notifier.settled(through: seq)
            return seq
        }

        func removeProject(_ project: ProjectID) async {
            let seq = hub.publish(.projectRemoved(ProjectRemoved(projectID: project))).seq
            await notifier.settled(through: seq)
        }
    }

    /// Waits for `collected` to hold `count` items, then returns them.
    private func items(_ collected: Collected, count: Int) async -> [HostNotification] {
        _ = await pollUntil { await collected.items.count >= count }
        return await collected.items
    }

    @Test func theSeedIsBaselineAndNeverNews() async {
        let rig = await Rig([Self.session("a", status: .waiting), Self.session("b", status: .running)])
        let collected = Collected.pump(await rig.notifier.subscribe(kinds: Self.all, viewing: []))
        // Equal to the seed: no transition.
        await rig.upsert(Self.session("a", status: .waiting))
        // A sentinel change the subscriber does get: anything before it would have arrived first.
        await rig.upsert(Self.session("b", status: .waiting))
        let got = await items(collected, count: 1)
        #expect(got.map(\.sessionID.local) == ["b"])
        await rig.notifier.stop()
    }

    /// `previousAt` is when the notifier recorded the previous state: a limit in force then and cleared once `now` is past
    /// its reset still reads as a reset (judged at `now` it would already have lapsed).
    @Test func aLimitClearedAfterItsResetTimeIsALimitResetCarryingItsKind() async {
        let rig = await Rig([Self.session("a")])
        let collected = Collected.pump(await rig.notifier.subscribe(kinds: Self.all, viewing: []))
        var limited = Self.session("a")
        limited.agents[0].limit = AgentLimit(kind: .weekly, resetsAt: Date(timeIntervalSince1970: 2_000))
        await rig.upsert(limited)
        rig.clock.seconds.withLock { $0 = 3_000 }
        await rig.upsert(Self.session("a"))
        let got = await items(collected, count: 2)
        #expect(got.map(\.kind) == [.limitReached, .limitReset])
        #expect(got.last?.limitKind == .weekly)
        await rig.notifier.stop()
    }

    /// #620: settling waits for the seed, even through seq 0 (a fresh hub). Returning early let a test's first upsert land
    /// before the seed read the hub, so the seed (without that change) swallowed it as already reflected.
    @Test func settlingWaitsForTheSeed() async {
        let rig = await Rig([Self.session("a")], held: true)
        _ = await pollUntil { await rig.source.calls == 1 }
        let returned = Mutex(false)
        Task {
            await rig.notifier.settled(through: 0)
            returned.withLock { $0 = true }
        }
        _ = await pollUntil { await rig.notifier.settledWaiterCount == 1 || returned.withLock { $0 } }
        #expect(!returned.withLock { $0 })
        #expect(await rig.notifier.settledWaiterCount == 1)
        await rig.source.release()
        #expect(await pollUntil { returned.withLock { $0 } })
        await rig.notifier.stop()
    }

    @Test func aSessionFirstSeenAfterTheSeedIsBaseline() async {
        let rig = await Rig([Self.session("b", status: .running)])
        let collected = Collected.pump(await rig.notifier.subscribe(kinds: Self.all, viewing: []))
        await rig.upsert(Self.session("new", status: .waiting))
        await rig.upsert(Self.session("new", status: .stopped))
        let got = await items(collected, count: 1)
        #expect(got.map(\.kind) == [.stopped])
        await rig.notifier.stop()
    }

    @Test func eventsTheSeedAlreadyReflectsAreDropped() async {
        // Seeding waits while an older upsert sits in the hub stream: the seed (taken after it) already reflects it.
        let rig = await Rig([Self.session("a", status: .running)], held: true)
        let stale = rig.hub.publish(.sessionUpserted(Self.session("a", status: .waiting))).seq
        await rig.source.set([Self.session("a", status: .waiting)])
        await rig.source.release()
        await rig.notifier.settled(through: stale)
        let collected = Collected.pump(await rig.notifier.subscribe(kinds: Self.all, viewing: []))
        // Against the seed (waiting), a stop is the next news; the stale `waiting` upsert never counted as one.
        await rig.upsert(Self.session("a", status: .stopped))
        #expect(await items(collected, count: 1).map(\.kind) == [.stopped])
        await rig.notifier.stop()
    }

    @Test func aSubscriberGetsOnlyChangesAfterItSubscribed() async {
        let rig = await Rig([Self.session("a", status: .running), Self.session("b", status: .running)])
        let first = Collected.pump(await rig.notifier.subscribe(kinds: Self.all, viewing: []))
        await rig.upsert(Self.session("a", status: .waiting))
        let second = Collected.pump(await rig.notifier.subscribe(kinds: Self.all, viewing: []))
        await rig.upsert(Self.session("b", status: .waiting))
        #expect(await items(first, count: 2).map(\.sessionID.local) == ["a", "b"])
        #expect(await items(second, count: 1).map(\.sessionID.local) == ["b"])
        await rig.notifier.stop()
    }

    @Test func kindsFilterWhatIsDelivered() async {
        let rig = await Rig([Self.session("a", status: .running), Self.session("b", status: .running)])
        let collected = Collected.pump(await rig.notifier.subscribe(kinds: [.stopped], viewing: []))
        await rig.upsert(Self.session("a", status: .waiting))
        await rig.upsert(Self.session("b", status: .stopped))
        #expect(await items(collected, count: 1).map(\.kind) == [.stopped])
        await rig.notifier.stop()
    }

    @Test func viewingIsPerSubscriber() async {
        let rig = await Rig([Self.session("a", status: .running), Self.session("b", status: .running)])
        let a = SessionID(host: Self.host, local: "a"), b = SessionID(host: Self.host, local: "b")
        let watchingA = Collected.pump(await rig.notifier.subscribe(kinds: Self.all, viewing: [a]))
        let watchingB = Collected.pump(await rig.notifier.subscribe(kinds: Self.all, viewing: [b]))
        await rig.upsert(Self.session("a", status: .waiting))
        await rig.upsert(Self.session("b", status: .waiting))
        #expect(await items(watchingA, count: 1).map(\.sessionID) == [b])
        #expect(await items(watchingB, count: 1).map(\.sessionID) == [a])
        // Nothing more arrives for either (the other's change was the only one each got).
        await rig.upsert(Self.session("a", status: .stopped))
        #expect(await items(watchingB, count: 2).map(\.kind) == [.waiting, .stopped])
        #expect(await watchingA.items.count == 1)
        await rig.notifier.stop()
    }

    @Test func updateReplacesKindsAndViewing() async {
        let rig = await Rig([Self.session("a", status: .running), Self.session("b", status: .running)])
        let a = SessionID(host: Self.host, local: "a")
        let subscription = await rig.notifier.subscribe(kinds: [.stopped], viewing: [])
        let collected = Collected.pump(subscription)
        await rig.notifier.update(subscription.id, kinds: [.waiting], viewing: [a])
        await rig.upsert(Self.session("a", status: .waiting)) // viewed now
        await rig.upsert(Self.session("b", status: .stopped)) // kind no longer wanted
        await rig.upsert(Self.session("b", status: .waiting))
        #expect(await items(collected, count: 1).map { "\($0.sessionID.local):\($0.kind)" } == ["b:waiting"])
        await rig.notifier.stop()
    }

    @Test func emptyKindsDeliverNothing() async {
        let rig = await Rig([Self.session("a", status: .running)])
        let silent = Collected.pump(await rig.notifier.subscribe(kinds: [], viewing: []))
        let sentinel = Collected.pump(await rig.notifier.subscribe(kinds: Self.all, viewing: []))
        await rig.upsert(Self.session("a", status: .waiting))
        await rig.upsert(Self.session("a", status: .stopped))
        #expect(await items(sentinel, count: 2).count == 2)
        #expect(await silent.items.isEmpty)
        await rig.notifier.stop()
    }

    @Test func unsubscribeFinishesTheStreamAndDeliversNothingMore() async {
        let rig = await Rig([Self.session("a", status: .running)])
        let subscription = await rig.notifier.subscribe(kinds: Self.all, viewing: [])
        let collected = Collected.pump(subscription)
        await rig.notifier.unsubscribe(subscription.id)
        #expect(await pollUntil { await collected.finished })
        await rig.upsert(Self.session("a", status: .waiting))
        #expect(await collected.items.isEmpty)
        #expect(await rig.notifier.subscriberCount == 0)
        await rig.notifier.stop()
    }

    @Test func aDroppedStreamRemovesItsSubscriber() async {
        let rig = await Rig([Self.session("a", status: .running)])
        do {
            _ = await rig.notifier.subscribe(kinds: Self.all, viewing: [])
        }
        // The stream (and its continuation's consumer) is gone: onTermination removes it.
        #expect(await pollUntil { await rig.notifier.subscriberCount == 0 })
        await rig.notifier.stop()
    }

    @Test func aRemovedProjectDropsItsSessionsFromTheBaseline() async {
        let rig = await Rig([Self.session("a", status: .running), Self.session("q", status: .running, project: Self.other)])
        let collected = Collected.pump(await rig.notifier.subscribe(kinds: Self.all, viewing: []))
        await rig.removeProject(Self.project)
        // Seen again (same id): baseline, never news.
        await rig.upsert(Self.session("a", status: .waiting))
        // The other project's session is still known: its change is news.
        await rig.upsert(Self.session("q", status: .waiting, project: Self.other))
        #expect(await items(collected, count: 1).map(\.sessionID.local) == ["q"])
        // And the re-created one transitions from its new baseline.
        await rig.upsert(Self.session("a", status: .stopped))
        #expect(await items(collected, count: 2).map(\.sessionID.local) == ["q", "a"])
        await rig.notifier.stop()
    }

    @Test func aRemovedSessionLeavesTheBaseline() async {
        let rig = await Rig([Self.session("a", status: .running), Self.session("b", status: .running)])
        let collected = Collected.pump(await rig.notifier.subscribe(kinds: Self.all, viewing: []))
        let seq = rig.hub.publish(.sessionRemoved(SessionRemoved(sessionID: SessionID(host: Self.host, local: "a"), projectID: Self.project))).seq
        await rig.notifier.settled(through: seq)
        // Seen again (same id): baseline, never news. Its sibling is still known.
        await rig.upsert(Self.session("a", status: .waiting))
        await rig.upsert(Self.session("b", status: .waiting))
        #expect(await items(collected, count: 1).map(\.sessionID.local) == ["b"])
        await rig.notifier.stop()
    }

    @Test func concurrentSubscribersGetOneEventWithTheSameID() async {
        let rig = await Rig([Self.session("a", status: .running)])
        let one = Collected.pump(await rig.notifier.subscribe(kinds: Self.all, viewing: []))
        let two = Collected.pump(await rig.notifier.subscribe(kinds: Self.all, viewing: []))
        await rig.upsert(Self.session("a", status: .waiting))
        let first = await items(one, count: 1), second = await items(two, count: 1)
        #expect(first.count == 1 && second.count == 1)
        #expect(first.first?.id == second.first?.id)
        #expect(first.first?.id == "n1")
        await rig.notifier.stop()
    }

    @Test func noSubscribersStillMovesTheBaseline() async {
        let rig = await Rig([Self.session("a", status: .running)])
        await rig.upsert(Self.session("a", status: .waiting))
        let collected = Collected.pump(await rig.notifier.subscribe(kinds: Self.all, viewing: []))
        // Still waiting: no transition against the moved baseline.
        await rig.upsert(Self.session("a", status: .waiting))
        await rig.upsert(Self.session("a", status: .stopped))
        #expect(await items(collected, count: 1).map(\.kind) == [.stopped])
        await rig.notifier.stop()
    }

    @Test func archivedSessionsAreSkipped() async {
        let rig = await Rig([Self.session("a", status: .running)])
        let collected = Collected.pump(await rig.notifier.subscribe(kinds: Self.all, viewing: []))
        await rig.upsert(Self.session("a", status: .archived, unread: true))
        await rig.upsert(Self.session("a", status: .stopped))
        #expect(await items(collected, count: 1).map(\.kind) == [.stopped])
        await rig.notifier.stop()
    }

    /// The hub cuts off a notifier that falls behind; it subscribes again and re-seeds (what changed meanwhile is baseline).
    @Test func aCutOffHubStreamResubscribesAndReseeds() async {
        let rig = await Rig([Self.session("a", status: .running)], hubCapacity: 1, held: true)
        // Not consuming while seeding: the second event (another session, so nothing coalesces, #650) overflows the 1-slot
        // buffer and the hub ends the stream.
        rig.hub.publish(.sessionUpserted(Self.session("b", status: .waiting)))
        rig.hub.publish(.sessionUpserted(Self.session("a", status: .stopped)))
        await rig.source.set([Self.session("a", status: .stopped), Self.session("b", status: .waiting)])
        await rig.source.release()
        #expect(await pollUntil { await rig.source.calls == 2 })
        await rig.notifier.settled(through: rig.hub.lastSeq)
        let collected = Collected.pump(await rig.notifier.subscribe(kinds: Self.all, viewing: []))
        await rig.upsert(Self.session("a", status: .stopped))
        await rig.upsert(Self.session("a", status: .waiting))
        #expect(await items(collected, count: 1).map(\.kind) == [.waiting])
        await rig.notifier.stop()
    }

    /// #650: upserts the hub coalesced while the notifier lagged arrive as one transition, without a cut-off or re-seed.
    @Test func coalescedUpsertsReadAsOneTransition() async {
        let rig = await Rig([Self.session("a", status: .running)], hubCapacity: 1, held: true)
        await rig.source.pin(seq: 0)
        let collected = Collected.pump(await rig.notifier.subscribe(kinds: Self.all, viewing: []))
        rig.hub.publish(.sessionUpserted(Self.session("a", status: .waiting)))
        rig.hub.publish(.sessionUpserted(Self.session("a", status: .stopped)))
        await rig.source.release()
        await rig.notifier.settled(through: rig.hub.lastSeq)
        #expect(await items(collected, count: 1).map(\.kind) == [.stopped])
        #expect(await rig.source.calls == 1, "never cut off, never re-seeded")
        await rig.notifier.stop()
    }

    @Test func stopFinishesEverySubscription() async {
        let rig = await Rig([])
        let collected = Collected.pump(await rig.notifier.subscribe(kinds: Self.all, viewing: []))
        await rig.notifier.stop()
        #expect(await pollUntil { await collected.finished })
    }

    // MARK: Terminal (#194)

    @Test func aTerminalNotificationCarriesItsTerminalAndText() async {
        let rig = await Rig([Self.session("a")])
        let a = SessionID(host: Self.host, local: "a"), terminal = TerminalID(host: Self.host, local: "t")
        let collected = Collected.pump(await rig.notifier.subscribe(kinds: Self.all, viewing: []))
        await rig.notifier.terminalNotification(session: a, terminal: terminal, title: "Build", body: "done")
        await rig.notifier.terminalNotification(session: a, terminal: terminal, title: nil, body: "only body")
        await rig.notifier.terminalNotification(session: a, terminal: terminal, title: "", body: "") // nothing to say
        let got = await items(collected, count: 2)
        #expect(got == [
            HostNotification(id: "n1", sessionID: a, kind: .terminal, terminalID: terminal, title: "Build", body: "done"),
            HostNotification(id: "n2", sessionID: a, kind: .terminal, terminalID: terminal, title: nil, body: "only body"),
        ])
        await rig.notifier.stop()
    }

    @Test func aTerminalNotificationRespectsKindsAndViewing() async {
        let rig = await Rig([Self.session("a"), Self.session("b")])
        let a = SessionID(host: Self.host, local: "a"), b = SessionID(host: Self.host, local: "b")
        let terminal = TerminalID(host: Self.host, local: "t")
        let withoutTerminal = Collected.pump(await rig.notifier.subscribe(kinds: Self.all.subtracting([.terminal]), viewing: []))
        let viewingA = Collected.pump(await rig.notifier.subscribe(kinds: [.terminal], viewing: [a]))
        let sentinel = Collected.pump(await rig.notifier.subscribe(kinds: Self.all, viewing: []))
        await rig.notifier.terminalNotification(session: a, terminal: terminal, title: nil, body: "for a")
        await rig.notifier.terminalNotification(session: b, terminal: terminal, title: nil, body: "for b")
        #expect(await items(sentinel, count: 2).map(\.body) == ["for a", "for b"])
        #expect(await items(viewingA, count: 1).map(\.body) == ["for b"])
        #expect(await withoutTerminal.items.isEmpty)
        await rig.notifier.stop()
    }

    @Test func aTerminalNotificationForARemovedSessionIsHarmless() async {
        let rig = await Rig([Self.session("a")])
        let a = SessionID(host: Self.host, local: "a")
        let collected = Collected.pump(await rig.notifier.subscribe(kinds: Self.all, viewing: []))
        await rig.removeProject(Self.project)
        await rig.notifier.terminalNotification(session: a, terminal: TerminalID(host: Self.host, local: "t"), title: nil, body: "late")
        // Never seeded the baseline: the session coming back later is baseline, not a transition.
        await rig.upsert(Self.session("a", status: .waiting))
        #expect(await items(collected, count: 1).map(\.kind) == [.terminal])
        #expect(await rig.notifier.subscriberCount == 1)
        await rig.notifier.stop()
        // And after stop, nothing to deliver to.
        await rig.notifier.terminalNotification(session: a, terminal: TerminalID(host: Self.host, local: "t"), title: nil, body: "after stop")
    }

    private static func approval(_ session: String, site: String = "example.com") -> BrowserApprovalRequest {
        BrowserApprovalRequest(id: "r-\(session)", sessionID: SessionID(host: host, local: session), project: "/p", site: site)
    }

    @Test func aBrowserApprovalGoesToSubscribersNotViewingTheSession() async {
        let rig = await Rig([Self.session("a"), Self.session("b")])
        let a = SessionID(host: Self.host, local: "a")
        let viewing = Collected.pump(await rig.notifier.subscribe(kinds: [.browserApproval], viewing: [a]))
        let away = Collected.pump(await rig.notifier.subscribe(kinds: [.browserApproval], viewing: []))
        let sentinel = Collected.pump(await rig.notifier.subscribe(kinds: Self.all, viewing: []))
        await rig.notifier.browserApprovalNotification(request: Self.approval("a"))
        await rig.notifier.browserApprovalNotification(request: Self.approval("b", site: "other.org"))
        let expected = [
            HostNotification(id: "n1", sessionID: a, kind: .browserApproval, title: "example.com"),
            HostNotification(id: "n2", sessionID: SessionID(host: Self.host, local: "b"), kind: .browserApproval, title: "other.org"),
        ]
        #expect(await items(sentinel, count: 2) == expected)
        #expect(await items(away, count: 2) == expected)
        // The viewer only gets the session it is not showing.
        #expect(await items(viewing, count: 1) == [expected[1]])
        await rig.notifier.stop()
    }

    @Test func aBrowserApprovalRespectsKinds() async {
        let rig = await Rig([Self.session("a")])
        let without = Collected.pump(await rig.notifier.subscribe(kinds: Self.all.subtracting([.browserApproval]), viewing: []))
        let empty = Collected.pump(await rig.notifier.subscribe(kinds: [], viewing: []))
        let sentinel = Collected.pump(await rig.notifier.subscribe(kinds: [.browserApproval], viewing: []))
        await rig.notifier.browserApprovalNotification(request: Self.approval("a"))
        #expect(await items(sentinel, count: 1).count == 1)
        #expect(await without.items.isEmpty)
        #expect(await empty.items.isEmpty)
        await rig.notifier.stop()
    }
}
