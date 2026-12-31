import Foundation
import Synchronization
import Testing
import PercolatorProtocol
import PercolatorStore
@testable import PercolatorCore

/// Sleeping tabs (#1666, ADR 0070) through `BrowserService`: what puts a tab to sleep, what keeps it awake, the races
/// around it, and the wake.
@Suite(.timeLimit(.minutes(1))) struct BrowserServiceSleepTests {
    typealias Rig = BrowserServiceTests.Rig

    final class Memory: BrowserMemorySource {
        let state = Mutex((pressure: false, bytes: UInt64(0), isOn: true, budget: UInt64?(1 << 30)))
        func pageBytes() async -> UInt64 { state.withLock { $0.bytes } }
        func isUnderPressure() -> Bool { state.withLock { $0.pressure } }
    }

    struct Bench {
        let rig: Rig
        let clock: ManualClock
        let memory: Memory
        let history: BrowserHistoryStore

        var service: BrowserService { rig.service }
        var fake: FakeBrowserHost { rig.fake }

        /// Loaded tabs `ids` of the rig's session, each hidden and `step` older than the next.
        func open(_ ids: [String], url: String = "https://x.test/", step: Duration = .seconds(1)) async throws -> [BrowserTabID] {
            var tabs: [BrowserTabID] = []
            for id in ids {
                let tab = try await rig.store.openBrowserTab(
                    url: url, region: .side, in: rig.session.id, newID: BrowserTabID(host: BrowserServiceTests.host, local: id), reusing: false)
                try await load(tab)
                tabs.append(tab)
                clock.advance(by: step)
            }
            return tabs
        }

        func load(_ tab: BrowserTabID) async throws {
            _ = try await service.geometry(BrowserGeometryParams(tabID: tab, w: 800, h: 600))
        }

        func pass() async { await service.scheduleSleepPass().value }
        func tab(_ id: BrowserTabID) async -> BrowserTab? { await rig.store.session(containingBrowserTab: id)?.browserTabs?.first { $0.id == id } }
        func isAsleep(_ id: BrowserTabID) async -> Bool { await tab(id)?.asleep == true }
        func emit(_ event: String, _ id: BrowserTabID, _ data: [String: String]) {
            fake.emit(BrowserHostEvent(event: event, tab: id.local, data: data))
        }
        func creates(_ id: BrowserTabID) -> [BrowserHostRequest] { fake.requests(op: BrowserHostOp.tabCreate).filter { $0.args["id"] == id.local } }
        func background(_ id: String) -> [String] {
            fake.requests(op: BrowserHostOp.background).filter { $0.tab == id }.compactMap { $0.args["on"] }
        }
        func destroyed() -> [String] { fake.requests(op: BrowserHostOp.tabDestroy).compactMap(\.tab) }
    }

    static let quiet = ["input": "0", "media": "0", "post": "0"]
    static let picture = Data([0xFF, 0xD8, 1, 2])

    private func withBench(_ body: (Bench) async throws -> Void) async throws {
        let clock = ManualClock(), memory = Memory()
        let stores = Mutex<BrowserHistoryStore?>(nil)
        let rig = try await Rig.make(clock: clock) { root in
            let history = BrowserHistoryStore(database: try testDatabase(in: root))
            stores.withLock { $0 = history }
            return BrowserService.Sleeping(isOn: { memory.state.withLock { $0.isOn } }, memoryBudget: { memory.state.withLock { $0.budget } }, memory: memory, history: history)
        }
        rig.fake.reply(for: BrowserHostOp.sleepCheck, ok: true, result: Self.quiet)
        rig.fake.reply(for: BrowserHostOp.capture, ok: true, result: ["type": "image/jpeg", "data": Self.picture.base64EncodedString()])
        do {
            try await body(Bench(rig: rig, clock: clock, memory: memory, history: try #require(stores.withLock { $0 })))
        } catch {
            await rig.teardown()
            throw error
        }
        await rig.teardown()
    }

    // MARK: What puts tabs to sleep

    @Test func pastEightTabsTheLeastRecentlyViewedSleep() async throws {
        try await withBench { bench in
            let tabs = try await bench.open((1...8).map { "t\($0)" }, step: .seconds(10))
            await bench.pass()
            #expect(bench.destroyed().isEmpty, "eight stay")
            try await bench.load(tabs[0]) // seen again: t2 is now the oldest
            _ = try await bench.open(["t9", "t10"], step: .seconds(10))
            await bench.pass()
            #expect(bench.destroyed() == ["t2", "t3"])
            #expect(await bench.isAsleep(tabs[1]))
            #expect(await !bench.isAsleep(tabs[0]))
            #expect(await bench.service.hostTabCount == 8)
        }
    }

    @Test func aHiddenTabSleepsAfterADayOnItsOwn() async throws {
        try await withBench { bench in
            let tab = try await bench.open(["t"])[0]
            await bench.clock.waitForSleepers()
            bench.clock.advance(by: .seconds(24 * 3600 - 2))
            await bench.clock.waitForSleepers()
            await bench.pass()
            #expect(await !bench.isAsleep(tab))
            bench.clock.advance(by: .seconds(60))
            #expect(await waitFor { await bench.isAsleep(tab) }, "the ticker runs the pass")
        }
    }

    @Test func pressureTakesEveryTabHiddenAMinuteLocalOnesToo() async throws {
        try await withBench { bench in
            let local = try await bench.open(["local"], url: "http://localhost:3000/")[0]
            let web = try await bench.open(["web"])[0]
            bench.clock.advance(by: .seconds(24 * 3600))
            await bench.pass()
            #expect(await bench.isAsleep(web))
            #expect(await !bench.isAsleep(local), "a dev server's page stays")
            let new = try await bench.open(["new"])[0]
            bench.memory.state.withLock { $0.pressure = true }
            await bench.pass()
            #expect(await bench.isAsleep(local))
            #expect(await !bench.isAsleep(new))
        }
    }

    @Test func overTheMemoryBudgetOneTabSleepsPerPass() async throws {
        try await withBench { bench in
            let tabs = try await bench.open(["a", "b"])
            await bench.clock.waitForSleepers()
            bench.clock.advance(by: .seconds(600))
            await bench.clock.waitForSleepers() // the ticker's own pass is over
            bench.memory.state.withLock { $0.bytes = 1 << 30 }
            await bench.pass()
            #expect(bench.destroyed().isEmpty)
            bench.memory.state.withLock { $0.bytes += 1 }
            await bench.pass()
            #expect(bench.destroyed() == ["a"])
            await bench.pass()
            #expect(await bench.isAsleep(tabs[1]))
        }
    }

    /// #1675: no limit never sleeps a tab for its memory, a new limit counts from the next pass, pressure always does.
    @Test func theMemoryLimitIsReadEachPassAndNoneLeavesPressure() async throws {
        try await withBench { bench in
            let tabs = try await bench.open(["a", "b"])
            await bench.clock.waitForSleepers()
            bench.clock.advance(by: .seconds(600))
            await bench.clock.waitForSleepers() // the ticker's own pass is over
            bench.memory.state.withLock { $0.bytes = 100 << 30; $0.budget = nil }
            await bench.pass()
            #expect(bench.destroyed().isEmpty)
            bench.memory.state.withLock { $0.budget = 99 << 30 }
            await bench.pass()
            #expect(bench.destroyed() == ["a"])
            bench.memory.state.withLock { $0.budget = nil; $0.pressure = true }
            await bench.pass()
            #expect(await bench.isAsleep(tabs[1]))
        }
    }

    // MARK: What keeps them awake

    @Test func theSettingAndKeepAwakeHoldTabs() async throws {
        try await withBench { bench in
            let tab = try await bench.open(["t"])[0]
            bench.memory.state.withLock { $0.pressure = true; $0.isOn = false }
            bench.clock.advance(by: .seconds(25 * 3600))
            await bench.pass()
            #expect(await !bench.isAsleep(tab))
            bench.memory.state.withLock { $0.isOn = true }
            try await bench.rig.store.setBrowserKeepAwake(BrowserSetKeepAwakeParams(tabID: tab, keepAwake: true))
            await bench.pass()
            #expect(await !bench.isAsleep(tab))
            try await bench.rig.store.setBrowserKeepAwake(BrowserSetKeepAwakeParams(tabID: tab, keepAwake: false))
            await bench.pass()
            #expect(await bench.isAsleep(tab))
        }
    }

    @Test(arguments: ["input", "media", "post", "missing", "refused"])
    func whatThePageHoldsKeepsItAwake(_ what: String) async throws {
        try await withBench { bench in
            let tab = try await bench.open(["t"])[0]
            await bench.clock.waitForSleepers()
            bench.clock.advance(by: .seconds(600))
            await bench.clock.waitForSleepers() // the ticker's own pass is over
            switch what {
            case "missing": bench.fake.reply(for: BrowserHostOp.sleepCheck, ok: true, result: ["input": "0"])
            case "refused": bench.fake.reply(for: BrowserHostOp.sleepCheck, ok: false, code: "busy")
            default: bench.fake.reply(for: BrowserHostOp.sleepCheck, ok: true, result: Self.quiet.merging([what: "1"]) { $1 })
            }
            bench.memory.state.withLock { $0.pressure = true }
            await bench.pass()
            #expect(await !bench.isAsleep(tab))
            #expect(bench.destroyed().isEmpty && bench.fake.requests(op: BrowserHostOp.sleepCheck).count == 1, "asked once a pass")
        }
    }

    @Test func aViewedTabStaysAndItsTimeStartsWhenTheViewerLeaves() async throws {
        try await withBench { bench in
            let tab = try await bench.open(["t"])[0]
            let viewer = UUID()
            try await bench.service.attachViewer(BrowserViewerAttachParams(tabID: tab, attached: true), connection: viewer)
            bench.memory.state.withLock { $0.pressure = true }
            bench.clock.advance(by: .seconds(25 * 3600))
            await bench.pass()
            #expect(await !bench.isAsleep(tab))
            await bench.service.connectionEnded(viewer)
            bench.clock.advance(by: .seconds(59))
            await bench.pass()
            #expect(await !bench.isAsleep(tab))
            bench.clock.advance(by: .seconds(1))
            await bench.pass()
            #expect(await bench.isAsleep(tab))
        }
    }

    /// An iPhone, or another Mac, watches by video and never attaches as a viewer.
    @Test func aRemotelyWatchedTabStays() async throws {
        try await withBench { bench in
            bench.fake.useFakeMedia()
            await bench.service.installMedia(ids: VideoStreamIDs())
            let tab = try await bench.open(["t"])[0]
            let phone = UUID()
            _ = try await bench.service.attachMedia(
                BrowserMediaAttachParams(tabID: tab, maxPixels: 1280 * 720, maxFps: 30, codecs: [.h264]), connection: phone)
            bench.memory.state.withLock { $0.pressure = true }
            bench.clock.advance(by: .seconds(25 * 3600))
            await bench.pass()
            #expect(await !bench.isAsleep(tab))
            try await bench.service.detachMedia(BrowserMediaDetachParams(tabID: tab), connection: phone)
            bench.clock.advance(by: .seconds(61))
            await bench.pass()
            #expect(await bench.isAsleep(tab))
        }
    }

    @Test func anAgentsTabStaysHalfAnHourAfterItsLastUse() async throws {
        try await withBench { bench in
            let tab = try await bench.open(["t"])[0]
            bench.memory.state.withLock { $0.pressure = true }
            try await bench.service.reload(BrowserTabTarget(tabID: tab), origin: .agent)
            bench.clock.advance(by: .seconds(1799))
            await bench.pass()
            #expect(await !bench.isAsleep(tab))
            bench.clock.advance(by: .seconds(1))
            await bench.pass()
            #expect(await bench.isAsleep(tab))
        }
    }

    @Test func anOpenInspectorKeepsItsTab() async throws {
        try await withBench { bench in
            let tab = try await bench.open(["t"])[0]
            try await bench.service.openInspector(BrowserTabTarget(tabID: tab))
            bench.memory.state.withLock { $0.pressure = true }
            bench.clock.advance(by: .seconds(25 * 3600))
            await bench.pass()
            #expect(await !bench.isAsleep(tab))
        }
    }

    // MARK: Awake in the background (#1667)

    /// The ticker does it, also for a dev server's page and with sleeping off.
    @Test func aTabHiddenAMinuteGoesToTheBackgroundOnItsOwn() async throws {
        try await withBench { bench in
            bench.memory.state.withLock { $0.isOn = false }
            _ = try await bench.open(["t"], url: "http://localhost:3000/", step: .zero)
            await bench.service.backgroundPass()
            #expect(bench.background("t").isEmpty, "just seen")
            await bench.clock.waitForSleepers()
            bench.clock.advance(by: .seconds(60))
            #expect(await waitFor { bench.background("t") == ["true"] })
        }
    }

    @Test func aTabInUseNeverGoesToTheBackground() async throws {
        try await withBench { bench in
            bench.fake.useFakeMedia()
            await bench.service.installMedia(ids: VideoStreamIDs())
            let tabs = try await bench.open(["viewed", "phone", "agent", "inspected"])
            let viewer = UUID(), phone = UUID()
            try await bench.service.attachViewer(BrowserViewerAttachParams(tabID: tabs[0], attached: true), connection: viewer)
            _ = try await bench.service.attachMedia(
                BrowserMediaAttachParams(tabID: tabs[1], maxPixels: 1280 * 720, maxFps: 30, codecs: [.h264]), connection: phone)
            try await bench.service.reload(BrowserTabTarget(tabID: tabs[2]), origin: .agent)
            try await bench.service.openInspector(BrowserTabTarget(tabID: tabs[3]))
            bench.clock.advance(by: .seconds(1799))
            await bench.service.backgroundPass()
            #expect(bench.fake.requests(op: BrowserHostOp.background).isEmpty)
            await bench.service.connectionEnded(viewer)
            try await bench.service.detachMedia(BrowserMediaDetachParams(tabID: tabs[1]), connection: phone)
            bench.clock.advance(by: .seconds(61))
            await bench.service.backgroundPass()
            #expect(["viewed", "phone", "agent"].allSatisfy { bench.background($0).last == "true" })
            #expect(bench.background("inspected").isEmpty)
        }
    }

    /// Turned on for a tab already in the background, it brings the page back.
    @Test func keepAwakeKeepsAPageOutOfTheBackground() async throws {
        try await withBench { bench in
            let tab = try await bench.open(["t"])[0]
            bench.clock.advance(by: .seconds(61))
            await bench.service.backgroundPass()
            #expect(bench.background("t").last == "true")
            try await bench.rig.store.setBrowserKeepAwake(BrowserSetKeepAwakeParams(tabID: tab, keepAwake: true))
            await bench.service.backgroundPass()
            #expect(bench.background("t").last == "false")
        }
    }

    // MARK: Races

    @Test func aTabShownWhileItIsCheckedStays() async throws {
        try await withBench { bench in
            let tab = try await bench.open(["t"])[0]
            bench.memory.state.withLock { $0.pressure = true }
            bench.clock.advance(by: .seconds(600))
            bench.fake.hang(BrowserHostOp.capture)
            let pass = await bench.service.scheduleSleepPass()
            #expect(await waitFor { !bench.fake.requests(op: BrowserHostOp.capture).isEmpty })
            try await bench.service.attachViewer(BrowserViewerAttachParams(tabID: tab, attached: true), connection: UUID())
            bench.rig.answer(BrowserHostOp.capture)
            await pass.value
            #expect(await !bench.isAsleep(tab))
            #expect(bench.destroyed().isEmpty)
        }
    }

    @Test func aRequestDuringTheUnloadWakesTheTabAfterIt() async throws {
        try await withBench { bench in
            let tab = try await bench.open(["t"])[0]
            bench.memory.state.withLock { $0.pressure = true }
            bench.clock.advance(by: .seconds(600))
            bench.fake.hang(BrowserHostOp.tabDestroy)
            let pass = await bench.service.scheduleSleepPass()
            #expect(await waitFor { bench.destroyed() == ["t"] })
            async let shown: Void = bench.load(tab)
            #expect(await waitFor { await bench.service.destroyWaiters == 1 })
            #expect(bench.creates(tab).count == 1)
            bench.rig.answer(BrowserHostOp.tabDestroy)
            try await shown
            await pass.value
            #expect(bench.creates(tab).count == 2)
            #expect(await !bench.isAsleep(tab))
            #expect(await bench.service.hasHostTab(tab))
        }
    }

    @Test func atTheHostsLimitACreateWaitsForRoomAndFailsWithoutAny() async throws {
        try await withBench { bench in
            bench.fake.reply(for: BrowserHostOp.sleepCheck, ok: false, code: "busy")
            let tabs = try await bench.open((1...16).map { "t\($0)" })
            #expect(await bench.service.hostTabCount == 16)
            await BrowserServiceTests().expectCode(.browserUnavailable) { _ = try await bench.open(["t17"]) }
            bench.fake.reply(for: BrowserHostOp.sleepCheck, ok: true, result: Self.quiet)
            bench.clock.advance(by: .seconds(5))
            _ = try await bench.open(["t18"])
            #expect(await bench.isAsleep(tabs[0]))
            #expect(await bench.service.hostTabCount <= 16)
        }
    }

    // MARK: Waking

    @Test func aWakeRestoresTheHistoryTheRulesAndTheSize() async throws {
        try await withBench { bench in
            let tab = try await bench.open(["t"])[0]
            let back = #"["https://w.test/","W"]"#, forward = #"["https://y.test/","Y"]"#
            bench.emit(BrowserHostEventName.history, tab, ["back": back, "forward": forward, "origin": "agent", "post": "0"])
            #expect(await waitFor { await bench.client(tab)?.back == back })
            bench.memory.state.withLock { $0.pressure = true }
            bench.clock.advance(by: .seconds(600))
            await bench.pass()
            let asleep = try #require(await bench.tab(tab))
            #expect(asleep.asleep == true && asleep.canGoBack == true && asleep.canGoForward == true && asleep.contextID == nil)
            #expect(try await bench.service.sleepPicture(tab) == Self.picture)

            try await bench.service.reload(BrowserTabTarget(tabID: tab), origin: .person)
            let made = try #require(bench.creates(tab).last)
            #expect(made.args["back"] == back && made.args["forward"] == forward && made.args["origin"] == "agent")
            #expect(made.args["url"] == "https://x.test/" && made.args["w"] == "800" && made.args["restore"] == nil)
            #expect(await !bench.isAsleep(tab))
            #expect(try await bench.service.sleepPicture(tab) == Self.picture, "until the page is back")
            #expect(await bench.tab(tab)?.loading == true, "a viewer keeps the picture from the start of the load")
            bench.emit(BrowserHostEventName.loading, tab, ["loading": "false", "back": "true", "forward": "true"])
            #expect(await waitFor { (try? await bench.service.sleepPicture(tab)) == .some(nil) })
        }
    }

    @Test func aNewAddressOnASleepingTabKeepsThePageBehindIt() async throws {
        try await withBench { bench in
            let tab = try await bench.open(["t"])[0]
            bench.emit(BrowserHostEventName.history, tab, ["back": "[]", "forward": #"["https://y.test/","Y"]"#, "origin": "agent", "post": "0"])
            #expect(await waitFor { await bench.client(tab)?.forward.contains("y.test") == true })
            bench.memory.state.withLock { $0.pressure = true }
            bench.clock.advance(by: .seconds(600))
            await bench.pass()
            try await bench.service.navigate(BrowserNavigateParams(tabID: tab, url: "https://new.test/"), origin: .person)
            let made = try #require(bench.creates(tab).last)
            #expect(made.args["url"] == "https://new.test/" && made.args["forward"] == nil && made.args["origin"] == "person")
            #expect((try? JSONDecoder().decode([String].self, from: Data((made.args["back"] ?? "").utf8))) == ["https://x.test/", ""])
        }
    }

    @Test func anAgentsCallOnASleepingTabWaitsForThePage() async throws {
        try await withBench { bench in
            let tab = try await bench.open(["t"])[0]
            bench.memory.state.withLock { $0.pressure = true }
            bench.clock.advance(by: .seconds(600))
            await bench.pass()
            #expect(await bench.isAsleep(tab))
            bench.fake.reply(for: BrowserHostOp.cdp, ok: true, result: ["m": #"{"result":{}}"#])
            async let answer = bench.service.cdp(BrowserCdpParams(tabID: tab, method: "Runtime.evaluate", params: nil))
            #expect(await waitFor { await bench.service.hasHostTab(tab) })
            #expect(await staysFalse(for: .milliseconds(50)) { !bench.fake.requests(op: BrowserHostOp.cdp).isEmpty })
            bench.emit(BrowserHostEventName.loading, tab, ["loading": "false"])
            _ = try await answer
            #expect(bench.fake.requests(op: BrowserHostOp.cdp).count == 1)
        }
    }

    @Test func anAgentsCallGoesOnWhenTheWokenPageNeverFinishes() async throws {
        try await withBench { bench in
            let tab = try await bench.open(["t"])[0]
            bench.memory.state.withLock { $0.pressure = true }
            bench.clock.advance(by: .seconds(600))
            await bench.pass()
            bench.fake.reply(for: BrowserHostOp.cdp, ok: true, result: ["m": #"{"result":{}}"#])
            async let answer = bench.service.cdp(BrowserCdpParams(tabID: tab, method: "Runtime.evaluate", params: nil))
            #expect(await waitFor {
                bench.clock.advance(by: .seconds(1))
                return bench.fake.requests(op: BrowserHostOp.cdp).count == 1
            })
            _ = try await answer
        }
    }

    @Test func keepAwakeOfAnUnknownTabIsNotFound() async throws {
        try await withBench { bench in
            let ghost = BrowserSetKeepAwakeParams(tabID: BrowserTabID(host: BrowserServiceTests.host, local: "ghost"), keepAwake: true)
            await BrowserServiceTests().expectCode(.notFound) { try await bench.rig.store.setBrowserKeepAwake(ghost) }
        }
    }

    /// The agent drove the tab, it slept, and the person took the woken page: the agent's next call hears it.
    @Test func aTakeoverOfAWokenTabIsToldToTheAgent() async throws {
        try await withBench { bench in
            let tab = try await bench.open(["t"])[0]
            try await bench.service.reload(BrowserTabTarget(tabID: tab), origin: .agent)
            bench.memory.state.withLock { $0.pressure = true }
            bench.clock.advance(by: .seconds(3600))
            await bench.pass()
            #expect(await bench.isAsleep(tab))
            #expect(await bench.tab(tab)?.agentActive == true)
            try await bench.service.navigate(BrowserNavigateParams(tabID: tab, url: "https://mine.test/"), origin: .person)
            #expect(await bench.tab(tab)?.agentActive == false)
            await BrowserServiceTests().expectCode(.browserTaken) { try await bench.service.reload(BrowserTabTarget(tabID: tab), origin: .agent) }
        }
    }

    @Test func aBlankTabThatSleptLoadsTheAddressItIsGiven() async throws {
        try await withBench { bench in
            let tab = try await bench.open(["t"], url: "")[0]
            bench.memory.state.withLock { $0.pressure = true }
            bench.clock.advance(by: .seconds(600))
            await bench.pass()
            #expect(await bench.isAsleep(tab))
            try await bench.service.navigate(BrowserNavigateParams(tabID: tab, url: "https://x.test/"), origin: .agent)
            #expect(bench.creates(tab).last?.args["url"] == "https://x.test/")
        }
    }

    /// #1680: the hold outlasts the sleep and doesn't prevent it; a refused act wakes nothing, a read does.
    @Test func aHeldTabSleepsAndStaysHeld() async throws {
        try await withBench { bench in
            let tab = try await bench.open(["t"])[0]
            try await bench.service.setHeld(BrowserSetHeldParams(tabID: tab, held: true))
            bench.clock.advance(by: .seconds(25 * 3600))
            await bench.pass()
            #expect(await bench.isAsleep(tab))
            #expect(await bench.tab(tab)?.held == true)
            let creates = bench.creates(tab).count
            await #expect(throws: BrowserService.held) { try await bench.service.reload(BrowserTabTarget(tabID: tab), origin: .agent) }
            #expect(bench.creates(tab).count == creates)
            try await bench.service.perform(tab, origin: .agent, reads: true) { _, _ in nil }
            #expect(await !bench.isAsleep(tab))
            await #expect(throws: BrowserService.held) { try await bench.service.reload(BrowserTabTarget(tabID: tab), origin: .agent) }
            #expect(await bench.tab(tab)?.held == true)
        }
    }

    @Test func aTakeoverIsStillToldToTheAgentAfterTheSleep() async throws {
        try await withBench { bench in
            let tab = try await bench.open(["t"])[0]
            try await bench.service.reload(BrowserTabTarget(tabID: tab), origin: .agent)
            try await bench.service.control(BrowserTabTarget(tabID: tab))
            bench.memory.state.withLock { $0.pressure = true }
            bench.clock.advance(by: .seconds(3600))
            await bench.pass()
            #expect(await bench.isAsleep(tab))
            await BrowserServiceTests().expectCode(.browserTaken) { try await bench.service.reload(BrowserTabTarget(tabID: tab), origin: .agent) }
        }
    }

    // MARK: Saved history

    @Test func theHistorySurvivesARestartAndGoesWithItsTab() async throws {
        try await withBench { bench in
            let tab = try await bench.open(["t"])[0]
            let back = #"["https://w.test/","W"]"#
            bench.emit(BrowserHostEventName.history, tab, ["back": back, "forward": "[]", "origin": "person", "post": "0"])
            #expect(await waitFor {
                await bench.history.flush()
                return bench.history.load()[tab]?.page.back == back
            })
            // A second service on the same store and database, as after a restart.
            let fake = FakeBrowserHost()
            let next = BrowserService(
                store: bench.rig.store, hub: bench.rig.hub, client: BrowserHostClient(launcher: fake, bundledBuild: "build-1"), clock: ManualClock(),
                sleeping: BrowserService.Sleeping(isOn: { true }, memoryBudget: { nil }, memory: Memory(), history: bench.history))
            await next.start()
            try await next.reload(BrowserTabTarget(tabID: tab), origin: .person)
            #expect(fake.requests(op: BrowserHostOp.tabCreate).first?.args["back"] == back)
            await next.stop()

            _ = try await bench.rig.store.applyLayout(.closeTab(.browser(tab)), to: bench.rig.session.id)
            #expect(await waitFor {
                await bench.history.flush()
                return bench.history.load()[tab] == nil
            })
        }
    }

    @Test func aClosedTabTakesItsPictureAlong() async throws {
        try await withBench { bench in
            let tab = try await bench.open(["t"])[0]
            bench.memory.state.withLock { $0.pressure = true }
            bench.clock.advance(by: .seconds(600))
            await bench.pass()
            #expect(await bench.service.sleep.pictures.count == 1)
            _ = try await bench.rig.store.applyLayout(.closeTab(.browser(tab)), to: bench.rig.session.id)
            #expect(await waitFor { await bench.service.sleep.pictures.isEmpty })
            await BrowserServiceTests().expectCode(.notFound) { _ = try await bench.service.sleepPicture(tab) }
            #expect(await bench.service.sleep.asleep.isEmpty)
        }
    }

    @Test func anUnreadableRowIsSkippedAndPlainPagesAreNotStored() async throws {
        try await withBench { bench in
            let session = bench.rig.session.id
            let id = { BrowserTabID(host: BrowserServiceTests.host, local: $0) }
            try bench.history.database?.write { tx in
                try tx.upsertBrowserHistory(tabID: id("bad").description, sessionID: session.description, json: Data("{".utf8))
            }
            bench.history.save(.init(session: session, page: BrowserPageHistory(url: "https://a/", origin: .agent)), of: id("agent"))
            bench.history.save(.init(session: session, page: BrowserPageHistory(url: "https://a/")), of: id("plain"))
            await bench.history.flush()
            #expect(Set(bench.history.load().keys) == [id("agent")])
        }
    }
}

extension BrowserServiceSleepTests.Bench {
    func client(_ id: BrowserTabID) async -> BrowserHostTabInfo? { await rig.client.tabs.first { $0.id == id.local } }
}
