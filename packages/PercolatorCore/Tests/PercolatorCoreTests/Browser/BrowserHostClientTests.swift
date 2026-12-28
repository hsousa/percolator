import Foundation
import Synchronization
import Testing

@testable import PercolatorCore
import PercolatorProtocol

@Suite("BrowserHostClient", .timeLimit(.minutes(1)))
struct BrowserHostClientTests {
    private func makeClient(_ fake: FakeBrowserHost, bundledBuild: String? = nil,
                            restartDelay: Duration = .milliseconds(20), healthyUptime: Duration = .seconds(60),
                            idleTimeout: Duration = .seconds(60), requestTimeout: Duration = .seconds(5),
                            killAfter: Duration = .milliseconds(20), writeTimeout: Duration = .seconds(5),
                            clock: any Clock<Duration> = ContinuousClock()) -> BrowserHostClient {
        BrowserHostClient(launcher: fake, bundledBuild: bundledBuild, restartDelay: restartDelay, healthyUptime: healthyUptime,
                          idleTimeout: idleTimeout, requestTimeout: requestTimeout, killAfter: killAfter,
                          writeTimeout: writeTimeout, clock: clock)
    }

    private func makeClient(_ fake: FakeBrowserHost, bundle: BundleOnDisk, healthyUptime: Duration = .seconds(60),
                            requestTimeout: Duration = .seconds(5)) -> BrowserHostClient {
        BrowserHostClient(launcher: fake, bundledBuild: { bundle.build }, restartDelay: .milliseconds(20),
                          healthyUptime: healthyUptime, requestTimeout: requestTimeout, killAfter: .milliseconds(20))
    }

    /// The bundle on disk as the provider sees it: changeable while the client runs (an update under a running daemon).
    private final class BundleOnDisk: Sendable {
        private let value: Mutex<String?>
        init(_ build: String?) { value = Mutex(build) }
        var build: String? { value.withLock { $0 } }
        func update(_ build: String?) { value.withLock { $0 = build } }
    }

    /// Bounded by the test's time limit, not wall time (`waitFor`): a starved pool can delay a launch + send by > 5 s.
    private func eventually(_ condition: @Sendable () async -> Bool) async -> Bool {
        await waitFor(condition)
    }

    private func error(_ body: () async throws -> Void) async -> (any Error)? {
        do {
            try await body()
            return nil
        } catch {
            return error
        }
    }

    private func hostError(_ body: () async throws -> Void) async -> BrowserHostError? {
        await error(body) as? BrowserHostError
    }

