import Foundation
import Synchronization
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// A relay behind the `PushHTTP` seam: records each request; answers `status(path)`, or never (until cancelled) while
/// `stuck`, or fails like a transport while `failure` is set.
final class FakeRelay: PushHTTP {
    struct Request: Sendable {
        let url: URL
        let json: [String: String]
        var path: String { url.path }
    }

    let requests = Mutex<[Request]>([])
    let statuses = Mutex<[String: Int]>([:])
    let stuck = Mutex(false)
    let failure = Mutex<String?>(nil)

    func post(_ url: URL, body: Data, timeout: Duration) async throws -> Int {
        let object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
        requests.withLock { $0.append(Request(url: url, json: object.compactMapValues { $0 as? String })) }
        if stuck.withLock({ $0 }) {
            // Never answers: the stream ends only when the send is cancelled.
            let (stream, continuation) = AsyncStream.makeStream(of: Void.self)
            defer { continuation.finish() }
            for await _ in stream {}
            throw CancellationError()
        }
        if let failure = failure.withLock({ $0 }) { throw URLError(.notConnectedToInternet, userInfo: [NSLocalizedDescriptionKey: failure]) }
        return statuses.withLock { $0[url.path] } ?? 204
    }

    func sent(_ path: String) -> [Request] { requests.withLock { $0.filter { $0.path == path } } }
}