    // 1
    @Test func createTabLaunchesOnceAndSendsTabCreateAfterReady() async throws {
        let fake = FakeBrowserHost()
        fake.setReadyDelay(.milliseconds(30))
        let client = makeClient(fake)
        try await client.createTab(id: "t1", url: "https://a.example", width: 800, height: 600)
        #expect(fake.log == ["launch#1", "ready#1", "tab.create#1"])
        let create = try #require(fake.requests(op: BrowserHostOp.tabCreate).first)
        #expect(create.args == ["id": "t1", "url": "https://a.example", "w": "800", "h": "600", "origin": "person"])
        #expect(await client.status == .running)

        try await client.createTab(id: "t2", url: "https://b.example", width: 10, height: 20)
        #expect(fake.launchCount == 1)
        #expect(fake.requests(op: BrowserHostOp.tabCreate).count == 2)
        #expect(await client.tabs == [BrowserHostTabInfo(id: "t1", url: "https://a.example", width: 800, height: 600),
                                      BrowserHostTabInfo(id: "t2", url: "https://b.example", width: 10, height: 20)])

        try await client.navigate(tab: "t1", url: "https://c.example", origin: .agent)
        let nav = try #require(fake.requests(op: BrowserHostOp.nav).first)
        #expect(nav.tab == "t1")
        #expect(nav.args == ["url": "https://c.example", "origin": "agent"])
        #expect(await client.tabs.first?.url == "https://c.example")
        await client.stop()
    }

    /// #1666: a page's history goes out with its create, follows the host's reports, and comes back after a crash.
    @Test func aReplayRestoresTheHistoryTheHostLastReported() async throws {
        let fake = FakeBrowserHost()
        let client = makeClient(fake)
        let page = BrowserPageHistory(url: "https://b.example", back: #"["https://a.example","A"]"#, origin: .agent)
        try await client.createTab(id: "t1", page: page, width: 100, height: 100)
        let created = try #require(fake.requests(op: BrowserHostOp.tabCreate).first)
        #expect(created.args["back"] == page.back && created.args["forward"] == nil && created.args["origin"] == "agent")
        let forward = #"["https://c.example","C"]"#
        fake.emit(BrowserHostEvent(event: BrowserHostEventName.history, tab: "t1", data: ["back": "[]", "forward": forward]))
        #expect(await eventually { await client.tabs.first?.forward == forward })
        fake.crash()
        #expect(await eventually { await client.status == .restarting })
        try await client.ensureHost()
        let replayed = try #require(fake.requests(op: BrowserHostOp.tabCreate).last)
        #expect(replayed.args["back"] == nil && replayed.args["forward"] == forward && replayed.args["restore"] == "true")
        await client.stop()
    }

    // 2
    @Test func aTabPastTheHostsLimitIsRefusedWithoutIO() async throws {
        let fake = FakeBrowserHost()
        let client = makeClient(fake)
        for index in 1...BrowserHostClient.maxTabs {
            try await client.createTab(id: "t\(index)", url: "https://x.example", width: 100, height: 100)
        }
        let refused = await hostError { try await client.createTab(id: "one more", url: "https://x.example", width: 100, height: 100) }
        #expect(refused == .tabLimit)
        #expect(fake.requests(op: BrowserHostOp.tabCreate).count == 16)
        #expect(await client.tabs.count == 16)
        await client.stop()
    }

    /// #1666: the host still counts a tab that is closing: the create asks again, and ends as the limit if room never comes.
    @Test func aCreateWaitsForAClosingTab() async throws {
        let fake = FakeBrowserHost()
        let clock = ManualClock()
        let client = BrowserHostClient(launcher: fake, bundledBuild: nil, restartDelay: .seconds(1), clock: clock)
        fake.refuseTabCreate("t", code: "tabLimit")
        let create = Task { try await client.createTab(id: "t", url: "https://x.example", width: 100, height: 100) }
        #expect(await waitFor { fake.requests(op: BrowserHostOp.tabCreate).count == 1 })
        fake.allowTabCreate("t")
        #expect(await waitFor {
            clock.advance(by: BrowserHostClient.closingRetryDelay)
            return await client.tabs.map(\.id) == ["t"]
        })
        try await create.value
        fake.refuseTabCreate("u", code: "tabLimit")
        let refused = Task { await hostError { try await client.createTab(id: "u", url: "https://x.example", width: 100, height: 100) } }
        #expect(await waitFor {
            clock.advance(by: BrowserHostClient.closingRetryDelay)
            return fake.requests(op: BrowserHostOp.tabCreate).filter { $0.args["id"] == "u" }.count == BrowserHostClient.closingRetries
        })
        clock.advance(by: BrowserHostClient.closingRetryDelay)
        #expect(await waitFor { clock.advance(by: BrowserHostClient.closingRetryDelay); return await client.tabs.count == 1 })
        #expect(await refused.value == .tabLimit)
        await client.stop()
    }

    // 3
    @Test func crashFailsInFlightAndRelaunchReplaysTabsWithLatestURL() async throws {
        let fake = FakeBrowserHost()
        // The restart delay runs on the manual clock (#775): no relaunch before the advance, one after.
        let restartDelay: Duration = .seconds(1)
        let clock = ManualClock()
        let client = makeClient(fake, restartDelay: restartDelay, clock: clock)
        let events = await client.events
        let sawURL = Task { () -> BrowserHostEvent? in
            for await event in events where event.event == BrowserHostEventName.url { return event }
            return nil
        }
        try await client.createTab(id: "t1", url: "https://a.example", width: 800, height: 600)
        try await client.createTab(id: "t2", url: "https://b.example", width: 400, height: 300)
        fake.emit(BrowserHostEvent(event: BrowserHostEventName.url, tab: "t1", data: ["url": "https://a2.example"]))
        #expect(await eventually { await client.tabs.first?.url == "https://a2.example" })
        #expect(await sawURL.value?.data["url"] == "https://a2.example")

        fake.hang(BrowserHostOp.reload)
        let inFlight = Task { try await client.send(BrowserHostRequest(op: BrowserHostOp.reload, tab: "t1")) }
        #expect(await eventually { fake.requests(op: BrowserHostOp.reload).count == 1 })
        fake.crash()
        let failure = await hostError { _ = try await inFlight.value }
        #expect(failure == .unavailable("crashed"))
        #expect(await client.status == .restarting)

        fake.unhang(BrowserHostOp.reload)
        let next = Task { try await client.send(BrowserHostRequest(op: BrowserHostOp.back, tab: "t2")) }
        // One tick short of the delay: the request still waits, nothing relaunched.
        await clock.waitForSleepers(1)
        clock.advance(by: restartDelay - .milliseconds(1))
        await clock.waitForSleepers(1)
        #expect(await client.restartWaiterCount == 1)
        #expect(fake.launchCount == 1)
        clock.advance(by: .milliseconds(1))
        _ = try await untilCancelled(next)
        #expect(fake.launchCount == 2)
        let second = fake.received.filter { $0.launch == 2 }.map(\.request)
        #expect(second.map(\.op) == [BrowserHostOp.tabCreate, BrowserHostOp.tabCreate, BrowserHostOp.back])
        #expect(second[0].args == ["id": "t1", "url": "https://a2.example", "w": "800", "h": "600", "origin": "person", "restore": "true"])
        #expect(second[1].args == ["id": "t2", "url": "https://b.example", "w": "400", "h": "300", "origin": "person", "restore": "true"])
        #expect(await client.status == .running)
        await client.stop()
    }

    // 3b
    @Test func replayAfterCrashCarriesEachTabsLastOrigin() async throws {
        let fake = FakeBrowserHost()
        let client = makeClient(fake)
        try await client.createTab(id: "t1", url: "https://a.example", width: 100, height: 100)
        try await client.createTab(id: "t2", url: "https://b.example", width: 100, height: 100, origin: .agent)
        try await client.createTab(id: "t3", url: "https://c.example", width: 100, height: 100)
        try await client.createTab(id: "t4", url: "https://d.example", width: 100, height: 100, origin: .agent)
        let created = fake.requests(op: BrowserHostOp.tabCreate).map { $0.args["origin"] }
        #expect(created == ["person", "agent", "person", "agent"])

        try await client.navigate(tab: "t1", url: "https://a2.example", origin: .agent)
        try await client.navigate(tab: "t2", url: "https://b2.example", origin: .person)
        _ = try await client.send(BrowserHostRequest(op: BrowserHostOp.cdp, tab: "t3", args: ["m": #"{"method":"Runtime.evaluate"}"#]))
        _ = try await client.send(BrowserHostRequest(op: BrowserHostOp.reload, tab: "t4", args: ["origin": "person"]))
        #expect(await client.tabs.map(\.origin) == [.agent, .person, .agent, .person])

        fake.crash()
        #expect(await eventually { await client.status == .restarting })
        _ = try await client.send(BrowserHostRequest(op: BrowserHostOp.back, tab: "t1"))
        let replayed = fake.received.filter { $0.launch == 2 && $0.request.op == BrowserHostOp.tabCreate }.map(\.request)
        #expect(replayed.map { $0.args["id"] } == ["t1", "t2", "t3", "t4"])
        #expect(replayed.map { $0.args["origin"] } == ["agent", "person", "agent", "person"])
        await client.stop()
    }

    // 3c
    @Test func cdpMakesTheTabAgentEvenWhenRefused() async throws {
        let fake = FakeBrowserHost()
        let client = makeClient(fake)
        try await client.createTab(id: "t1", url: "https://a.example", width: 100, height: 100)
        fake.reply(for: BrowserHostOp.cdp, ok: false, code: "invalidRequest", message: "malformed cdp call")
        _ = await hostError { _ = try await client.send(BrowserHostRequest(op: BrowserHostOp.cdp, tab: "t1", args: ["m": "x"])) }
        #expect(await client.tabs.first?.origin == .agent)
        fake.reply(for: BrowserHostOp.nav, ok: false, code: "blocked", message: "local-network")
        _ = await hostError { try await client.navigate(tab: "t1", url: "http://127.0.0.1/", origin: .person) }
        #expect(await client.tabs.first?.origin == .agent) // a refused nav changes nothing
        await client.stop()
    }

    /// A scripted reply result reaches the caller (#319: `cdp` answers for `BrowserService` tests).
    @Test func aScriptedReplyResultReachesTheCaller() async throws {
        let fake = FakeBrowserHost()
        let client = makeClient(fake)
        try await client.createTab(id: "t1", url: "https://a.example", width: 100, height: 100)
        fake.reply(for: BrowserHostOp.cdp, ok: true, result: ["r": #"{"value":1}"#])
        let reply = try await client.send(BrowserHostRequest(op: BrowserHostOp.cdp, tab: "t1", args: ["m": "x"]))
        #expect(reply.ok && reply.result == ["r": #"{"value":1}"#])
        await client.stop()
    }

    // 3d
    @Test func replayRefusedByTheHostDropsThatTabAndReportsIt() async throws {
        let fake = FakeBrowserHost()
        let client = makeClient(fake)
        let events = await client.events
        let dropped = Task { () -> [BrowserHostEvent] in
            var seen: [BrowserHostEvent] = []
            for await event in events where event.event == BrowserHostEventName.tabDropped {
                seen.append(event)
                if seen.count == 2 { break }
            }
            return seen
        }
        for id in ["t1", "t2", "t3"] {
            try await client.createTab(id: id, url: "https://\(id).example", width: 100, height: 100)
        }
        fake.refuseTabCreate("t1", code: "blocked", message: "local-network")
        fake.refuseTabCreate("t3", code: "invalidRequest", message: "bad")
        fake.crash()
        #expect(await eventually { await client.status == .restarting })
        _ = try await client.send(BrowserHostRequest(op: BrowserHostOp.back, tab: "t2"))

        let replayed = fake.received.filter { $0.launch == 2 && $0.request.op == BrowserHostOp.tabCreate }.map(\.request)
        #expect(replayed.map { $0.args["id"] } == ["t1", "t2", "t3"])
        #expect(await client.tabs.map(\.id) == ["t2"])
        // The dropped tabs free their slots and ids.
        let unknown = await hostError { try await client.navigate(tab: "t1", url: "https://x.example", origin: .person) }
        #expect(unknown == .unknownTab("t1"))
        for index in 4..<(3 + BrowserHostClient.maxTabs) {
            try await client.createTab(id: "t\(index)", url: "https://x.example", width: 100, height: 100)
        }
        #expect(await client.tabs.count == BrowserHostClient.maxTabs)
        await client.stop() // ends the stream if fewer than two drops arrived
        let seen = await dropped.value
        #expect(seen == [BrowserHostEvent(event: BrowserHostEventName.tabDropped, tab: "t1",
                                          data: ["reason": "blocked", "message": "local-network"]),
                         BrowserHostEvent(event: BrowserHostEventName.tabDropped, tab: "t3",
                                          data: ["reason": "invalidRequest", "message": "bad"])])
    }

    // 3e
    @Test func blankTabIsReplayedWithTheEmptyURL() async throws {
        let fake = FakeBrowserHost()
        let client = makeClient(fake)
        try await client.createTab(id: "t1", url: "", width: 100, height: 100, origin: .agent)
        fake.emit(BrowserHostEvent(event: BrowserHostEventName.url, tab: "t1", data: ["url": "about:blank"]))
        #expect(await eventually { await client.tabs.first?.url == "about:blank" })
        fake.crash()
        #expect(await eventually { await client.status == .restarting })
        _ = try await client.send(BrowserHostRequest(op: BrowserHostOp.hello))
        let replayed = fake.received.filter { $0.launch == 2 && $0.request.op == BrowserHostOp.tabCreate }.map(\.request)
        #expect(replayed.map { $0.args["url"] } == [""])
        #expect(replayed.map { $0.args["origin"] } == ["agent"])
        await client.stop()
    }

    // 4
    @Test func secondCrashWithinHealthyUptimeFusesUntilRecover() async throws {
        let fake = FakeBrowserHost()
        let client = makeClient(fake)
        try await client.createTab(id: "t1", url: "https://a.example", width: 100, height: 100)
        fake.crash()
        #expect(await eventually { await client.status == .restarting })
        _ = try await client.send(BrowserHostRequest(op: BrowserHostOp.reload, tab: "t1"))
        #expect(fake.launchCount == 2)
        fake.crash()
        #expect(await eventually { await client.status == .fused })
        let fused = await hostError { _ = try await client.send(BrowserHostRequest(op: BrowserHostOp.reload, tab: "t1")) }
        #expect(fused == .fused)
        #expect(fake.launchCount == 2)

        await client.recover()
        #expect(await client.status == .stopped)
        _ = try await client.send(BrowserHostRequest(op: BrowserHostOp.reload, tab: "t1"))
        #expect(fake.launchCount == 3)
        #expect(await client.status == .running)
        await client.stop()
    }

    /// Each crash publishes a synthesized `host.lost{status}` (no tab): what the dead host reported is stale even when no
    /// `ready` follows (fused).
    @Test func eachCrashPublishesHostLost() async throws {
        let fake = FakeBrowserHost()
        let client = makeClient(fake)
        let events = await client.events
        let lost = Task { () -> [BrowserHostEvent] in
            var seen: [BrowserHostEvent] = []
            for await event in events where event.event == BrowserHostEventName.hostLost {
                seen.append(event)
                if seen.count == 2 { break }
            }
            return seen
        }
        try await client.createTab(id: "t1", url: "https://a.example", width: 100, height: 100)
        fake.crash()
        #expect(await eventually { await client.status == .restarting })
        _ = try await client.send(BrowserHostRequest(op: BrowserHostOp.reload, tab: "t1"))
        fake.crash()
        #expect(await eventually { await client.status == .fused })
        #expect(await lost.value == [BrowserHostEvent(event: BrowserHostEventName.hostLost, data: ["status": "restarting"]),
                                     BrowserHostEvent(event: BrowserHostEventName.hostLost, data: ["status": "fused"])])
        await client.stop()
    }

    // 5
    @Test func crashAfterHealthyUptimeResetsTheBudget() async throws {
        let fake = FakeBrowserHost()
        let healthyUptime: Duration = .milliseconds(40)
        let client = makeClient(fake, healthyUptime: healthyUptime)
        try await client.createTab(id: "t1", url: "https://a.example", width: 100, height: 100)
        fake.crash()
        #expect(await eventually { await client.status == .restarting })
        _ = try await client.send(BrowserHostRequest(op: BrowserHostOp.reload, tab: "t1"))
        try await Task.sleep(for: healthyUptime * 2)
        fake.crash()
        #expect(await eventually { await client.status != .running })
        #expect(await client.status == .restarting)
        _ = try await client.send(BrowserHostRequest(op: BrowserHostOp.reload, tab: "t1"))
        #expect(fake.launchCount == 3)
        await client.stop()
    }

    // 6
    @Test func launchFailureCountsAsCrashAndSecondFuses() async throws {
        let fake = FakeBrowserHost()
        fake.failNextLaunch(2)
        let client = makeClient(fake)
        let first = await hostError { try await client.createTab(id: "t1", url: "https://a.example", width: 1, height: 1) }
        #expect(first == .unavailable("launch failed"))
        #expect(await client.status == .restarting)
        let second = await hostError { try await client.createTab(id: "t1", url: "https://a.example", width: 1, height: 1) }
        #expect(second == .unavailable("launch failed"))
        #expect(await client.status == .fused)
        let third = await hostError { try await client.createTab(id: "t1", url: "https://a.example", width: 1, height: 1) }
        #expect(third == .fused)
        #expect(await client.tabs.isEmpty)
        await client.stop()
    }

    /// #1260: a host refusing the daemon's code signature isn't a crash: no relaunch budget spent, no `host.lost`, never
    /// fused, one launch per request (the cause is this daemon's own signature, so a relaunch can't help).
    @Test func aHostRefusingOurSignatureIsNotACrash() async throws {
        let fake = FakeBrowserHost()
        fake.failNextLaunch(3, with: BrowserHostError.peerRefused)
        let client = makeClient(fake)
        let events = await client.events
        for _ in 0 ..< 3 {
            let refused = await hostError { try await client.createTab(id: "t1", url: "https://a.example", width: 1, height: 1) }
            #expect(refused == .peerRefused)
            #expect(await client.status == .stopped)
        }
        #expect(fake.launchAttempts == 3, "one launch per request, none retried")
        // The refusals spent nothing: a later real crash still gets its relaunch, and only a second one fuses.
        try await client.createTab(id: "t1", url: "https://a.example", width: 1, height: 1)
        fake.crash()
        #expect(await eventually { await client.status == .restarting })
        await client.stop()
        var seen: [BrowserHostEvent] = []
        for await event in events { seen.append(event) }
        #expect(seen.filter { $0.event == BrowserHostEventName.hostLost }
            == [BrowserHostEvent(event: BrowserHostEventName.hostLost, data: ["status": "restarting"])])
    }

    // #453: the host's own quit path (cookie flush <= 2 s, CefShutdown, its 5 s hard exit from quit start) must finish
    // before the daemon SIGKILLs it: a kill mid-CefShutdown drops the browser's pending Preferences/History writes.
    @Test func defaultKillAfterOutlastsTheHostsOwnShutdownLimit() async throws {
        let fake = FakeBrowserHost()
        let client = BrowserHostClient(launcher: fake, bundledBuild: nil)
        _ = try await client.send(BrowserHostRequest(op: BrowserHostOp.reload))
        await client.stop()
        #expect(fake.terminations == [FakeBrowserHost.Termination(launch: 1, killAfter: .seconds(6))])
        #expect(BrowserHostClient.defaultKillAfter > .seconds(5))  // host main.mm kShutdownLimit
    }

    // 7
    @Test func staleHostIsReplacedOnlyWhileNoTabsAreLive() async throws {
        let fake = FakeBrowserHost()
        fake.setBuild("old")
        let killAfter: Duration = .milliseconds(25)
        let client = makeClient(fake, bundledBuild: "new", killAfter: killAfter)

        _ = try await client.send(BrowserHostRequest(op: BrowserHostOp.reload))
        #expect(fake.launchCount == 2)
        #expect(fake.terminations == [FakeBrowserHost.Termination(launch: 1, killAfter: killAfter)])
        #expect(fake.requests(op: BrowserHostOp.reload).count == 1)
        #expect(fake.received.last?.launch == 2)
        #expect(await client.isStale)

        // A live tab on a host with a new stale build (crash relaunch): kept, still reported stale.
        fake.setBuild("older")
        try await client.createTab(id: "t1", url: "https://a.example", width: 1, height: 1)
        fake.crash()
        #expect(await eventually { await client.status == .restarting })
        _ = try await client.send(BrowserHostRequest(op: BrowserHostOp.reload, tab: "t1"))
        #expect(fake.launchCount == 3)
        #expect(fake.terminateOrder == [1])
        #expect(await client.isStale)

        // Tabs gone: that build was never replaced, so it is.
        try await client.destroyTab(id: "t1")
        #expect(fake.launchCount == 3)
        _ = try await client.send(BrowserHostRequest(op: BrowserHostOp.reload))
        #expect(fake.launchCount == 4)
        #expect(fake.terminateOrder == [1, 3])
        await client.stop()
    }

    @Test func nilBundledBuildIsNeverStale() async throws {
        let fake = FakeBrowserHost()
        fake.setBuild("whatever")
        let client = makeClient(fake, bundledBuild: nil)
        _ = try await client.send(BrowserHostRequest(op: BrowserHostOp.reload))
        #expect(await !client.isStale)
        #expect(fake.launchCount == 1)
        await client.stop()
    }

    // 8
    @Test func idleHostIsTerminatedAfterTheLastTabCloses() async throws {
        let fake = FakeBrowserHost()
        let clock = ManualClock()
        let client = makeClient(fake, idleTimeout: .seconds(40), clock: clock)
        try await client.createTab(id: "t1", url: "https://a.example", width: 1, height: 1)
        try await client.destroyTab(id: "t1")
        await clock.waitForSleepers(1)
        clock.advance(by: .seconds(40))
        #expect(await eventually { await client.status == .stopped })
        #expect(fake.terminateOrder == [1])

        // Idle teardown is not a crash: the next tab relaunches normally.
        try await client.createTab(id: "t2", url: "https://a.example", width: 1, height: 1)
        #expect(fake.launchCount == 2)
        #expect(await client.status == .running)
        await client.stop()
    }

    // 9
    @Test func errorRepliesMapToBlockedAndHost() async throws {
        let fake = FakeBrowserHost()
        let client = makeClient(fake)
        try await client.createTab(id: "t1", url: "https://a.example", width: 1, height: 1)
        fake.reply(for: BrowserHostOp.nav, ok: false, code: "blocked", message: "loopback blocked")
        let blocked = await hostError { try await client.navigate(tab: "t1", url: "http://127.0.0.1", origin: .agent) }
        #expect(blocked == .blocked("loopback blocked"))
        #expect(await client.tabs.first?.url == "https://a.example")

        fake.reply(for: BrowserHostOp.zoom, ok: false, code: "unknownOp", message: "no zoom")
        let other = await hostError { _ = try await client.send(BrowserHostRequest(op: BrowserHostOp.zoom, tab: "t1")) }
        #expect(other == .host(code: "unknownOp", message: "no zoom"))
        #expect(fake.launchCount == 1)
        await client.stop()
    }

    // 10
    @Test func requestTimeoutKeepsTheHost() async throws {
        let fake = FakeBrowserHost()
        let client = makeClient(fake, requestTimeout: .milliseconds(500))
        try await client.createTab(id: "t1", url: "https://a.example", width: 1, height: 1)
        fake.hang(BrowserHostOp.reload)
        let failure = await hostError { _ = try await client.send(BrowserHostRequest(op: BrowserHostOp.reload, tab: "t1")) }
        #expect(failure == .unavailable("timed out"))
        #expect(await client.status == .running)
        _ = try await client.send(BrowserHostRequest(op: BrowserHostOp.back, tab: "t1"))
        #expect(fake.launchCount == 1)
        #expect(fake.terminations.isEmpty)
        await client.stop()
    }

    @Test func hostThatNeverSaysReadyTimesOutAsACrash() async throws {
        let fake = FakeBrowserHost()
        fake.setNeverReady(true)
        let client = makeClient(fake, requestTimeout: .milliseconds(60))
        let failure = await hostError { try await client.createTab(id: "t1", url: "https://a.example", width: 1, height: 1) }
        #expect(failure == .unavailable("timed out"))
        #expect(fake.terminateOrder == [1])
        #expect(fake.requests.isEmpty)
        #expect(await client.status == .restarting)
        await client.stop()
    }

    // 11
    @Test func sendFromCancelledTaskLaunchesNothing() async throws {
        let fake = FakeBrowserHost()
        let client = makeClient(fake)
        let task = Task { () -> (any Error)? in
            withUnsafeCurrentTask { $0?.cancel() }
            return await error { _ = try await client.send(BrowserHostRequest(op: BrowserHostOp.reload)) }
        }
        let failure = await task.value
        #expect(failure is CancellationError)
        #expect(fake.launchCount == 0)
        await client.stop()
    }

    // 12
    @Test func stopIsFinalAndIdempotent() async throws {
        let fake = FakeBrowserHost()
        let client = makeClient(fake)
        try await client.createTab(id: "t1", url: "https://a.example", width: 1, height: 1)
        fake.hang(BrowserHostOp.reload)
        let inFlight = Task { try await client.send(BrowserHostRequest(op: BrowserHostOp.reload, tab: "t1")) }
        #expect(await eventually { fake.requests(op: BrowserHostOp.reload).count == 1 })
        await client.stop()
        #expect(await hostError { _ = try await inFlight.value } == .unavailable("stopped"))
        #expect(fake.terminateOrder == [1])
        await client.stop()
        #expect(fake.terminateOrder == [1])
        #expect(await client.status == .stopped)
        let later = await hostError { try await client.createTab(id: "t2", url: "https://a.example", width: 1, height: 1) }
        #expect(later == .unavailable("stopped"))
        #expect(fake.launchCount == 1)
    }

    /// The delay is far past any load (a 300 ms one ran out before the send started, #669), so the send is still waiting
    /// when `stop` comes, and `stop` ends the wait at once.
    @Test func sendWaitingOutRestartNeverRelaunchesAfterStop() async throws {
        let fake = FakeBrowserHost()
        let client = makeClient(fake, restartDelay: .seconds(600))
        try await client.createTab(id: "t1", url: "https://a.example", width: 1, height: 1)
        fake.crash()
        #expect(await eventually { await client.status == .restarting })
        let waiting = Task { try await client.send(BrowserHostRequest(op: BrowserHostOp.reload, tab: "t1")) }
        #expect(await eventually { await client.restartWaiterCount == 1 })
        await client.stop()
        let stopped = await untilCancelled(Task { await hostError { _ = try await waiting.value } })
        #expect(stopped == .some(.unavailable("stopped")))
        #expect(fake.launchCount == 1)
    }

    /// A caller cancelled while it waits out the restart delay stops waiting at once; nothing launches for it.
    @Test func aCallerCancelledWaitingOutRestartStopsWaiting() async throws {
        let fake = FakeBrowserHost()
        let client = makeClient(fake, restartDelay: .seconds(600))
        try await client.createTab(id: "t1", url: "https://a.example", width: 1, height: 1)
        fake.crash()
        #expect(await eventually { await client.status == .restarting })
        let waiting = Task { try await client.send(BrowserHostRequest(op: BrowserHostOp.reload, tab: "t1")) }
        #expect(await eventually { await client.restartWaiterCount == 1 })
        waiting.cancel()
        let outcome = await untilCancelled(Task { await waiting.result })
        #expect(outcome.map { (try? $0.get()) == nil } == true, "the cancelled send threw")
        #expect(await client.restartWaiterCount == 0)
        #expect(fake.launchCount == 1)
        await client.stop()
    }

    // 13
    @Test func repliesFromAnOlderGenerationAreIgnored() async throws {
        let fake = FakeBrowserHost()
        fake.setBuild("old")
        fake.setZombieOnTerminate(true)
        let client = makeClient(fake, bundledBuild: "new", requestTimeout: .seconds(1))
        _ = try await client.send(BrowserHostRequest(op: BrowserHostOp.back))
        #expect(fake.launchCount == 2)

        fake.hang(BrowserHostOp.reload)
        let inFlight = Task { try await client.send(BrowserHostRequest(op: BrowserHostOp.reload)) }
        #expect(await eventually { fake.requests(op: BrowserHostOp.reload).count == 1 })
        let id = try #require(fake.requests(op: BrowserHostOp.reload).first?.id)
        // Launch 1 was terminated but its stream is still open: its line for the same id must not answer launch 2's request.
        fake.sendReply(BrowserHostReply(id: id, ok: false, code: "stale", message: "old host"), launch: 1)
        #expect(await hostError { _ = try await inFlight.value } == .unavailable("timed out"))
        await client.stop()
    }

    // 14
    @Test func undecodableLineIsSkipped() async throws {
        let fake = FakeBrowserHost()
        let client = makeClient(fake)
        try await client.createTab(id: "t1", url: "https://a.example", width: 1, height: 1)
        fake.hang(BrowserHostOp.reload)
        let inFlight = Task { try await client.send(BrowserHostRequest(op: BrowserHostOp.reload, tab: "t1")) }
        #expect(await eventually { fake.requests(op: BrowserHostOp.reload).count == 1 })
        let id = try #require(fake.requests(op: BrowserHostOp.reload).first?.id)
        fake.emitRaw(Data("garbage{".utf8))
        fake.sendReply(BrowserHostReply(id: id, ok: true, result: ["k": "v"]))
        let reply = try await inFlight.value
        #expect(reply.result == ["k": "v"])
        #expect(await client.status == .running)
        await client.stop()
    }

    // Review fixes

    @Test func healthyUptimeBeforeIdleTeardownResetsTheBudget() async throws {
        let fake = FakeBrowserHost()
        let healthyUptime: Duration = .milliseconds(40)
        let clock = ManualClock()
        let client = makeClient(fake, healthyUptime: healthyUptime, idleTimeout: .seconds(20), clock: clock)
        try await client.createTab(id: "t1", url: "https://a.example", width: 1, height: 1)
        fake.crash()
        #expect(await eventually { await client.status == .restarting })
        // The restart delay and the uptime are on the manual clock too.
        let relaunching = Task { try await client.send(BrowserHostRequest(op: BrowserHostOp.reload, tab: "t1")) }
        await clock.waitForSleepers(1)
        clock.advance(by: .milliseconds(20))
        _ = try await untilCancelled(relaunching)
        #expect(fake.launchCount == 2)
        clock.advance(by: healthyUptime)
        try await client.destroyTab(id: "t1")
        await clock.waitForSleepers(1)
        clock.advance(by: .seconds(20))
        #expect(await eventually { await client.status == .stopped })

        try await client.createTab(id: "t2", url: "https://a.example", width: 1, height: 1)
        #expect(fake.launchCount == 3)
        fake.crash()
        #expect(await eventually { await client.status != .running })
        #expect(await client.status == .restarting)
        await client.stop()
    }

    @Test func destroyTabDuringReplayLeavesNoLiveTab() async throws {
        let fake = FakeBrowserHost()
        let client = makeClient(fake)
        try await client.createTab(id: "t0", url: "https://a.example", width: 1, height: 1)
        try await client.createTab(id: "t1", url: "https://b.example", width: 1, height: 1)
        fake.crash()
        #expect(await eventually { await client.status == .restarting })
        fake.hang(BrowserHostOp.tabCreate)
        fake.hang(BrowserHostOp.tabDestroy)
        let sender = Task { try await client.send(BrowserHostRequest(op: BrowserHostOp.back, tab: "t0")) }
        #expect(await eventually { fake.received.contains { $0.launch == 2 && $0.request.op == BrowserHostOp.tabCreate } })
        let destroyer = Task { try await client.destroyTab(id: "t1") }
        #expect(await eventually { await client.tabs.map(\.id) == ["t0"] })
        // Replay of t0 answers; anything still in flight for t1 answers too.
        fake.unhang(BrowserHostOp.tabCreate)
        fake.unhang(BrowserHostOp.tabDestroy)
        let replayed = try #require(fake.received.first { $0.launch == 2 && $0.request.op == BrowserHostOp.tabCreate })
        fake.sendReply(BrowserHostReply(id: replayed.request.id, ok: true), launch: 2)
        for hung in fake.received where hung.launch == 2 && hung.request.op == BrowserHostOp.tabDestroy {
            fake.sendReply(BrowserHostReply(id: hung.request.id, ok: true), launch: 2)
        }
        _ = try await sender.value
        _ = try? await destroyer.value
        let forT1 = fake.received.filter { $0.launch == 2 }.map(\.request).compactMap { request -> String? in
            if request.op == BrowserHostOp.tabCreate, request.args["id"] == "t1" { return "create" }
            if request.op == BrowserHostOp.tabDestroy, request.tab == "t1" { return "destroy" }
            return nil
        }
        #expect(forT1.isEmpty || forT1 == ["create", "destroy"])
        await client.stop()
    }

    @Test func tabLessLaunchArmsIdleTeardown() async throws {
        let fake = FakeBrowserHost()
        let clock = ManualClock()
        let client = makeClient(fake, idleTimeout: .seconds(40), clock: clock)
        _ = try await client.send(BrowserHostRequest(op: BrowserHostOp.reload))
        await clock.waitForSleepers(1)
        #expect(await client.status == .running)
        #expect(fake.terminations.isEmpty)
        clock.advance(by: .seconds(40))
        #expect(await eventually { await client.status == .stopped })
        #expect(fake.terminateOrder == [1])
        await client.stop()
    }

    @Test func idleTeardownWaitsForPendingRequests() async throws {
        let fake = FakeBrowserHost()
        let idleTimeout: Duration = .seconds(40)
        let clock = ManualClock()
        let client = makeClient(fake, idleTimeout: idleTimeout, clock: clock)
        fake.hang(BrowserHostOp.reload)
        let inFlight = Task { try await client.send(BrowserHostRequest(op: BrowserHostOp.reload)) }
        #expect(await eventually { fake.requests(op: BrowserHostOp.reload).count == 1 })
        await clock.waitForSleepers(1)
        // The timer fires while the request is pending: it re-arms instead of retiring the host.
        clock.advance(by: idleTimeout)
        await clock.waitForSleepers(1)
        #expect(clock.sleeperCount == 1)
        #expect(await client.idleArmed)
        #expect(fake.terminations.isEmpty)
        #expect(await client.status == .running)
        let id = try #require(fake.requests(op: BrowserHostOp.reload).first?.id)
        fake.sendReply(BrowserHostReply(id: id, ok: true))
        _ = try await inFlight.value
        clock.advance(by: idleTimeout)
        #expect(await eventually { await client.status == .stopped })
        #expect(fake.terminateOrder == [1])
        await client.stop()
    }

    @Test func createTabWhileIdleTimerIsArmedCancelsIt() async throws {
        let fake = FakeBrowserHost()
        let clock = ManualClock()
        let client = makeClient(fake, idleTimeout: .seconds(40), clock: clock)
        try await client.createTab(id: "t1", url: "https://a.example", width: 1, height: 1)
        try await client.destroyTab(id: "t1")
        await clock.waitForSleepers(1)
        #expect(await client.idleArmed)
        try await client.createTab(id: "t2", url: "https://a.example", width: 1, height: 1)
        #expect(!(await client.idleArmed))
        clock.advance(by: .seconds(80))
        #expect(await client.status == .running)
        #expect(fake.terminations.isEmpty)
        #expect(fake.launchCount == 1)
        await client.stop()
    }

    @Test func stopWithIdleTimerArmedLeavesNoSleeper() async throws {
        let fake = FakeBrowserHost()
        let clock = ManualClock()
        let client = makeClient(fake, idleTimeout: .seconds(40), clock: clock)
        _ = try await client.send(BrowserHostRequest(op: BrowserHostOp.reload))
        await clock.waitForSleepers(1)
        await client.stop()
        #expect(!(await client.idleArmed))
        #expect(await eventually { clock.sleeperCount == 0 })
        let terminated = fake.terminations.count
        clock.advance(by: .seconds(80))
        #expect(await client.status == .stopped)
        #expect(fake.terminations.count == terminated)
    }

    @Test func permanentlyStaleHostIsReplacedOnce() async throws {
        let fake = FakeBrowserHost()
        fake.setBuild("old")
        let client = makeClient(fake, bundledBuild: "new")
        _ = try await client.send(BrowserHostRequest(op: BrowserHostOp.reload))
        #expect(fake.launchCount == 2)
        // The replacement reports the same stale build: kept from now on, still reported stale.
        _ = try await client.send(BrowserHostRequest(op: BrowserHostOp.reload))
        try await client.createTab(id: "t1", url: "https://a.example", width: 1, height: 1)
        try await client.destroyTab(id: "t1")
        _ = try await client.send(BrowserHostRequest(op: BrowserHostOp.reload))
        #expect(fake.launchCount == 2)
        #expect(fake.terminateOrder == [1])
        #expect(await client.isStale)
        await client.stop()
    }

    @Test func cancelledCallerStopsWaitingForTheSharedLaunch() async throws {
        let fake = FakeBrowserHost()
        fake.setNeverReady(true)
        let client = makeClient(fake, requestTimeout: .seconds(20))
        let cancelled = Task { try await client.send(BrowserHostRequest(op: BrowserHostOp.reload)) }
        #expect(await eventually { fake.launchCount == 1 })
        let other = Task { try await client.send(BrowserHostRequest(op: BrowserHostOp.back)) }
        cancelled.cancel()
        #expect(await error { _ = try await cancelled.value } is CancellationError)

        // The shared launch continues for the other caller. It never readies before this, so a cancelled caller that
        // kept waiting could only have returned once the launch failed: then `other` fails or relaunches below (no
        // wall-clock bound, #359).
        fake.emit(BrowserHostEvent(event: BrowserHostEventName.ready, data: ["version": "1", "build": "build-1"]))
        _ = try await other.value
        #expect(fake.launchCount == 1)
        #expect(fake.requests.map(\.op) == [BrowserHostOp.back])
        await client.stop()
    }

    @Test func stuckWriteFailsTheRequestAndTerminatesTheHost() async throws {
        let fake = FakeBrowserHost()
        let client = makeClient(fake, writeTimeout: .milliseconds(100))
        try await client.createTab(id: "t1", url: "https://a.example", width: 1, height: 1)
        fake.stallWrites(BrowserHostOp.reload)
        let failure = await hostError { _ = try await client.send(BrowserHostRequest(op: BrowserHostOp.reload, tab: "t1")) }
        #expect(failure == .unavailable("write failed"))
        // "write failed" names the write watchdog as the cause (a request timeout reads otherwise): no wall-clock bound (#461).
        #expect(await eventually { fake.terminateOrder == [1] })
        #expect(await client.status == .restarting)
        // Crash path: the next request relaunches and replays.
        _ = try await client.send(BrowserHostRequest(op: BrowserHostOp.back, tab: "t1"))
        #expect(fake.launchCount == 2)
        await client.stop()
    }

    /// #1672: the timeout is settled before the write is cancelled, so what the cancelled write causes (its own failure,
    /// or the connection's end: a half-sent line shuts the socket) can't come first and leave the stuck host running.
    @Test(arguments: [false, true])
    func timedOutWriteTerminatesTheHostBeforeItsCancelledWriteCanReport(cancelEndsConnection: Bool) async throws {
        let fake = FakeBrowserHost()
        let client = makeClient(fake, requestTimeout: .seconds(60), writeTimeout: .milliseconds(100))
        try await client.createTab(id: "t1", url: "https://a.example", width: 1, height: 1)
        fake.stallWrites(BrowserHostOp.reload)
        let requestFailed = DispatchSemaphore(value: 0)
        let failedBeforeCancelReturned = Mutex<Bool?>(nil)
        fake.onStalledWriteCancelled { connection in
            if cancelEndsConnection { connection.finish() }
            // Holds the canceller until the request has failed; the limit only ends a run where it never does.
            let failed = requestFailed.wait(timeout: .now() + 40) == .success
            failedBeforeCancelReturned.withLock { $0 = failed }
        }
        // High priority: on a busy pool the failure must not queue behind other tests while a thread is held for it.
        let failure = await Task(priority: .high) {
            let failure = await hostError { _ = try await client.send(BrowserHostRequest(op: BrowserHostOp.reload, tab: "t1")) }
            requestFailed.signal()
            return failure
        }.value
        #expect(failure == .unavailable("write failed"))
        #expect(await eventually { failedBeforeCancelReturned.withLock { $0 } != nil })
        #expect(failedBeforeCancelReturned.withLock { $0 } == true)
        #expect(await eventually { fake.terminateOrder == [1] })
        #expect(await client.status == .restarting, "one crash, not two")
        await client.stop()
        #expect(fake.terminateOrder == [1])
    }

    // 15
    @Test func destroyUnknownTabIsRefusedWithoutIO() async throws {
        let fake = FakeBrowserHost()
        let client = makeClient(fake)
        #expect(await hostError { try await client.destroyTab(id: "nope") } == .unknownTab("nope"))
        #expect(fake.launchCount == 0)
        await client.stop()
    }

    // MARK: Bundled build provider

    @Test func bundleUpdatedUnderARunningHostMakesItStaleAndReplacesItOnlyWithNoLiveTab() async throws {
        let fake = FakeBrowserHost()
        let bundle = BundleOnDisk("b1")
        fake.setBuild("b1")
        let client = makeClient(fake, bundle: bundle)
        try await client.createTab(id: "t1", url: "https://a.example", width: 1, height: 1)
        #expect(await !client.isStale)

        bundle.update("b2") // rebuilt/updated bundle, the host keeps running
        fake.setBuild("b2")
        #expect(await client.isStale)
        _ = try await client.send(BrowserHostRequest(op: BrowserHostOp.reload, tab: "t1"))
        #expect(fake.launchCount == 1, "a tab is live: kept")

        try await client.destroyTab(id: "t1")
        _ = try await client.send(BrowserHostRequest(op: BrowserHostOp.reload))
        #expect(fake.launchCount == 2)
        #expect(fake.terminateOrder == [1])
        #expect(await !client.isStale, "the replacement runs the provider's current build")
        _ = try await client.send(BrowserHostRequest(op: BrowserHostOp.reload))
        #expect(fake.launchCount == 2, "no self-replacement")
        await client.stop()
    }

    @Test func relaunchAfterABundleUpdateKeepsTheNewHost() async throws {
        let fake = FakeBrowserHost()
        let bundle = BundleOnDisk("b1")
        fake.setBuild("b1")
        let client = makeClient(fake, bundle: bundle)
        _ = try await client.send(BrowserHostRequest(op: BrowserHostOp.reload))
        bundle.update("b2")
        fake.setBuild("b2")
        fake.crash()
        #expect(await eventually { await client.status == .restarting })
        for _ in 0..<3 { _ = try await client.send(BrowserHostRequest(op: BrowserHostOp.reload)) }
        #expect(fake.launchCount == 2)
        #expect(fake.terminateOrder.isEmpty, "the relaunched host reports the bundle's build: never replaced by itself")
        #expect(await !client.isStale)
        await client.stop()
    }

    // MARK: Replay failures that are not refusals

    @Test func replayTimeoutIsACrashAndKeepsEveryTab() async throws {
        let fake = FakeBrowserHost()
        let client = makeClient(fake, healthyUptime: .zero, requestTimeout: .milliseconds(300))
        try await client.createTab(id: "t1", url: "https://a.example", width: 1, height: 1)
        try await client.createTab(id: "t2", url: "https://b.example", width: 1, height: 1)
        fake.hang(BrowserHostOp.tabCreate)
        fake.crash()
        #expect(await eventually { await client.status == .restarting })

        let failure = await hostError { _ = try await client.send(BrowserHostRequest(op: BrowserHostOp.back, tab: "t1")) }
        #expect(failure == .unavailable("timed out"))
        #expect(fake.launchCount == 2)
        #expect(await eventually { fake.terminateOrder == [2] }, "the host that failed replay is terminated")
        #expect(await client.status == .restarting)
        #expect(await client.tabs.map(\.id) == ["t1", "t2"])

        fake.unhang(BrowserHostOp.tabCreate)
        _ = try await client.send(BrowserHostRequest(op: BrowserHostOp.back, tab: "t1"))
        #expect(fake.launchCount == 3)
        let third = fake.received.filter { $0.launch == 3 }.map(\.request)
        #expect(third.map(\.op) == [BrowserHostOp.tabCreate, BrowserHostOp.tabCreate, BrowserHostOp.back])
        #expect(await client.status == .running)
        await client.stop()
    }

    @Test(arguments: ["busy", "shuttingDown", "unknownOp", ""])
    func replayAnsweredWithATransientCodeIsACrashNotADrop(code: String) async throws {
        let fake = FakeBrowserHost()
        let client = makeClient(fake, healthyUptime: .zero)
        let events = await client.events
        let dropped = Task { () -> Int in
            var count = 0
            for await event in events where event.event == BrowserHostEventName.tabDropped { count += 1 }
            return count
        }
        try await client.createTab(id: "t1", url: "https://a.example", width: 1, height: 1)
        try await client.createTab(id: "t2", url: "https://b.example", width: 1, height: 1)
        fake.refuseTabCreate("t1", code: code, message: "later")
        fake.crash()
        #expect(await eventually { await client.status == .restarting })

        let failure = await hostError { _ = try await client.send(BrowserHostRequest(op: BrowserHostOp.back, tab: "t2")) }
        #expect(failure == .host(code: code, message: "later"))
        #expect(await eventually { fake.terminateOrder == [2] })
        #expect(await client.status == .restarting)
        #expect(await client.tabs.map(\.id) == ["t1", "t2"])
        #expect(fake.requests(op: BrowserHostOp.back).isEmpty)

        fake.allowTabCreate("t1")
        _ = try await client.send(BrowserHostRequest(op: BrowserHostOp.back, tab: "t2"))
        #expect(fake.launchCount == 3)
        #expect(await client.tabs.map(\.id) == ["t1", "t2"])
        await client.stop()
        #expect(await dropped.value == 0)
    }

    // MARK: Viewer (#344)

    @Test func theViewerStateGoesToTheRunningHostAndIsReplayedAfterACrash() async throws {
        let fake = FakeBrowserHost()
        let client = makeClient(fake)
        try await client.createTab(id: "t1", url: "https://a.example", width: 800, height: 600)
        try await client.createTab(id: "t2", url: "https://b.example", width: 400, height: 300)
        try await client.setViewer(tab: "t1", attached: true)
        #expect(fake.requests(op: BrowserHostOp.viewer).map(\.args) == [["attached": "true"]])
        #expect(await client.tabs.first { $0.id == "t1" }?.viewer == true)
        fake.crash()
        #expect(await eventually { await client.status == .restarting })
        _ = try await client.send(BrowserHostRequest(op: BrowserHostOp.reload, tab: "t2"))
        let second = fake.received.filter { $0.launch == 2 }.map(\.request)
        #expect(second.map(\.op) == [BrowserHostOp.tabCreate, BrowserHostOp.viewer, BrowserHostOp.tabCreate, BrowserHostOp.reload])
        #expect(second[1].tab == "t1" && second[1].args == ["attached": "true"])
        try await client.setViewer(tab: "t1", attached: false)
        #expect(fake.requests(op: BrowserHostOp.viewer).last?.args == ["attached": "false"])
        await client.stop()
    }

    @Test func aViewerChangeWithoutARunningHostIsOnlyRecorded() async throws {
        let fake = FakeBrowserHost()
        let client = makeClient(fake)
        await #expect(throws: BrowserHostError.unknownTab("nope")) { try await client.setViewer(tab: "nope", attached: true) }
        #expect(fake.launchCount == 0)
        try await client.createTab(id: "t1", url: "https://a.example", width: 800, height: 600)
        fake.crash()
        #expect(await eventually { await client.status == .restarting })
        try await client.setViewer(tab: "t1", attached: true)
        #expect(fake.launchCount == 1, "recorded, no launch for it")
        _ = try await client.send(BrowserHostRequest(op: BrowserHostOp.reload, tab: "t1"))
        #expect(fake.received.filter { $0.launch == 2 }.map(\.request.op) == [BrowserHostOp.tabCreate, BrowserHostOp.viewer, BrowserHostOp.reload])
        await client.stop()
    }

    /// An attach while a relaunch replays: the replay tells the new host (state recorded when it reaches the tab) and the
    /// waiting `setViewer` sends nothing more (one `viewer`, not two).
    @Test func anAttachDuringAReplayIsSentOnce() async throws {
        let fake = FakeBrowserHost()
        let client = makeClient(fake)
        try await client.createTab(id: "t1", url: "https://a.example", width: 800, height: 600)
        fake.crash()
        #expect(await eventually { await client.status == .restarting })
        fake.hang(BrowserHostOp.tabCreate)
        let reload = Task { try await client.send(BrowserHostRequest(op: BrowserHostOp.reload, tab: "t1")) }
        #expect(await eventually { fake.received.contains { $0.launch == 2 && $0.request.op == BrowserHostOp.tabCreate } }, "replay parked")
        let attach = Task { try await client.setViewer(tab: "t1", attached: true) }
        #expect(await eventually { await client.tabs.first?.viewer == true }, "recorded before the replay goes on")
        fake.unhang(BrowserHostOp.tabCreate)
        let create = try #require(fake.received.first { $0.launch == 2 && $0.request.op == BrowserHostOp.tabCreate })
        fake.sendReply(BrowserHostReply(id: create.request.id, ok: true), launch: 2)
        _ = try await reload.value
        try await attach.value
        #expect(fake.received.filter { $0.launch == 2 }.map(\.request.op) == [BrowserHostOp.tabCreate, BrowserHostOp.viewer, BrowserHostOp.reload])
        try await client.setViewer(tab: "t1", attached: true)
        #expect(fake.requests(op: BrowserHostOp.viewer).count == 1, "the host already knows")
        await client.stop()
    }

    /// A replayed `viewer` the new host refused isn't recorded as told: the next `setViewer(true)` sends it again.
    @Test func aFailedReplayViewerSendIsSentByTheNextAttach() async throws {
        let fake = FakeBrowserHost()
        let client = makeClient(fake)
        try await client.createTab(id: "t1", url: "https://a.example", width: 800, height: 600)
        try await client.setViewer(tab: "t1", attached: true)
        fake.crash()
        #expect(await eventually { await client.status == .restarting })
        fake.reply(for: BrowserHostOp.viewer, ok: false, code: "busy")
        _ = try await client.send(BrowserHostRequest(op: BrowserHostOp.reload, tab: "t1"))
        #expect(fake.received.filter { $0.launch == 2 }.map(\.request.op) == [BrowserHostOp.tabCreate, BrowserHostOp.viewer, BrowserHostOp.reload])
        fake.reply(for: BrowserHostOp.viewer, ok: true)
        try await client.setViewer(tab: "t1", attached: true)
        let viewers = fake.received.filter { $0.launch == 2 && $0.request.op == BrowserHostOp.viewer }
        #expect(viewers.count == 2 && viewers.last?.request.args == ["attached": "true"])
        await client.stop()
    }

    /// `sendToRunningHost` (#344 refusals, answers): only to the running host of that launch that created the tab; never
    /// launches, never waits for a launch, spends no restart budget.
    @Test func aSendToTheRunningHostNeverLaunches() async throws {
        let fake = FakeBrowserHost()
        let client = makeClient(fake)
        let answer = BrowserHostRequest.answer(tab: "t1", id: 3, .allow(false))
        #expect(try await client.sendToRunningHost(answer, launch: 0) == nil)
        #expect(fake.launchCount == 0)
        try await client.createTab(id: "t1", url: "https://a.example", width: 800, height: 600)
        #expect(await client.launchCount == 1)
        #expect(try await client.sendToRunningHost(answer, launch: 1) != nil)
        #expect(try await client.sendToRunningHost(BrowserHostRequest.answer(tab: "t2", id: 3, .allow(false)), launch: 1) == nil, "no such host tab")
        #expect(fake.requests(op: BrowserHostOp.answer).count == 1)
        // #416: an inspector surface goes when its owner tab is live, never for another tab's or a malformed id.
        #expect(try await client.sendToRunningHost(.viewer(tab: "t1#inspector", attached: true), launch: 1) != nil)
        #expect(try await client.sendToRunningHost(.viewer(tab: "t2#inspector", attached: true), launch: 1) == nil)
        #expect(try await client.sendToRunningHost(.viewer(tab: "#inspector", attached: true), launch: 1) == nil)
        #expect(fake.requests(op: BrowserHostOp.viewer).map(\.tab) == ["t1#inspector"])
        fake.crash()
        #expect(await eventually { await client.status == .restarting })
        #expect(try await client.sendToRunningHost(answer, launch: 1) == nil)
        #expect(fake.launchCount == 1, "crashed host not relaunched for it")
        #expect(await client.status == .restarting)
        _ = try await client.send(BrowserHostRequest(op: BrowserHostOp.reload, tab: "t1"))
        #expect(try await client.sendToRunningHost(answer, launch: 1) == nil, "the old host's id means nothing to the new one")
        #expect(fake.requests(op: BrowserHostOp.answer).count == 1)
        #expect(try await client.sendToRunningHost(answer, launch: 2) != nil)
        await client.stop()
    }

    /// `openMedia(launch:)` (#317): only the running host of that launch; never launches, never waits for a launch.
    @Test func openMediaIsGatedOnTheRunningLaunch() async throws {
        let fake = FakeBrowserHost()
        fake.useFakeMedia()
        let client = makeClient(fake)
        #expect(try await client.openMedia(launch: 0) == nil, "nothing running")
        #expect(try await client.openMedia(launch: 1) == nil)
        #expect(fake.launchCount == 0 && fake.mediaOpens.isEmpty)
        try await client.createTab(id: "t1", url: "https://a.example", width: 800, height: 600)
        #expect(try await client.openMedia(launch: 0) == nil, "launch 0 never ran")
        let first = try await client.openMedia(launch: 1)
        #expect(first != nil && fake.medias.count == 1 && fake.mediaOpens == [1])
        fake.crash()
        #expect(await eventually { await client.status == .restarting })
        #expect(try await client.openMedia(launch: 1) == nil, "crashed host")
        #expect(fake.launchCount == 1, "not relaunched for media")
        _ = try await client.send(BrowserHostRequest(op: BrowserHostOp.reload, tab: "t1"))
        #expect(await client.launchCount == 2)
        #expect(try await client.openMedia(launch: 1) == nil, "stale launch number")
        #expect(try await client.openMedia(launch: 2) != nil)
        #expect(fake.mediaOpens == [1, 2])
        await client.stop()
        #expect(await hostError { _ = try await client.openMedia(launch: 2) } != nil, "stopped: refused like every request")
        #expect(fake.mediaOpens == [1, 2])
    }

    @Test func openMediaPassesTheHostsRefusalThrough() async throws {
        let fake = FakeBrowserHost()
        let client = makeClient(fake)
        try await client.createTab(id: "t1", url: "https://a.example", width: 800, height: 600)
        #expect(await hostError { _ = try await client.openMedia(launch: 1) } == .unavailable("no media channel"))
        #expect(await client.status == .running, "a refused media channel is not a crash")
        await client.stop()
    }

    @Test func openMediaWaitsOutNoLaunchInFlight() async throws {
        let fake = FakeBrowserHost()
        fake.useFakeMedia()
        fake.setNeverReady(true)
        let client = makeClient(fake, requestTimeout: .seconds(30))
        let creating = Task { try await client.createTab(id: "t1", url: "https://a.example", width: 800, height: 600) }
        #expect(await eventually { fake.launchCount == 1 })
        // The launch is in flight (no ready): answered at once, nothing opened.
        #expect(try await client.openMedia(launch: 1) == nil)
        #expect(fake.mediaOpens.isEmpty)
        creating.cancel()
        await client.stop()
        _ = try? await creating.value
    }
}