@Suite(.timeLimit(.minutes(1))) struct PushSenderTests {
    static let host = HostID(rawValue: "h")
    static let project = ProjectID(host: host, local: "p")
    static let relay = "https://push.example.com"
    static let keyA = Data(repeating: 1, count: 32)
    static let keyB = Data(repeating: 2, count: 32)

    static func session(
        _ local: String, status: SessionStatus = .idle, unread: Bool = false, pending: PendingRequestSummary? = nil
    ) -> Session {
        var agent = Agent(id: AgentID(host: host, local: "a-\(local)"), conversationID: nil, previousConversationIDs: [])
        agent.pendingRequest = pending
        agent.unread = unread
        if status == .waiting { agent.turn = .waiting }
        if status == .stopped { agent.lastExit = AgentExit(reason: .crashed, message: nil, at: .distantPast) }
        return Session(
            id: SessionID(host: host, local: local), projectID: project, name: local, workspace: .root, status: status,
            agents: [agent], createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0))
    }

    static func registration(
        _ id: String, key: Data = keyA, kinds: [NotificationKind] = NotificationKind.allCases, muted: Bool = false, relay: String = relay
    ) -> PushRegistration {
        PushRegistration(relay: relay, id: id, key: key, kinds: kinds, muted: muted, registeredAt: Date(timeIntervalSince1970: 0))
    }

    final class Rig: Sendable {
        let hub: EventHub
        let notifier: HostNotifier
        let sender: PushSender
        let relay: FakeRelay
        let clock: ManualClock
        let timeoutClock: ManualClock
        let registrations: Locked<[String: PushRegistration]>
        let connected: Locked<Set<String>>
        let forgotten: Locked<[String]>
        let relays: Locked<[String]>
        /// Every delivery the sender recorded, in order: (device id, delivery).
        let recorded: Locked<[(device: String, delivery: PushDelivery)]>

        /// `source` (held or not) seeds the sender instead of `seed`; then the rig doesn't wait for the sender to settle.
        init(
            _ seed: [Session], registrations: [String: PushRegistration], source: SeedSource? = nil,
            hubCapacity: Int = EventHub.defaultCapacity,
            gate: any PushRoutingGate = AlwaysAwayGate(), recordedRelayIDs: Locked<[String]> = Locked([])
        ) async {
            let stored = Locked(registrations)
            self.registrations = stored
            let (hub, connected, forgotten) = (EventHub(), Locked<Set<String>>([]), Locked<[String]>([]))
            let (relay, clock, timeoutClock) = (FakeRelay(), ManualClock(), ManualClock())
            (self.hub, self.connected, self.forgotten, self.relay, self.clock, self.timeoutClock) = (hub, connected, forgotten, relay, clock, timeoutClock)
            let (relays, recorded) = (Locked([PushSenderTests.relay]), Locked<[(device: String, delivery: PushDelivery)]>([]))
            (self.relays, self.recorded) = (relays, recorded)
            let notifier = HostNotifier(hub: hub, initialSessions: { (seed, hub.lastSeq) })
            self.notifier = notifier
            let project = Project(id: PushSenderTests.project, name: "demo", path: "/demo", isGitRepository: true)
            let sender = PushSender(
                notifications: notifier, hub: hub,
                seed: {
                    guard let source else { return (seed, [project], hub.lastSeq) }
                    let seeded = await source.seed(hub: hub)
                    return (seeded.sessions, [project], seeded.seq)
                },
                registrations: { stored.withLock { $0 } },
                connected: { connected.withLock { $0 } },
                relays: { relays.withLock { $0 } },
                forget: { device, relayID in forgotten.withLock { $0.append("\(device)/\(relayID)") } },
                record: { device, relayID, delivery in
                    recordedRelayIDs.withLock { $0.append(relayID) }
                    recorded.withLock { $0.append((device, delivery)) }
                },
                hostID: "h", hostName: { "Mac" }, gate: gate, http: relay, clock: clock, timeoutClock: timeoutClock,
                now: { Date(timeIntervalSince1970: 1_000) }, hubCapacity: hubCapacity)
            self.sender = sender
            await notifier.observeViewing { [sender] viewed, before in Task { await sender.viewed(viewed, before: before) } }
            await notifier.start()
            await sender.start()
            if source == nil { await settle() }
        }

        func settle() async {
            await notifier.settled(through: hub.lastSeq)
            await sender.settled(through: hub.lastSeq)
        }

        func publish(_ event: Event) async {
            _ = hub.publish(event)
            await settle()
        }

        func upsert(_ session: Session) async { await publish(.sessionUpserted(session)) }

        /// Waits for `count` requests to `path`, then returns them.
        func sent(_ path: String, count: Int) async -> [FakeRelay.Request] {
            _ = await pollUntil { relay.sent(path).count >= count }
            return relay.sent(path)
        }

        func stop() async {
            await sender.stop()
            await notifier.stop()
        }
    }

    static func open<T: Decodable>(_ request: FakeRelay.Request, key: Data = keyA, as: T.Type) throws -> T {
        let sealed = try #require(Data(base64Encoded: request.json["payload"] ?? ""))
        let id = try #require(request.json["id"])
        return try PercolatorJSON.decoder().decode(T.self, from: PushSeal.open(sealed, key: key, deviceID: id))
    }

    @Test func aFinishedSessionIsSentSealedForTheDeviceWithItsHints() async throws {
        let rig = await Rig([Self.session("s")], registrations: ["d1": Self.registration("relay-1")])
        await rig.upsert(Self.session("s", unread: true))
        let sent = await rig.sent("/send", count: 1)
        let request = try #require(sent.first)
        #expect(request.url.absoluteString == "https://push.example.com/send")
        #expect(request.json["id"] == "relay-1")
        #expect(request.json["category"] == "info")
        #expect(request.json["level"] == "active")
        let alert = try Self.open(request, as: PushAlert.self)
        #expect(alert.kind == .finished)
        #expect(alert.hostID == "h" && alert.hostName == "Mac")
        #expect(alert.title == "Mac · demo · s")
        #expect(alert.body == "Finished.")
        #expect(alert.needsYouCount == 0)
        #expect(alert.sentAt == Date(timeIntervalSince1970: 1_000))
        #expect(request.json["thread"] == PushSeal.tag("thread", alert.sessionID?.description ?? "", key: Self.keyA))
        #expect(request.json["collapse"] == PushSeal.tag("collapse", alert.notificationID, key: Self.keyA))
        // Sealed for relay-1: another device id doesn't open it.
        let sealed = try #require(Data(base64Encoded: request.json["payload"] ?? ""))
        #expect(throws: (any Error).self) { try PushSeal.open(sealed, key: Self.keyA, deviceID: "relay-2") }
        await rig.stop()
    }

    @Test func mutedForegroundUnwantedKindsAndDisallowedRelaysGetNothing() async throws {
        let rig = await Rig([Self.session("s")], registrations: [
            "muted": Self.registration("r-muted", muted: true),
            "fg": Self.registration("r-fg"),
            "kinds": Self.registration("r-kinds", kinds: [.waiting]),
            "relay": Self.registration("r-relay", relay: "https://other.example.com"),
            "ok": Self.registration("r-ok"),
        ])
        rig.connected.withLock { $0 = ["fg"] }
        await rig.upsert(Self.session("s", unread: true))
        _ = await rig.sent("/send", count: 1)
        // A later push the good device gets too: anything the others were sent would have gone before it.
        await rig.upsert(Self.session("s", status: .stopped, unread: true))
        let sent = await rig.sent("/send", count: 2)
        #expect(sent.map { $0.json["id"] } == ["r-ok", "r-ok"])
        await rig.stop()
    }

    @Test func threadTagsAreStablePerSessionAndDifferPerDevice() async throws {
        let rig = await Rig([Self.session("s")], registrations: [
            "a": Self.registration("r-a", key: Self.keyA), "b": Self.registration("r-b", key: Self.keyB),
        ])
        await rig.upsert(Self.session("s", unread: true))
        await rig.upsert(Self.session("s", status: .stopped, unread: true))
        let sent = await rig.sent("/send", count: 4)
        let byDevice = Dictionary(grouping: sent) { $0.json["id"] ?? "" }
        let aThreads = Set(byDevice["r-a"]?.compactMap { $0.json["thread"] } ?? [])
        let bThreads = Set(byDevice["r-b"]?.compactMap { $0.json["thread"] } ?? [])
        #expect(aThreads.count == 1 && bThreads.count == 1)
        #expect(aThreads != bThreads)
        let collapses = Set(sent.compactMap { $0.json["collapse"] })
        #expect(collapses.count == 4)
        await rig.stop()
    }

    @Test func aWaitingApprovalIsTimeSensitiveCountsAsNeedsYouAndClearsOnceAnswered() async throws {
        let rig = await Rig([Self.session("s", status: .running)], registrations: ["d": Self.registration("r")])
        let request = PendingRequestSummary(requestID: "q1", kind: .approval, tool: "Bash", detail: "ls")
        await rig.upsert(Self.session("s", status: .waiting, pending: request))
        let sent = try #require(await rig.sent("/send", count: 1).first)
        #expect(sent.json["category"] == "needsYou")
        #expect(sent.json["level"] == "time-sensitive")
        let alert = try Self.open(sent, as: PushAlert.self)
        #expect(alert.body == "Approval needed: Bash · ls")
        #expect(alert.approval?.request == "q1")
        #expect(alert.needsYouCount == 1)
        #expect(await rig.sender.trackedIDs == [alert.notificationID])
        // Answered: the clear waits out the delay on the injected clock, then names it.
        await rig.upsert(Self.session("s", status: .running))
        #expect(await rig.sender.trackedIDs.isEmpty)
        await rig.clock.waitForSleepers(1)
        #expect(rig.relay.sent("/clear").isEmpty)
        rig.clock.advance(by: .seconds(2))
        let clear = try #require(await rig.sent("/clear", count: 1).first)
        #expect(clear.json["id"] == "r")
        let opened = try Self.open(clear, as: PushClear.self)
        #expect(opened.notificationIDs == [alert.notificationID])
        #expect(opened.needsYouCount == 0)
        #expect(opened.hostID == "h")
        // #1129: the phone orders counts by it.
        #expect(opened.sentAt == Date(timeIntervalSince1970: 1_000))
        await rig.stop()
    }

    /// Review fix: an approval answered before the sender read the session is never pushed (its Allow / Deny would act
    /// on a resolved request).
    @Test func anApprovalAnsweredBeforeItIsReadIsNotPushed() {
        let agent = AgentID(host: Self.host, local: "a-s")
        let approval = HostNotification(
            id: "n", sessionID: Self.session("s").id, kind: .waiting, approval: HostNotificationApproval(agent: agent, request: "q1"))
        let pending = { (id: String) in PendingRequestSummary(requestID: id, kind: .approval, tool: "Bash") }
        #expect(PushSender.stillWaiting(approval, in: Self.session("s", status: .waiting, pending: pending("q1"))))
        #expect(!PushSender.stillWaiting(approval, in: Self.session("s", status: .waiting, pending: pending("q2"))))
        #expect(!PushSender.stillWaiting(approval, in: Self.session("s", status: .running)))
        let question = HostNotification(id: "n", sessionID: Self.session("s").id, kind: .waiting)
        #expect(PushSender.stillWaiting(question, in: Self.session("s", status: .waiting)))
        #expect(!PushSender.stillWaiting(question, in: Self.session("s", status: .running)))
        // An agent's own question: another agent of the session waiting isn't it (ADR 0056).
        let own = HostNotification(id: "n", sessionID: Self.session("s").id, kind: .waiting, agentID: agent)
        var session = Self.session("s", status: .waiting)
        session.agents[0].turn = .waiting
        var other = session.agents[0]
        other.id = AgentID(host: Self.host, local: "b-s")
        session.agents.append(other)
        #expect(session.agents[0].id == agent && PushSender.stillWaiting(own, in: session))
        session.agents[0].turn = nil
        #expect(!PushSender.stillWaiting(own, in: session))
        #expect(PushSender.stillWaiting(HostNotification(id: "n", sessionID: Self.session("s").id, kind: .finished), in: Self.session("s")))
    }

    /// Review fix: a read in a hub gap still clears after the re-seed (read is a state, not an edge).
    @Test func aReseedSeesReadsFromTheGap() async throws {
        let source = SeedSource([Self.session("s"), Self.session("w")])
        let rig = await Rig([Self.session("s")], registrations: ["d": Self.registration("r")], source: source, hubCapacity: 1)
        await rig.settle()
        await rig.upsert(Self.session("s", unread: true))
        let alert = try Self.open(try #require(await rig.sent("/send", count: 1).first), as: PushAlert.self)
        // A gap: the stream is cut off while the seed is held; meanwhile the session was read.
        await source.hold()
        await source.set([Self.session("s"), Self.session("w")])
        // Hundreds of distinct sessions published back to back (nothing coalesces) overflow the 1-slot buffer.
        for index in 0..<500 { rig.hub.publish(.sessionUpserted(Self.session("gap\(index)"))) }
        #expect(await pollUntil { await source.calls == 2 })
        await source.release()
        await rig.settle()
        #expect(await pollUntil { await rig.sender.trackedIDs.isEmpty })
        await rig.clock.waitForSleepers(1)
        rig.clock.advance(by: .seconds(2))
        let clear = try Self.open(try #require(await rig.sent("/clear", count: 1).first), as: PushClear.self)
        #expect(clear.notificationIDs == [alert.notificationID])
        #expect(clear.needsYouCount == 0)
        await rig.stop()
    }

    @Test func readingTheSessionClearsWhatWasPushed() async throws {
        let rig = await Rig([Self.session("s")], registrations: ["d": Self.registration("r")])
        await rig.upsert(Self.session("s", unread: true))
        let alert = try Self.open(try #require(await rig.sent("/send", count: 1).first), as: PushAlert.self)
        // An unrelated upsert while still unread resolves nothing.
        await rig.upsert(Self.session("s", status: .running, unread: true))
        #expect(await rig.sender.trackedIDs == [alert.notificationID])
        await rig.upsert(Self.session("s"))
        await rig.clock.waitForSleepers(1)
        rig.clock.advance(by: .seconds(2))
        let clear = try #require(await rig.sent("/clear", count: 1).first)
        #expect(try Self.open(clear, as: PushClear.self).notificationIDs == [alert.notificationID])
        await rig.stop()
    }

    /// ADR 0056: a push is about one agent; it goes once that one is read or closed, whatever the others hold.
    @Test(arguments: [true, false]) func aPushFollowsItsOwnAgent(closes: Bool) async throws {
        var base = Self.session("s", unread: true)
        base.agents.append(Agent(id: AgentID(host: Self.host, local: "b"), conversationID: nil, previousConversationIDs: []))
        let rig = await Rig([base], registrations: ["d": Self.registration("r")])
        var both = base
        both.agents[1].unread = true
        await rig.upsert(both)
        let alert = try Self.open(try #require(await rig.sent("/send", count: 1).first), as: PushAlert.self)
        #expect(alert.agentID == both.agents[1].id, "a tap shows its tab")
        var otherRead = both
        otherRead.agents[0].unread = false
        await rig.upsert(otherRead)
        #expect(await rig.sender.trackedIDs == [alert.notificationID], "the other agent was read, not this one")
        await rig.upsert(both)
        var resolved = both
        if closes { resolved.agents.removeLast() } else { resolved.agents[1].unread = false }
        await rig.upsert(resolved)
        #expect(await !rig.sender.trackedIDs.contains(alert.notificationID), "the first is still unread")
        await rig.stop()
    }

    @Test func aClientViewingTheSessionClearsIt() async throws {
        let rig = await Rig([Self.session("s")], registrations: ["d": Self.registration("r")])
        await rig.upsert(Self.session("s", status: .stopped))
        _ = await rig.sent("/send", count: 1)
        let viewer = await rig.notifier.subscribe(kinds: [.finished], viewing: [])
        await rig.notifier.update(viewer.id, kinds: [.finished], viewing: [Self.session("s").id])
        _ = await pollUntil { await rig.sender.trackedIDs.isEmpty }
        #expect(await rig.sender.trackedIDs.isEmpty)
        await rig.clock.waitForSleepers(1)
        rig.clock.advance(by: .seconds(2))
        #expect(await rig.sent("/clear", count: 1).count == 1)
        await rig.stop()
    }

    /// ADR 0056: showing one agent's tab reads only that agent's push; the one shown before isn't read again.
    @Test func aClientViewingAnAgentClearsOnlyThatAgents() async throws {
        var both = Self.session("s")
        both.agents.append(Agent(id: AgentID(host: Self.host, local: "b"), conversationID: nil, previousConversationIDs: []))
        let (one, two) = (both.agents[0].id, both.agents[1].id)
        let rig = await Rig([both], registrations: ["d": Self.registration("r")])
        let viewer = await rig.notifier.subscribe(kinds: [.finished], viewing: ViewedAgents(sessions: [both.id], agents: [one]))
        both.agents[0].unread = true
        both.agents[1].unread = true
        await rig.upsert(both)
        #expect(await rig.sent("/send", count: 2).count == 2)
        await rig.notifier.update(viewer.id, kinds: [.finished], viewing: ViewedAgents(sessions: [both.id], agents: [one, two]))
        #expect(await pollUntil { await rig.sender.trackedIDs.count == 1 }, "the first was on screen all along: nothing new was read")
        await rig.stop()
    }

    /// ADR 0056: two agents wait at once; each push goes with its own request, whatever the other waits on.
    @Test func aWaitingPushFollowsItsOwnAgentsRequest() async throws {
        let pending = { (id: String) in PendingRequestSummary(requestID: id, kind: .approval, tool: "Bash") }
        var both = Self.session("s", status: .running)
        both.agents.append(Agent(id: AgentID(host: Self.host, local: "b"), conversationID: nil, previousConversationIDs: []))
        let rig = await Rig([both], registrations: ["d": Self.registration("r")])
        both.status = .waiting
        for (index, id) in ["q1", "q2"].enumerated() {
            both.agents[index].turn = .waiting
            both.agents[index].pendingRequest = pending(id)
        }
        await rig.upsert(both)
        let alerts = try await rig.sent("/send", count: 2).map { try Self.open($0, as: PushAlert.self) }
        #expect(Set(alerts.compactMap(\.approval?.request)) == ["q1", "q2"])
        both.agents[0].turn = .running
        both.agents[0].pendingRequest = nil
        await rig.upsert(both)
        #expect(await rig.sender.trackedIDs == Set(alerts.filter { $0.approval?.request == "q2" }.map(\.notificationID)))
        await rig.stop()
    }

    @Test func archivingRemovingOrRemovingTheProjectClears() async throws {
        let sessions = ["s", "t", "u", "v"].map { Self.session($0) }
        let rig = await Rig(sessions, registrations: ["d": Self.registration("r")])
        for name in ["s", "t", "u", "v"] { await rig.upsert(Self.session(name, unread: true)) }
        let alerts = try await rig.sent("/send", count: 4).map { try Self.open($0, as: PushAlert.self) }
        let ids = Dictionary(uniqueKeysWithValues: alerts.map { ($0.sessionID?.local ?? "", $0.notificationID) })
        await rig.upsert(Self.session("s", status: .archived, unread: true))
        #expect(await rig.sender.trackedIDs.count == 3)
        await rig.publish(.sessionRemoved(SessionRemoved(sessionID: Self.session("t").id, projectID: Self.project)))
        #expect(await rig.sender.trackedIDs.count == 2)
        // A project's sessions resolve together: one clear names both.
        await rig.publish(.projectRemoved(ProjectRemoved(projectID: Self.project)))
        #expect(await rig.sender.trackedIDs.isEmpty)
        await rig.clock.waitForSleepers(3)
        rig.clock.advance(by: .seconds(2))
        let clears = try await rig.sent("/clear", count: 3).map { try Self.open($0, as: PushClear.self).notificationIDs }
        let (s, t, u, v) = (try #require(ids["s"]), try #require(ids["t"]), try #require(ids["u"]), try #require(ids["v"]))
        #expect(Set(clears) == [[s], [t], [u, v].sorted()])
        await rig.stop()
    }

    /// Each notification waits for the sender's seed; a hub stream cut off while it lags is followed again and re-seeded.
    @Test func notificationsWaitForTheSeedAndACutOffStreamReseeds() async throws {
        let source = SeedSource([Self.session("s")])
        await source.hold()
        let rig = await Rig([Self.session("s")], registrations: ["d": Self.registration("r")], source: source, hubCapacity: 1)
        _ = await pollUntil { await source.calls == 1 }
        let returned = Locked(false)
        Task {
            await rig.sender.settled(through: 0)
            returned.withLock { $0 = true }
        }
        // Not consuming while seeding: two upserts of different sessions overflow the 1-slot buffer.
        rig.hub.publish(.sessionUpserted(Self.session("t")))
        rig.hub.publish(.sessionUpserted(Self.session("u")))
        #expect(!returned.withLock { $0 })
        await source.release()
        #expect(await pollUntil { returned.withLock { $0 } })
        #expect(await pollUntil { await source.calls == 2 })
        await rig.settle()
        await rig.upsert(Self.session("s", unread: true))
        #expect(await rig.sent("/send", count: 1).count == 1)
        await rig.stop()
    }

    /// #1240: no site approval waits on anyone, whatever the hub carries.
    @Test func aSiteApprovalEventIsNeverNeedsYou() async throws {
        let rig = await Rig([Self.session("s")], registrations: ["d": Self.registration("r")])
        let request = BrowserApprovalRequest(id: "b1", sessionID: Self.session("s").id, project: "demo", site: "x.com")
        await rig.publish(.browserApprovalRequested(request))
        await rig.upsert(Self.session("s", unread: true))
        let alert = try Self.open(try #require(await rig.sent("/send", count: 1).first), as: PushAlert.self)
        #expect(alert.needsYouCount == 0)
        await rig.stop()
    }

    @Test func aTerminalAlertIsPassiveAndCutToTheRelaysLimit() async throws {
        let rig = await Rig([Self.session("s")], registrations: ["d": Self.registration("r")])
        let session = Self.session("s").id
        await rig.notifier.terminalNotification(
            session: session, terminal: TerminalID(host: Self.host, local: "t"), title: "Build", body: String(repeating: "x", count: 10_000))
        let sent = try #require(await rig.sent("/send", count: 1).first)
        #expect(sent.json["level"] == "passive")
        #expect(sent.json["category"] == "info")
        #expect((sent.json["payload"] ?? "").count <= PushSeal.maxBase64Length)
        let body = try JSONSerialization.data(withJSONObject: sent.json)
        #expect(body.count < 4_096)
        let alert = try Self.open(sent, as: PushAlert.self)
        #expect(alert.title == "Mac · Build")
        #expect(alert.subtitle == "Mac · s · Terminal")
        #expect(alert.body.hasSuffix("…"))
        await rig.stop()
    }

    @Test(arguments: [404, 410]) func anUnknownOrGoneDeviceIsForgotten(status: Int) async throws {
        let rig = await Rig([Self.session("s")], registrations: ["d": Self.registration("r")])
        rig.relay.statuses.withLock { $0["/send"] = status }
        await rig.upsert(Self.session("s", unread: true))
        #expect(await pollUntil { rig.forgotten.withLock { $0 } == ["d/r"] })
        // Not cleared there afterwards either.
        await rig.upsert(Self.session("s"))
        _ = await pollUntil { await rig.sender.inFlight == 0 }
        #expect(rig.clock.sleeperCount == 0)
        await rig.stop()
    }

    @Test func clearErrorsForgetNothing() async throws {
        let rig = await Rig([Self.session("s")], registrations: ["d": Self.registration("r")])
        rig.relay.statuses.withLock { $0["/clear"] = 410 }
        await rig.upsert(Self.session("s", unread: true))
        _ = await rig.sent("/send", count: 1)
        await rig.upsert(Self.session("s"))
        await rig.clock.waitForSleepers(1)
        rig.clock.advance(by: .seconds(2))
        _ = await rig.sent("/clear", count: 1)
        _ = await pollUntil { await rig.sender.inFlight == 0 }
        #expect(rig.forgotten.withLock { $0 }.isEmpty)
        await rig.stop()
    }

    @Test func aStuckRelayStallsNeitherTheSenderNorOtherSubscribers() async throws {
        let rig = await Rig([Self.session("s")], registrations: ["d": Self.registration("r")])
        rig.relay.stuck.withLock { $0 = true }
        let other = Collected.pump(await rig.notifier.subscribe(kinds: Set(NotificationKind.allCases), viewing: []))
        await rig.upsert(Self.session("s", unread: true))
        await rig.upsert(Self.session("s", status: .stopped, unread: true))
        #expect(await rig.sent("/send", count: 2).count == 2)
        #expect(await pollUntil { await other.items.count == 2 })
        #expect(await rig.sender.inFlight == 2)
        // Stopping cancels the stuck sends.
        await rig.stop()
        #expect(await rig.sender.inFlight == 0)
    }

    @Test func aRelayTimeoutEndsTheSend() async throws {
        let rig = await Rig([Self.session("s")], registrations: ["d": Self.registration("r")])
        rig.relay.stuck.withLock { $0 = true }
        await rig.upsert(Self.session("s", unread: true))
        _ = await rig.sent("/send", count: 1)
        await rig.timeoutClock.waitForSleepers(1)
        rig.timeoutClock.advance(by: .seconds(5))
        #expect(await pollUntil { await rig.sender.inFlight == 0 })
        await rig.stop()
    }

    @Test func nothingIsSentWithoutARegisteredDevice() async throws {
        let rig = await Rig([Self.session("s")], registrations: [:])
        await rig.upsert(Self.session("s", unread: true))
        // The upsert settles the hub follow, not the notification it causes: register only once that one is decided.
        #expect(await pollUntil { await rig.sender.handledNotifications == 1 })
        rig.registrations.withLock { $0 = ["d": Self.registration("r")] }
        await rig.upsert(Self.session("s", status: .stopped, unread: true))
        let sent = await rig.sent("/send", count: 1)
        #expect(sent.count == 1)
        #expect(try Self.open(try #require(sent.first), as: PushAlert.self).kind == .stopped)
        #expect(await rig.sender.trackedIDs.count == 1)
        await rig.stop()
    }
}
