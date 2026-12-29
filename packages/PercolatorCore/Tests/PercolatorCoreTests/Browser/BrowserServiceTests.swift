import Foundation
import Synchronization
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// `BrowserService` (#319) against `FakeBrowserHost`: lazy host tabs, event folding, control, cleanup, host restart and
/// error mapping.
@Suite(.timeLimit(.minutes(1))) struct BrowserServiceTests {
    static let host = HostID(rawValue: "t")

    struct Rig {
        let temp: TempDir
        let hub: EventHub
        let store: StateStore
        let fake: FakeBrowserHost
        let client: BrowserHostClient
        let service: BrowserService
        let session: Session
        let tab: BrowserTabID

        /// The client's `restartDelay`; on the real clock a relaunch kick ends `.restarting` after it, so a test that
        /// must observe `.restarting` with started video passes a `ManualClock` as `hostClock` (#829).
        static let restartDelay: Duration = .milliseconds(10)

        static func make(
            url: String = "https://a.test/", hubCapacity: Int = EventHub.defaultCapacity, clock: any Clock<Duration> = ContinuousClock(),
            hostClock: any Clock<Duration> = ContinuousClock(), sleeping: ((URL) throws -> BrowserService.Sleeping)? = nil
        ) async throws -> Rig {
            let temp = try TempDir()
            let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
            try paths.createDirectories()
            let hub = EventHub()
            let store = StateStore(paths: paths, hub: hub)
            let project = Project(id: ProjectID(host: host, local: "p"), name: "p", path: temp.url.path, isGitRepository: false)
            _ = try await store.addProject(at: project.path) { project }
            let session = Session(
                id: SessionID(host: host, local: "s"), projectID: project.id, name: "s", workspace: .root, status: .idle,
                agents: [], createdAt: Date(timeIntervalSince1970: 1), lastActivityAt: Date(timeIntervalSince1970: 1)
            )
            try await store.insert(session)
            let tab = try await store.openBrowserTab(url: url, region: .side, in: session.id, newID: BrowserTabID(host: host, local: "b"))
            let fake = FakeBrowserHost()
            let client = BrowserHostClient(launcher: fake, bundledBuild: "build-1", restartDelay: restartDelay, clock: hostClock)
            let service = BrowserService(store: store, hub: hub, client: client, hubCapacity: hubCapacity, clock: clock,
                                         sleeping: try sleeping?(paths.root))
            await service.start()
            return Rig(temp: temp, hub: hub, store: store, fake: fake, client: client, service: service, session: session, tab: tab)
        }

        func teardown() async {
            await service.stop()
            temp.remove()
        }

        var target: BrowserTabTarget { BrowserTabTarget(tabID: tab) }
        func tabNow() async -> BrowserTab? { await store.session(session.id)?.browserTabs?.first { $0.id == tab } }
        func emit(_ event: String, _ data: [String: String]) { fake.emit(BrowserHostEvent(event: event, tab: tab.local, data: data)) }

        /// Answers the newest `op` request (one held by `fake.hang(op)`).
        func answer(_ op: String, ok: Bool = true, code: String? = nil) {
            guard let request = fake.requests(op: op).last else {
                Issue.record("no \(op) request to answer")
                return
            }
            fake.sendReply(BrowserHostReply(id: request.id, ok: ok, code: code, message: code.map { _ in "refused" }))
        }

        /// Waits for `condition` on the store (bounded by the test's time limit, `waitFor`).
        func eventually(_ condition: @Sendable (BrowserTab?) -> Bool) async -> Bool {
            await waitFor { condition(await tabNow()) }
        }

        /// Waits for `condition` on the fake host or the service (bounded by the test's time limit, `waitFor`).
        func until(_ condition: @Sendable () async -> Bool) async -> Bool {
            await waitFor(condition)
        }
    }

    /// Runs `body` on a fresh rig and always awaits its teardown (also when `body` throws).
    func withRig(
        url: String = "https://a.test/", hubCapacity: Int = EventHub.defaultCapacity, hostClock: any Clock<Duration> = ContinuousClock(),
        _ body: (Rig) async throws -> Void
    ) async throws {
        let rig = try await Rig.make(url: url, hubCapacity: hubCapacity, hostClock: hostClock)
        do {
            try await body(rig)
        } catch {
            await rig.teardown()
            throw error
        }
        await rig.teardown()
    }

    func expectCode(_ code: ProtocolError.Code, sourceLocation: SourceLocation = #_sourceLocation, _ body: () async throws -> Void) async {
        do {
            try await body()
            Issue.record("expected \(code)", sourceLocation: sourceLocation)
        } catch let error as ProtocolError {
            #expect(error.code == code, "\(error.message)", sourceLocation: sourceLocation)
        } catch {
            Issue.record("expected ProtocolError \(code), got \(error)", sourceLocation: sourceLocation)
        }
    }

    /// Collects the next `count` `browser.viewer` events published on `events` (one iteration; fewer only when the test's
    /// time limit cancels the wait).
    func viewers(_ events: AsyncStream<SequencedEvent>, count: Int) async -> [BrowserViewerEvent] {
        var seen: [BrowserViewerEvent] = []
        for await sequenced in events {
            if case .browserViewer(let viewer) = sequenced.event { seen.append(viewer) }
            if seen.count == count { break }
        }
        return seen
    }

    // MARK: Lifecycle

    @Test func startReapsAnOrphanedHostBeforeAnything() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let paths = PercolatorPaths(root: temp.url)
        try paths.createDirectories()
        let hub = EventHub()
        let store = StateStore(paths: paths, hub: hub)
        let fake = FakeBrowserHost()
        let client = BrowserHostClient(launcher: fake, bundledBuild: "build-1")
        let reaped = Mutex(0)
        let service = BrowserService(store: store, hub: hub, client: client, reap: { reaped.withLock { $0 += 1 } })
        await service.start()
        await service.start()
        #expect(reaped.withLock { $0 } == 1, "reaped once, at the first start")
        #expect(fake.launchCount == 0, "reaping launches nothing")
        await service.stop()
    }

    // MARK: Lazy host tabs

    @Test func theFirstRequestCreatesTheHostTabOnceThenOps() async throws {
        try await withRig { rig in
            #expect(rig.fake.launchCount == 0, "nothing launched before a request")
            try await rig.service.reload(rig.target, origin: .person)
            try await rig.service.back(rig.target, origin: .person)
            let creates = rig.fake.requests(op: BrowserHostOp.tabCreate)
            #expect(creates.count == 1)
            #expect(creates.first?.args["id"] == rig.tab.local && creates.first?.args["url"] == "https://a.test/")
            #expect(creates.first?.args["w"] == "1000" && creates.first?.args["h"] == "700" && creates.first?.args["origin"] == "person")
            #expect(rig.fake.requests(op: BrowserHostOp.reload).first?.args["origin"] == "person")
            #expect(rig.fake.requests(op: BrowserHostOp.back).count == 1)
            #expect(await rig.service.hostTabCount == 1)
        }
    }

    @Test func anAgentOpenedTabIsCreatedWithAgentOriginByTheViewersGeometry() async throws {
        try await withRig(url: "http://127.0.0.1:8765/") { rig in
            await rig.service.markAgentOpened(rig.tab)
            _ = try await rig.service.geometry(BrowserGeometryParams(tabID: rig.tab, w: 800, h: 600))
            let create = try #require(rig.fake.requests(op: BrowserHostOp.tabCreate).first)
            #expect(create.args["url"] == "http://127.0.0.1:8765/" && create.args["origin"] == "agent")
        }
    }

    @Test func aPersonOpenedTabIsStillCreatedWithPersonOrigin() async throws {
        try await withRig(url: "http://127.0.0.1:8765/") { rig in
            _ = try await rig.service.geometry(BrowserGeometryParams(tabID: rig.tab, w: 800, h: 600))
            #expect(rig.fake.requests(op: BrowserHostOp.tabCreate).first?.args["origin"] == "person")
        }
    }

    @Test func aPagePopupOpensANewTabInTheSameSessionAndRevealsIt() async throws {
        try await withRig { rig in
            try await rig.service.navigate(BrowserNavigateParams(tabID: rig.tab, url: "https://a.test/"), origin: .person)
            // A later tab: the popup goes between it and the opener.
            let later = try await rig.store.openBrowserTab(url: "https://z.test/", region: nil, in: rig.session.id,
                                                           newID: BrowserTabID(host: rig.session.id.host))
            let events = rig.hub.subscribe()
            let refused: [[String: String]] = [
                ["url": "https://b.test/blocked", "gesture": "true", "blocked": "local-network"],
                ["url": "https://b.test/nogesture", "gesture": "false"],
                ["url": "file:///etc/passwd", "gesture": "true"],
                ["url": "about:blank", "gesture": "true"],
            ]
            for data in refused { rig.emit(BrowserHostEventName.popup, data.merging(["origin": "person"]) { a, _ in a }) }
            // The opener's own URL: still a new tab.
            rig.emit(BrowserHostEventName.popup, ["url": "https://a.test/", "gesture": "true", "origin": "person"])
            var revealed: Surface?
            for await sequenced in events {
                if case .layoutRevealed(let params) = sequenced.event { revealed = params.surface; break }
            }
            let tabs = try #require(await rig.store.session(rig.session.id)?.browserTabs)
            #expect(tabs.map(\.url) == ["https://a.test/", "https://z.test/", "https://a.test/"])
            let popup = try #require(tabs.last?.id)
            #expect(revealed == .browser(popup))
            let layout = try #require(await rig.store.session(rig.session.id)?.effectiveLayout)
            let region = try #require(layout.region(of: .browser(rig.tab)))
            let order = layout.surfaces(in: region).filter { [.browser(rig.tab), .browser(popup), .browser(later)].contains($0) }
            #expect(order == [.browser(rig.tab), .browser(popup), .browser(later)])
        }
    }

    /// #1228: a middle/Cmd-clicked link or the menu's Open Link comes as `background`: a new tab after the opener, never
    /// revealed (the opener stays shown); without it the popup is revealed as before.
    @Test func aBackgroundPopupOpensATabWithoutRevealingIt() async throws {
        try await withRig { rig in
            try await rig.service.navigate(BrowserNavigateParams(tabID: rig.tab, url: "https://a.test/"), origin: .person)
            let events = rig.hub.subscribe()
            rig.emit(BrowserHostEventName.popup, ["url": "https://b.test/", "gesture": "true", "origin": "person", "background": "true"])
            try #require(await rig.until { await rig.store.session(rig.session.id)?.browserTabs?.count == 2 })
            rig.emit(BrowserHostEventName.popup, ["url": "https://c.test/", "gesture": "true", "origin": "person"])
            var revealed: Surface?
            for await sequenced in events {
                if case .layoutRevealed(let params) = sequenced.event { revealed = params.surface; break }
            }
            let tabs = try #require(await rig.store.session(rig.session.id)?.browserTabs)
            #expect(tabs.map(\.url) == ["https://a.test/", "https://b.test/", "https://c.test/"])
            // The first reveal is the foreground popup's: the background one never had one.
            #expect(revealed == .browser(tabs[2].id))
        }
    }

    @Test func anAgentDrivenPagesPopupIsCreatedWithAgentOrigin() async throws {
        try await withRig { rig in
            try await rig.service.navigate(BrowserNavigateParams(tabID: rig.tab, url: "https://a.test/"), origin: .person)
            rig.emit(BrowserHostEventName.popup, ["url": "https://b.test/", "gesture": "true", "origin": "agent"])
            try #require(await rig.until { await rig.store.session(rig.session.id)?.browserTabs?.count == 2 })
            let popup = try #require(await rig.store.session(rig.session.id)?.browserTabs?.last?.id)
            _ = try await rig.service.geometry(BrowserGeometryParams(tabID: popup, w: 800, h: 600))
            let create = try #require(rig.fake.requests(op: BrowserHostOp.tabCreate).last)
            #expect(create.args["id"] == popup.local && create.args["origin"] == "agent")
        }
    }

    @Test func aStatusEventReachesTheViewer() async throws {
        try await withRig { rig in
            try await rig.service.navigate(BrowserNavigateParams(tabID: rig.tab, url: "https://a.test/"), origin: .person)
            let events = rig.hub.subscribe()
            rig.emit(BrowserHostEventName.status, ["url": "https://b.test/"])
            rig.emit(BrowserHostEventName.status, ["url": ""])
            #expect(await viewers(events, count: 2).map(\.kind) == [.status("https://b.test/"), .status("")])
        }
    }

    @Test func aPersonNavigationBeforeTheFirstCreateDropsTheAgentOpenedMark() async throws {
        try await withRig(url: "http://127.0.0.1:8765/") { rig in
            await rig.service.markAgentOpened(rig.tab)
            try await rig.service.navigate(BrowserNavigateParams(tabID: rig.tab, url: "http://127.0.0.1:9/"), origin: .person)
            #expect(rig.fake.requests(op: BrowserHostOp.tabCreate).first?.args["origin"] == "person")
        }
    }

    @Test func navigatingAnUncreatedTabCreatesItOnTheTargetURL() async throws {
        try await withRig(url: "") { rig in
            try await rig.service.navigate(BrowserNavigateParams(tabID: rig.tab, url: "https://b.test/"), origin: .agent)
            let create = try #require(rig.fake.requests(op: BrowserHostOp.tabCreate).first)
            #expect(create.args["url"] == "https://b.test/" && create.args["origin"] == "agent")
            #expect(rig.fake.requests(op: BrowserHostOp.nav).isEmpty)
            #expect(await rig.tabNow()?.agentActive == true)
            // Created: the next navigate is a nav.
            try await rig.service.navigate(BrowserNavigateParams(tabID: rig.tab, url: "https://c.test/"), origin: .agent)
            #expect(rig.fake.requests(op: BrowserHostOp.nav).first?.args == ["url": "https://c.test/", "origin": "agent"])
        }
    }

    @Test func concurrentFirstRequestsShareOneCreate() async throws {
        try await withRig { rig in
            async let first: Void = rig.service.reload(rig.target, origin: .person)
            async let second: Void = rig.service.forward(rig.target, origin: .person)
            _ = try await (first, second)
            #expect(rig.fake.requests(op: BrowserHostOp.tabCreate).count == 1)
        }
    }

    /// The tab closed while the host made its host tab: the request fails and the host tab is destroyed.
    @Test func aTabClosedDuringItsCreateIsDestroyed() async throws {
        try await withRig { rig in
            rig.fake.hang(BrowserHostOp.tabCreate)
            let service = rig.service, target = rig.target
            let request = Task { try await service.reload(target, origin: .person) }
            #expect(await rig.until { rig.fake.requests(op: BrowserHostOp.tabCreate).count == 1 })
            try await rig.store.applyLayout(.closeTab(.browser(rig.tab)), to: rig.session.id)
            rig.answer(BrowserHostOp.tabCreate)
            await expectCode(.notFound) { try await request.value }
            #expect(await rig.until { rig.fake.requests(op: BrowserHostOp.tabDestroy).count == 1 })
            #expect(await rig.service.hostTabCount == 0)
            #expect(rig.fake.requests(op: BrowserHostOp.reload).isEmpty)
        }
    }

    /// The shared create fails: every waiter gets the mapped error, nothing is listed, the next request creates again.
    @Test func aFailedSharedCreateFailsEveryWaiterAndIsRetried() async throws {
        try await withRig { rig in
            rig.fake.hang(BrowserHostOp.tabCreate)
            let service = rig.service, target = rig.target
            let first = Task { try await service.reload(target, origin: .person) }
            #expect(await rig.until { rig.fake.requests(op: BrowserHostOp.tabCreate).count == 1 })
            let second = Task { try await service.forward(target, origin: .person) }
            #expect(await rig.until { await service.createWaiters == 1 })
            rig.answer(BrowserHostOp.tabCreate, ok: false, code: "blocked")
            await expectCode(.invalidRequest) { try await first.value }
            await expectCode(.invalidRequest) { try await second.value }
            #expect(await service.hostTabCount == 0)
            rig.fake.unhang(BrowserHostOp.tabCreate)
            try await service.reload(target, origin: .person)
            #expect(rig.fake.requests(op: BrowserHostOp.tabCreate).count == 2)
            #expect(await service.hostTabCount == 1)
        }
    }

    @Test func theTabLimitFailsEveryWaiterOfTheSharedCreate() async throws {
        try await withRig { rig in
            for index in 1...BrowserHostClient.maxTabs {
                try await rig.client.createTab(id: "other\(index)", url: "https://o.test/", width: 10, height: 10)
            }
            let service = rig.service, target = rig.target
            let first = Task { try await service.reload(target, origin: .person) }
            let second = Task { try await service.forward(target, origin: .person) }
            await expectCode(.browserUnavailable) { try await first.value }
            await expectCode(.browserUnavailable) { try await second.value }
            #expect(await service.hostTabCount == 0)
            try await rig.client.destroyTab(id: "other1")
            try await service.reload(target, origin: .person)
            #expect(await service.hostTabCount == 1)
        }
    }

    /// The request that started the create is cancelled: the create goes on for the request waiting on it.
    @Test func aCancelledFirstCallerLeavesTheSharedCreateToItsWaiters() async throws {
        try await withRig { rig in
            rig.fake.hang(BrowserHostOp.tabCreate)
            let service = rig.service, target = rig.target
            let first = Task { try await service.reload(target, origin: .person) }
            #expect(await rig.until { rig.fake.requests(op: BrowserHostOp.tabCreate).count == 1 })
            let second = Task { try await service.forward(target, origin: .person) }
            #expect(await rig.until { await service.createWaiters == 1 })
            first.cancel()
            rig.answer(BrowserHostOp.tabCreate)
            try await second.value
            _ = try? await first.value
            #expect(rig.fake.requests(op: BrowserHostOp.tabCreate).count == 1)
            #expect(rig.fake.requests(op: BrowserHostOp.forward).count == 1)
            #expect(await service.hostTabCount == 1)
        }
    }

    /// `stop` while a create is in flight: its callers see `browserUnavailable` (not a cancellation), nothing stays listed.
    @Test func stopDuringACreateIsBrowserUnavailable() async throws {
        try await withRig { rig in
            rig.fake.hang(BrowserHostOp.tabCreate)
            let service = rig.service, target = rig.target
            let first = Task { try await service.reload(target, origin: .person) }
            #expect(await rig.until { rig.fake.requests(op: BrowserHostOp.tabCreate).count == 1 })
            let second = Task { try await service.forward(target, origin: .person) }
            #expect(await rig.until { await service.createWaiters == 1 })
            await service.stop()
            await expectCode(.browserUnavailable) { try await first.value }
            await expectCode(.browserUnavailable) { try await second.value }
            #expect(await service.hostTabCount == 0)
        }
    }

    @Test func anAgentsFirstOpCreatesAnAgentTab() async throws {
        try await withRig { rig in
            try await rig.service.reload(rig.target, origin: .agent)
            #expect(rig.fake.requests(op: BrowserHostOp.tabCreate).first?.args["origin"] == "agent")
            #expect(rig.fake.requests(op: BrowserHostOp.reload).first?.args["origin"] == "agent")
        }
    }

    /// Archived, then unarchived and used again while the old host tab's destroy is in flight: the create waits for the
    /// destroy, and the new host tab's live state survives the old one's cleanup.
    @Test func aRecreateWaitsForThePendingDestroy() async throws {
        try await withRig { rig in
            try await rig.service.reload(rig.target, origin: .person)
            rig.fake.hang(BrowserHostOp.tabDestroy)
            try await rig.store.updateSession(rig.session.id) { $0.status = .archived }
            #expect(await rig.until { rig.fake.requests(op: BrowserHostOp.tabDestroy).count == 1 })
            try await rig.store.updateSession(rig.session.id) { $0.status = .idle }
            let service = rig.service, target = rig.target
            let request = Task { try await service.reload(target, origin: .person) }
            #expect(await rig.until { await service.destroyWaiters == 1 }, "the request waits on the destroy")
            #expect(rig.fake.requests(op: BrowserHostOp.tabCreate).count == 1, "no create while the destroy is pending")
            rig.fake.unhang(BrowserHostOp.tabDestroy)
            rig.answer(BrowserHostOp.tabDestroy)
            try await request.value
            #expect(rig.fake.requests(op: BrowserHostOp.tabCreate).count == 2)
            let order = rig.fake.log.filter { $0.hasPrefix(BrowserHostOp.tabCreate) || $0.hasPrefix(BrowserHostOp.tabDestroy) }
            #expect(order == ["\(BrowserHostOp.tabCreate)#1", "\(BrowserHostOp.tabDestroy)#1", "\(BrowserHostOp.tabCreate)#1"])
            rig.emit(BrowserHostEventName.ctx, ["id": "9"])
            #expect(await rig.eventually { $0?.contextID == 9 })
            #expect(await service.hostTabCount == 1)
        }
    }

    /// `stop` while a request waits on a destroy: the request ends `browserUnavailable` without creating anything.
    @Test func stopWhileARecreateWaitsOnADestroyCreatesNothing() async throws {
        try await withRig { rig in
            try await rig.service.reload(rig.target, origin: .person)
            rig.fake.hang(BrowserHostOp.tabDestroy)
            try await rig.store.updateSession(rig.session.id) { $0.status = .archived }
            #expect(await rig.until { rig.fake.requests(op: BrowserHostOp.tabDestroy).count == 1 })
            try await rig.store.updateSession(rig.session.id) { $0.status = .idle }
            let service = rig.service, target = rig.target
            let request = Task { try await service.reload(target, origin: .person) }
            #expect(await rig.until { await service.destroyWaiters == 1 })
            await service.stop()
            await expectCode(.browserUnavailable) { try await request.value }
            #expect(rig.fake.requests(op: BrowserHostOp.tabCreate).count == 1, "no create after stop")
            #expect(await service.hostTabCount == 0)
        }
    }

    // MARK: Validation and error mapping

    @Test func hostileRequestsAreRefusedWithoutAHostTab() async throws {
        try await withRig { rig in
            await expectCode(.invalidRequest) { try await rig.service.navigate(BrowserNavigateParams(tabID: rig.tab, url: "file://server/etc/passwd"), origin: .person) }
            await expectCode(.invalidRequest) { try await rig.service.navigate(BrowserNavigateParams(tabID: rig.tab, url: ""), origin: .person) }
            await expectCode(.invalidRequest) { _ = try await rig.service.geometry(BrowserGeometryParams(tabID: rig.tab, w: 0, h: 10)) }
            await expectCode(.invalidRequest) { _ = try await rig.service.geometry(BrowserGeometryParams(tabID: rig.tab, w: 10, h: 16385)) }
            await expectCode(.invalidRequest) { _ = try await rig.service.geometry(BrowserGeometryParams(tabID: rig.tab, w: 10, h: 10, scale: 5)) }
            await expectCode(.invalidRequest) { try await rig.service.zoom(BrowserZoomParams(tabID: rig.tab, level: 11)) }
            await expectCode(.invalidRequest) { try await rig.service.zoom(BrowserZoomParams(tabID: rig.tab, level: .nan)) }
            await expectCode(.invalidRequest) { try await rig.service.input(BrowserInputParams(tabID: rig.tab, args: ["type": "mouse"])) }
            await expectCode(.notFound) { try await rig.service.reload(BrowserTabTarget(tabID: BrowserTabID(host: Self.host, local: "ghost")), origin: .person) }
            #expect(rig.fake.requests(op: BrowserHostOp.tabCreate).isEmpty)
            #expect(rig.fake.launchCount == 0)
        }
    }

    @Test func hostErrorsMapToWireCodes() {
        let cases: [(any Error, ProtocolError.Code)] = [
            (BrowserHostError.unavailable("not installed"), .browserUnavailable), (BrowserHostError.fused, .browserUnavailable),
            (BrowserHostError.peerRefused, .browserUnavailable),
            (BrowserHostError.tabLimit, .browserUnavailable), (BrowserHostError.unknownTab("x"), .notFound),
            (BrowserHostError.blocked("loopback"), .invalidRequest), (BrowserHostError.host(code: "busy", message: "m"), .invalidRequest),
            (BrowserHostError.host(code: "unknownTab", message: "m"), .notFound), (BrowserHostInputError.notFinite, .invalidRequest)
        ]
        for (error, code) in cases { #expect((BrowserService.wireError(error) as? ProtocolError)?.code == code, "\(error)") }
        let passthrough = ProtocolError(code: .browserTaken, message: "m")
        #expect((BrowserService.wireError(passthrough) as? ProtocolError) == passthrough)
        // #1260: the existing code (no wire addition), a message pointing at the daemon's copy, never "crashing".
        let refused = BrowserService.wireError(BrowserHostError.peerRefused) as? ProtocolError
        #expect(refused == ProtocolError(code: .browserUnavailable,
                                         message: "The browser refused this copy of Percolator's background service: restart Percolator"))
    }

    @Test func noHostInstalledIsBrowserUnavailable() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let paths = PercolatorPaths(root: temp.url)
        try paths.createDirectories()
        let hub = EventHub()
        let store = StateStore(paths: paths, hub: hub)
        let service = BrowserService(store: store, hub: hub, client: nil)
        await service.start()
        await expectCode(.browserUnavailable) {
            try await service.reload(BrowserTabTarget(tabID: BrowserTabID(host: Self.host, local: "b")), origin: .person)
        }
        await service.stop()
    }

    @Test func aTabPastTheHostsLimitIsBrowserUnavailable() async throws {
        try await withRig { rig in
            let limit = BrowserHostClient.maxTabs
            var tabs = [rig.tab]
            for index in 1...limit {
                tabs.append(try await rig.store.openBrowserTab(url: "https://t\(index).test/", region: .side, in: rig.session.id,
                                                               newID: BrowserTabID(host: Self.host, local: "b\(index)")))
            }
            for tab in tabs.prefix(limit) { try await rig.service.reload(BrowserTabTarget(tabID: tab), origin: .person) }
            await expectCode(.browserUnavailable) { try await rig.service.reload(BrowserTabTarget(tabID: tabs[limit]), origin: .person) }
            #expect(await rig.service.hostTabCount == limit)
        }
    }

    @Test func aBlockedNavigationIsInvalidRequest() async throws {
        try await withRig { rig in
            try await rig.service.reload(rig.target, origin: .person)
            rig.fake.reply(for: BrowserHostOp.nav, ok: false, code: "blocked", message: "loopback")
            await expectCode(.invalidRequest) { try await rig.service.navigate(BrowserNavigateParams(tabID: rig.tab, url: "http://localhost:1/"), origin: .agent) }
            #expect(await rig.tabNow()?.agentActive == nil, "a refused agent op doesn't mark the tab")
        }
    }

    // MARK: Geometry, input, zoom

    @Test func geometryAnswersAndStoresTheAppliedViewport() async throws {
        try await withRig { rig in
            rig.fake.reply(for: BrowserHostOp.geometry, ok: true, result: ["w": "798", "h": "600", "backing": "2"])
            let viewport = try await rig.service.geometry(BrowserGeometryParams(tabID: rig.tab, w: 799, h: 600, scale: 2))
            #expect(viewport == BrowserViewport(w: 798, h: 600, scale: 2))
            #expect(rig.fake.requests(op: BrowserHostOp.tabCreate).first?.args["w"] == "799")
            #expect(rig.fake.requests(op: BrowserHostOp.geometry).first?.args == ["w": "799", "h": "600", "scale": "2"])
            #expect(await rig.tabNow()?.viewport == viewport)
        }
    }

    @Test func inputAndZoomSendCanonicalArgs() async throws {
        try await withRig { rig in
            try await rig.service.reload(rig.target, origin: .person)
            try await rig.service.input(BrowserInputParams(tabID: rig.tab, args: ["type": "mouse", "phase": "down", "x": "1.50", "y": "2"]))
            #expect(rig.fake.requests(op: BrowserHostOp.input).first?.args == ["type": "mouse", "phase": "down", "x": "1.5", "y": "2"])
            try await rig.service.zoom(BrowserZoomParams(tabID: rig.tab, level: -1.5))
            #expect(rig.fake.requests(op: BrowserHostOp.zoom).first?.args == ["level": "-1.5"])
        }
    }

    /// Input and zoom act on a loaded page: without a host tab they are refused and make none (geometry may: a pane's
    /// first layout sizes the tab it makes).
    @Test func inputAndZoomWithoutAHostTabAreRefused() async throws {
        try await withRig { rig in
            await expectCode(.invalidRequest) {
                try await rig.service.input(BrowserInputParams(tabID: rig.tab, args: ["type": "mouse", "phase": "move", "x": "1", "y": "1"]))
            }
            await expectCode(.invalidRequest) { try await rig.service.zoom(BrowserZoomParams(tabID: rig.tab, level: 1)) }
            #expect(rig.fake.launchCount == 0, "nothing made")
            #expect(await rig.service.hostTabCount == 0)
            // An unknown tab is still `notFound`.
            await expectCode(.notFound) {
                try await rig.service.zoom(BrowserZoomParams(tabID: BrowserTabID(host: Self.host, local: "ghost"), level: 1))
            }
            // Once loaded, both go through.
            try await rig.service.reload(rig.target, origin: .person)
            try await rig.service.zoom(BrowserZoomParams(tabID: rig.tab, level: 1))
            try await rig.service.input(BrowserInputParams(tabID: rig.tab, args: ["type": "mouse", "phase": "move", "x": "1", "y": "1"]))
            #expect(rig.fake.requests(op: BrowserHostOp.zoom).count == 1 && rig.fake.requests(op: BrowserHostOp.input).count == 1)
        }
    }

    /// A pane's layout (geometry) or zoom is no person driving the page: the agent keeps the tab, no `browserTaken`.
    @Test func geometryAndZoomLeaveTheAgentInCharge() async throws {
        try await withRig { rig in
            try await rig.service.reload(rig.target, origin: .agent)
            #expect(await rig.tabNow()?.agentActive == true)
            _ = try await rig.service.geometry(BrowserGeometryParams(tabID: rig.tab, w: 800, h: 600))
            try await rig.service.zoom(BrowserZoomParams(tabID: rig.tab, level: 2))
            #expect(await rig.tabNow()?.agentActive == true)
            try await rig.service.back(rig.target, origin: .agent)
            #expect(rig.fake.requests(op: BrowserHostOp.back).count == 1, "no browserTaken")
            #expect(await rig.tabNow()?.agentActive == true)
        }
    }

    /// A ctx event's backing scale (window moved to another screen) updates a known viewport; no viewport, none made; a
    /// bad scale is ignored.
    @Test func aCtxScaleUpdatesTheViewport() async throws {
        try await withRig { rig in
            try await rig.service.reload(rig.target, origin: .person)
            rig.emit(BrowserHostEventName.ctx, ["id": "3", "scale": "2"])
            #expect(await rig.eventually { $0?.contextID == 3 })
            #expect(await rig.tabNow()?.viewport == nil)
            rig.fake.reply(for: BrowserHostOp.geometry, ok: true, result: ["w": "800", "h": "600", "backing": "1"])
            _ = try await rig.service.geometry(BrowserGeometryParams(tabID: rig.tab, w: 800, h: 600))
            rig.emit(BrowserHostEventName.ctx, ["id": "4", "scale": "2"])
            #expect(await rig.eventually { $0?.contextID == 4 })
            #expect(await rig.tabNow()?.viewport == BrowserViewport(w: 800, h: 600, scale: 2))
            rig.emit(BrowserHostEventName.ctx, ["id": "5", "scale": "nan"])
            rig.emit(BrowserHostEventName.ctx, ["id": "6", "scale": "9"])
            #expect(await rig.eventually { $0?.contextID == 6 })
            #expect(await rig.tabNow()?.viewport?.scale == 2)
        }
    }

    // MARK: Control

    /// #323: focus follows the viewer's key window (the agent keeps the tab); text is the person typing (takes it over).
    @Test func focusLeavesTheAgentInChargeAndTextTakesOver() async throws {
        try await withRig { rig in
            try await rig.service.reload(rig.target, origin: .agent)
            try await rig.service.input(BrowserInputParams(tabID: rig.tab, args: BrowserHostInput.focus(true).args()))
            #expect(rig.fake.requests(op: BrowserHostOp.input).first?.args == ["type": "focus", "on": "true"])
            #expect(await rig.tabNow()?.agentActive == true)
            // #373: a modifier alone (⌘ on the way to ⌘Tab, a Caps Lock toggle, the ups before a blur) drives nothing.
            for modifier in [BrowserHostInput.key(try .init(down: true, code: 0x37, mods: 8)), .key(try .init(down: false, code: 0x37)),
                             .key(try .init(down: true, code: 0x39, mods: 16))] {
                try await rig.service.input(BrowserInputParams(tabID: rig.tab, args: modifier.args()))
            }
            #expect(rig.fake.requests(op: BrowserHostOp.input).count == 4, "the modifiers reach the page")
            #expect(await rig.tabNow()?.agentActive == true)
            let text = BrowserHostInput.text(try .init(calls: #"[{"op":"insert","s":"a","r":[-1,0]}]"#))
            try await rig.service.input(BrowserInputParams(tabID: rig.tab, args: text.args()))
            #expect(await rig.tabNow()?.agentActive == false)
            await expectCode(.browserTaken) { try await rig.service.back(rig.target, origin: .agent) }
            // Malformed text/focus never reach the host.
            let sent = rig.fake.requests(op: BrowserHostOp.input).count
            await expectCode(.invalidRequest) {
                try await rig.service.input(BrowserInputParams(tabID: rig.tab, args: ["type": "focus", "on": "maybe"]))
            }
            await expectCode(.invalidRequest) { try await rig.service.input(BrowserInputParams(tabID: rig.tab, args: ["type": "text"])) }
            #expect(rig.fake.requests(op: BrowserHostOp.input).count == sent)
        }
    }

    /// #345: a pinch is forwarded to the host as its canonical args and takes the tab over like other person input; a
    /// malformed one is refused with `invalidRequest` and sends nothing.
    @Test func magnifyReachesTheHostAndMalformedMagnifyDoesNot() async throws {
        try await withRig { rig in
            try await rig.service.reload(rig.target, origin: .person)
            let pinch = BrowserHostInput.magnify(try .init(x: 10.5, y: 4, magnification: -0.25, phase: .change, mods: 8))
            try await rig.service.input(BrowserInputParams(tabID: rig.tab, args: pinch.args()))
            #expect(rig.fake.requests(op: BrowserHostOp.input).last?.args == pinch.args())
            let sent = rig.fake.requests(op: BrowserHostOp.input).count
            let ok = ["type": "magnify", "phase": "change", "x": "1", "y": "2", "magnification": "0.1"]
            let bad: [[String: String]] = [
                ok.merging(["magnification": "nan"]) { $1 }, ok.merging(["magnification": "11.0"]) { $1 },
                ok.merging(["magnification": "-1"]) { $1 }, ok.merging(["phase": "none"]) { $1 }, ok.merging(["extra": "1"]) { $1 },
                ok.filter { $0.key != "magnification" }, ok.merging(["x": "-1"]) { $1 },
            ]
            for args in bad {
                await expectCode(.invalidRequest) { try await rig.service.input(BrowserInputParams(tabID: rig.tab, args: args)) }
            }
            #expect(rig.fake.requests(op: BrowserHostOp.input).count == sent)
        }
    }

    @Test func aPersonTakesOverAndTheAgentsNextCallFailsOnce() async throws {
        try await withRig { rig in
            try await rig.service.reload(rig.target, origin: .agent)
            #expect(await rig.tabNow()?.agentActive == true)
            try await rig.service.input(BrowserInputParams(tabID: rig.tab, args: ["type": "mouse", "phase": "down", "x": "1", "y": "1"]))
            #expect(await rig.tabNow()?.agentActive == false)
            let backsBefore = rig.fake.requests(op: BrowserHostOp.back).count
            await expectCode(.browserTaken) { try await rig.service.back(rig.target, origin: .agent) }
            #expect(rig.fake.requests(op: BrowserHostOp.back).count == backsBefore, "a refused agent op sends nothing")
            // Re-read the page and retry: allowed again.
            try await rig.service.back(rig.target, origin: .agent)
            #expect(await rig.tabNow()?.agentActive == true)
        }
    }

    /// A person takes over while an agent op is in flight: the op finishing doesn't hand the tab back to the agent.
    @Test func aTakeoverDuringAnAgentOpSticks() async throws {
        try await withRig { rig in
            try await rig.service.reload(rig.target, origin: .agent)
            #expect(await rig.tabNow()?.agentActive == true)
            rig.fake.hang(BrowserHostOp.reload)
            let service = rig.service, target = rig.target
            let agentOp = Task { try await service.reload(target, origin: .agent) }
            #expect(await rig.until { rig.fake.requests(op: BrowserHostOp.reload).count == 2 })
            try await service.input(BrowserInputParams(tabID: rig.tab, args: ["type": "mouse", "phase": "down", "x": "1", "y": "1"]))
            #expect(await rig.tabNow()?.agentActive == false)
            rig.fake.unhang(BrowserHostOp.reload)
            rig.answer(BrowserHostOp.reload)
            try await agentOp.value
            #expect(await rig.tabNow()?.agentActive == false, "still the person's")
            await expectCode(.browserTaken) { try await service.back(target, origin: .agent) }
        }
    }

    /// A takeover during an agent op, then a second agent op that gets its `browserTaken`: the first op finishing still
    /// leaves the tab the person's (the second op's refusal ended the takeover's one-shot, not the takeover).
    @Test func aTakeoverStaysAfterALaterAgentOpWasRefused() async throws {
        try await withRig { rig in
            try await rig.service.reload(rig.target, origin: .agent)
            rig.fake.hang(BrowserHostOp.reload)
            let service = rig.service, target = rig.target
            let agentOp = Task { try await service.reload(target, origin: .agent) }
            #expect(await rig.until { rig.fake.requests(op: BrowserHostOp.reload).count == 2 })
            try await service.control(target)
            await expectCode(.browserTaken) { try await service.back(target, origin: .agent) }
            rig.fake.unhang(BrowserHostOp.reload)
            rig.answer(BrowserHostOp.reload)
            try await agentOp.value
            #expect(await rig.tabNow()?.agentActive == false, "still the person's")
            // The agent's next op (after re-reading the page) is its own again.
            try await service.back(target, origin: .agent)
            #expect(await rig.tabNow()?.agentActive == true)
        }
    }

    @Test func controlTakesOverWithoutTouchingTheHost() async throws {
        try await withRig { rig in
            try await rig.service.navigate(BrowserNavigateParams(tabID: rig.tab, url: "https://b.test/"), origin: .agent)
            let sent = rig.fake.requests.count
            try await rig.service.control(rig.target)
            #expect(rig.fake.requests.count == sent)
            #expect(await rig.tabNow()?.agentActive == false)
            await expectCode(.browserTaken) { try await rig.service.reload(rig.target, origin: .agent) }
            // A person op without an agent in charge takes nothing over.
            try await rig.service.reload(rig.target, origin: .person)
            try await rig.service.reload(rig.target, origin: .agent)
        }
    }

    // MARK: Event folding

    @Test func hostEventsFoldIntoTheStore() async throws {
        try await withRig { rig in
            try await rig.service.reload(rig.target, origin: .person)
            rig.emit(BrowserHostEventName.loading, ["loading": "true", "back": "true", "forward": "false"])
            #expect(await rig.eventually { $0?.loading == true && $0?.canGoBack == true && $0?.canGoForward == false })
            rig.emit(BrowserHostEventName.ctx, ["id": "77", "scale": "2"])
            #expect(await rig.eventually { $0?.contextID == 77 })
            rig.emit(BrowserHostEventName.url, ["url": "https://a.test/next"])
            #expect(await rig.eventually { $0?.url == "https://a.test/next" && $0?.title == nil })
            rig.emit(BrowserHostEventName.title, ["title": "Next"])
            #expect(await rig.eventually { $0?.title == "Next" })
            // Not http(s) / garbage: ignored.
            rig.emit(BrowserHostEventName.url, ["url": "about:blank"])
            rig.emit(BrowserHostEventName.ctx, ["id": "not-a-number"])
            rig.fake.emit(BrowserHostEvent(event: BrowserHostEventName.loading, tab: "unknown-tab", data: ["loading": "true"]))
            rig.emit(BrowserHostEventName.title, ["title": "Still"])
            #expect(await rig.eventually { $0?.title == "Still" })
            #expect(await rig.tabNow()?.url == "https://a.test/next")
            #expect(await rig.tabNow()?.contextID == nil, "a malformed ctx clears the id")
        }
    }

    @Test func aFaviconReportFoldsIntoTheStoredTabAndAnEmptyOneClearsIt() async throws {
        try await withRig { rig in
            try await rig.service.reload(rig.target, origin: .person)
            rig.emit(BrowserHostEventName.url, ["url": "https://a.test/page"])
            #expect(await rig.eventually { $0?.url == "https://a.test/page" })
            let png = BrowserTabsTests.png
            rig.emit(BrowserHostEventName.favicon, ["url": "https://a.test/page", "png": png.base64EncodedString()])
            #expect(await rig.eventually { $0?.favicon == png })
            // Malformed reports change nothing: not base64, not a PNG, no url, another origin's page.
            rig.emit(BrowserHostEventName.favicon, ["url": "https://a.test/page", "png": "%%%"])
            rig.emit(BrowserHostEventName.favicon, ["url": "https://a.test/page", "png": Data("GIF89a".utf8).base64EncodedString()])
            rig.emit(BrowserHostEventName.favicon, ["png": ""])
            rig.emit(BrowserHostEventName.favicon, ["url": "https://b.test/", "png": ""])
            rig.emit(BrowserHostEventName.title, ["title": "Barrier"])
            #expect(await rig.eventually { $0?.title == "Barrier" })
            #expect(await rig.tabNow()?.favicon == png)
            rig.emit(BrowserHostEventName.favicon, ["url": "https://a.test/other", "png": ""])
            #expect(await rig.eventually { $0?.favicon == nil })
            // A commit to another origin drops it too.
            rig.emit(BrowserHostEventName.favicon, ["url": "https://a.test/page", "png": png.base64EncodedString()])
            #expect(await rig.eventually { $0?.favicon == png })
            rig.emit(BrowserHostEventName.url, ["url": "https://b.test/"])
            #expect(await rig.eventually { $0?.url == "https://b.test/" && $0?.favicon == nil })
        }
    }

    @Test func aCrashedTabClearsItsContextAndADroppedOneIsForgotten() async throws {
        try await withRig { rig in
            try await rig.service.reload(rig.target, origin: .person)
            rig.emit(BrowserHostEventName.ctx, ["id": "5"])
            rig.emit(BrowserHostEventName.loading, ["loading": "true", "back": "false", "forward": "false"])
            #expect(await rig.eventually { $0?.contextID == 5 })
            rig.emit(BrowserHostEventName.tabCrashed, ["status": "crashed", "code": "1"])
            #expect(await rig.eventually { $0?.contextID == nil && $0?.loading == nil })
            rig.emit(BrowserHostEventName.ctx, ["id": "6"])
            #expect(await rig.eventually { $0?.contextID == 6 })
            // A relaunched host refuses the replay: the client drops the tab and synthesizes `tab.dropped`.
            rig.fake.refuseTabCreate(rig.tab.local, code: "blocked")
            rig.fake.crash()
            #expect(await rig.until { await rig.client.status == .restarting })
            try? await rig.service.reload(rig.target, origin: .person) // relaunch + refused replay
            #expect(await rig.until { await rig.service.hostTabCount == 0 })
            #expect(await rig.eventually { $0?.live == BrowserLiveState.none })
            // Forgotten on both sides: the next request creates the host tab again.
            rig.fake.allowTabCreate(rig.tab.local)
            let creates = rig.fake.requests(op: BrowserHostOp.tabCreate).count
            try await rig.service.reload(rig.target, origin: .person)
            #expect(rig.fake.requests(op: BrowserHostOp.tabCreate).count == creates + 1)
        }
    }

    /// The host crashed and came back (the client replays the tab): stale context ids go until the new host reports.
    @Test func aHostRestartClearsStaleContextIDs() async throws {
        try await withRig { rig in
            try await rig.service.reload(rig.target, origin: .person)
            rig.emit(BrowserHostEventName.ctx, ["id": "5"])
            #expect(await rig.eventually { $0?.contextID == 5 })
            rig.fake.crash()
            #expect(await rig.until { await rig.client.status == .restarting })
            try await rig.service.reload(rig.target, origin: .person) // relaunch + replay, then reload
            #expect(rig.fake.launchCount == 2)
            #expect(await rig.eventually { $0?.contextID == nil })
            rig.fake.emit(BrowserHostEvent(event: BrowserHostEventName.ctx, tab: rig.tab.local, data: ["id": "6"]), launch: 2)
            #expect(await rig.eventually { $0?.contextID == 6 })
        }
    }

    /// The host crashed and nothing relaunched it (no request; fused after a second crash): the dead host's context ids
    /// and loading state go at once (`host.lost`), without waiting for a `ready` that may never come.
    @Test func aLostHostClearsContextIDsWithoutARelaunch() async throws {
        try await withRig { rig in
            try await rig.service.reload(rig.target, origin: .person)
            rig.emit(BrowserHostEventName.ctx, ["id": "5"])
            rig.emit(BrowserHostEventName.loading, ["loading": "true", "back": "false", "forward": "false"])
            #expect(await rig.eventually { $0?.contextID == 5 && $0?.loading == true })
            rig.fake.crash()
            #expect(await rig.eventually { $0?.contextID == nil && $0?.loading == nil })
            #expect(rig.fake.launchCount == 1, "nothing relaunched")
            // Fused: same.
            #expect(await rig.until { await rig.client.status == .restarting })
            try await rig.service.reload(rig.target, origin: .person)
            rig.fake.emit(BrowserHostEvent(event: BrowserHostEventName.ctx, tab: rig.tab.local, data: ["id": "6"]), launch: 2)
            #expect(await rig.eventually { $0?.contextID == 6 })
            rig.fake.crash()
            #expect(await rig.until { await rig.client.status == .fused })
            #expect(await rig.eventually { $0?.contextID == nil })
        }
    }

    // MARK: Viewer events (#323)

    @Test func cursorTextAndUnhandledKeysArePublishedForTheViewer() async throws {
        try await withRig { rig in
            try await rig.service.reload(rig.target, origin: .person)
            rig.emit(BrowserHostEventName.ctx, ["id": "5"])
            #expect(await rig.eventually { $0?.contextID == 5 })
            let events = rig.hub.subscribe()
            // Ignored: an unknown tab, malformed payloads.
            rig.fake.emit(BrowserHostEvent(event: BrowserHostEventName.cursor, tab: "ghost", data: ["type": "1"]))
            rig.emit(BrowserHostEventName.cursor, ["type": "x"])
            rig.emit(BrowserHostEventName.text, ["sel": "1,0", "marked": "-1,0", "rect": "1,2,3"])
            rig.emit(BrowserHostEventName.keyUnhandled, ["code": "12", "chars": "q", "mods": "99"])
            rig.emit(BrowserHostEventName.cursor, ["type": "2"])
            rig.emit(BrowserHostEventName.text, ["sel": "3,0", "marked": "-1,0", "rect": "10,20,1,18"])
            rig.emit(BrowserHostEventName.keyUnhandled, ["code": "12", "chars": "q", "mods": "8"])
            let seen = await viewers(events, count: 3)
            #expect(seen.map(\.kind) == [
                .cursor(2),
                .caret(BrowserCaret(x: 10, y: 20, w: 1, h: 18, sel: BrowserTextRange(location: 3, length: 0))),
                .keyUnhandled(BrowserHostKeyUnhandled(code: 12, chars: "q", mods: 8)),
            ])
            #expect(seen.allSatisfy { $0.sessionID == rig.session.id && $0.tabID == rig.tab })
            #expect(await rig.tabNow()?.contextID == 5, "viewer events never touch tab state")
        }
    }

    /// A forgotten tab's late viewer events are dropped (its host id no longer maps): the next one published is the other tab's.
    @Test func aClosedTabsViewerEventsAreDropped() async throws {
        try await withRig { rig in
            let second = try await rig.store.openBrowserTab(url: "https://b.test/", region: .side, in: rig.session.id,
                                                            newID: BrowserTabID(host: Self.host, local: "c"))
            try await rig.service.reload(rig.target, origin: .person)
            try await rig.service.reload(BrowserTabTarget(tabID: second), origin: .person)
            try await rig.store.applyLayout(.closeTab(.browser(rig.tab)), to: rig.session.id)
            #expect(await rig.until { await rig.service.hostTabCount == 1 })
            let events = rig.hub.subscribe()
            rig.emit(BrowserHostEventName.cursor, ["type": "1"])
            rig.fake.emit(BrowserHostEvent(event: BrowserHostEventName.cursor, tab: second.local, data: ["type": "3"]))
            let seen = await viewers(events, count: 1)
            #expect(seen.map(\.tabID) == [second] && seen.first?.kind == .cursor(3))
        }
    }

    /// A tab whose host-side create is still in flight has no viewer yet: its viewer events are dropped, later ones flow.
    @Test func viewerEventsDuringAnInFlightCreateAreDropped() async throws {
        try await withRig { rig in
            let events = rig.hub.subscribe()
            rig.fake.hang(BrowserHostOp.tabCreate)
            let create = Task { try await rig.service.reload(rig.target, origin: .person) }
            #expect(await rig.until { rig.fake.requests(op: BrowserHostOp.tabCreate).count == 1 })
            rig.emit(BrowserHostEventName.cursor, ["type": "1"])
            // Events fold in order: once this `loading` (listed via `byHostID`) is in the store, the cursor was handled
            // while the create was still in flight.
            rig.emit(BrowserHostEventName.loading, ["loading": "true", "back": "false", "forward": "false"])
            #expect(await rig.eventually { $0?.loading == true })
            rig.answer(BrowserHostOp.tabCreate)
            try await create.value
            #expect(await rig.service.hostTabCount == 1)
            rig.emit(BrowserHostEventName.cursor, ["type": "2"])
            let seen = await viewers(events, count: 1)
            #expect(seen.map(\.kind) == [.cursor(2)])
        }
    }

    /// After `tab.crashed` (and a lost host) a tab's viewer events are stale until its next `ctx`.
    @Test func viewerEventsAfterACrashAreDroppedUntilTheLayerIsLiveAgain() async throws {
        try await withRig { rig in
            try await rig.service.reload(rig.target, origin: .person)
            rig.emit(BrowserHostEventName.ctx, ["id": "5"])
            #expect(await rig.eventually { $0?.contextID == 5 })
            let events = rig.hub.subscribe()
            rig.emit(BrowserHostEventName.tabCrashed, ["status": "crashed"])
            #expect(await rig.eventually { $0?.contextID == nil })
            rig.emit(BrowserHostEventName.cursor, ["type": "1"])
            rig.emit(BrowserHostEventName.ctx, ["id": "6"])
            #expect(await rig.eventually { $0?.contextID == 6 })
            rig.emit(BrowserHostEventName.cursor, ["type": "2"])
            let seen = await viewers(events, count: 1)
            #expect(seen.map(\.kind) == [.cursor(2)], "the cursor sent while crashed never arrived")
            // A lost host: same.
            rig.fake.crash()
            #expect(await rig.until { await rig.client.status == .restarting })
            try await rig.service.reload(rig.target, origin: .person)
            func emit(_ name: String, _ data: [String: String]) {
                rig.fake.emit(BrowserHostEvent(event: name, tab: rig.tab.local, data: data), launch: 2)
            }
            emit(BrowserHostEventName.cursor, ["type": "3"])
            emit(BrowserHostEventName.ctx, ["id": "7"])
            #expect(await rig.eventually { $0?.contextID == 7 })
            emit(BrowserHostEventName.cursor, ["type": "4"])
            let after = await viewers(events, count: 1)
            #expect(after.map(\.kind) == [.cursor(4)])
        }
    }

    @Test func geometryForwardsTheScreenOriginAndWindow() async throws {
        try await withRig { rig in
            rig.fake.reply(for: BrowserHostOp.geometry, ok: true, result: ["w": "800", "h": "600", "backing": "2"])
            _ = try await rig.service.geometry(BrowserGeometryParams(tabID: rig.tab, w: 800, h: 600, scale: 2, x: 120.5, y: -40, below: 77))
            #expect(rig.fake.requests(op: BrowserHostOp.geometry).first?.args
                == ["w": "800", "h": "600", "scale": "2", "x": "120.5", "y": "-40", "below": "77"])
        }
    }

    @Test func badOriginsAndWindowsAreRefusedBeforeTheHost() async throws {
        try await withRig { rig in
            let bad: [BrowserGeometryParams] = [
                BrowserGeometryParams(tabID: rig.tab, w: 8, h: 6, x: 1),
                BrowserGeometryParams(tabID: rig.tab, w: 8, h: 6, y: 1),
                BrowserGeometryParams(tabID: rig.tab, w: 8, h: 6, x: .nan, y: 1),
                BrowserGeometryParams(tabID: rig.tab, w: 8, h: 6, x: .infinity, y: 1),
                BrowserGeometryParams(tabID: rig.tab, w: 8, h: 6, x: 1, y: -1_000_001),
                BrowserGeometryParams(tabID: rig.tab, w: 8, h: 6, below: 0),
                BrowserGeometryParams(tabID: rig.tab, w: 8, h: 6, below: -3),
                BrowserGeometryParams(tabID: rig.tab, w: 8, h: 6, below: Int(Int32.max) + 1),
            ]
            for params in bad { await expectCode(.invalidRequest) { _ = try await rig.service.geometry(params) } }
            #expect(rig.fake.launchCount == 0, "nothing reached the host")
            _ = try await rig.service.geometry(BrowserGeometryParams(tabID: rig.tab, w: 8, h: 6, x: -1_000_000, y: 1_000_000, below: Int(Int32.max)))
            #expect(rig.fake.requests(op: BrowserHostOp.geometry).first?.args["below"] == "2147483647")
        }
    }

    // MARK: Cleanup

    /// A stale `session.upserted` (published before a tab was opened, handled after it got its host tab because the
    /// follow was held in a destroy) never destroys that tab: the store decides.
    @Test func aStaleUpsertKeepsATabMadeSince() async throws {
        try await withRig { rig in
            let marker = try await rig.store.openBrowserTab(url: "https://m.test/", region: .side, in: rig.session.id,
                                                            newID: BrowserTabID(host: Self.host, local: "m"))
            try await rig.service.reload(rig.target, origin: .person)
            try await rig.service.reload(BrowserTabTarget(tabID: marker), origin: .person)
            let stale = try #require(await rig.store.session(rig.session.id))
            rig.fake.hang(BrowserHostOp.tabDestroy)
            try await rig.store.applyLayout(.closeTab(.browser(rig.tab)), to: rig.session.id)
            #expect(await rig.until { rig.fake.requests(op: BrowserHostOp.tabDestroy).count == 1 }, "the follow is held here")
            rig.hub.publish(.sessionUpserted(stale))
            let fresh = try await rig.store.openBrowserTab(url: "https://f.test/", region: .side, in: rig.session.id,
                                                           newID: BrowserTabID(host: Self.host, local: "f"))
            try await rig.service.navigate(BrowserNavigateParams(tabID: fresh, url: "https://f2.test/"), origin: .person)
            rig.fake.emit(BrowserHostEvent(event: BrowserHostEventName.ctx, tab: fresh.local, data: ["id": "8"]))
            // Closing the marker after: once its destroy is seen, the follow handled the stale upsert.
            try await rig.store.applyLayout(.closeTab(.browser(marker)), to: rig.session.id)
            rig.fake.unhang(BrowserHostOp.tabDestroy)
            rig.answer(BrowserHostOp.tabDestroy)
            #expect(await rig.until { rig.fake.requests(op: BrowserHostOp.tabDestroy).map(\.tab) == [rig.tab.local, marker.local] })
            #expect(await rig.service.hostTabCount == 1, "the fresh tab's host tab survives")
            let store = rig.store, session = rig.session.id
            #expect(await rig.until { await store.session(session)?.browserTabs?.first { $0.id == fresh }?.contextID == 8 }, "and its live state")
            #expect(rig.fake.requests(op: BrowserHostOp.tabDestroy).allSatisfy { $0.tab != fresh.local })
        }
    }

    /// A stale archived `session.upserted` handled after an unarchive neither clears live state nor destroys host tabs.
    @Test func aStaleArchivedUpsertAfterAnUnarchiveChangesNothing() async throws {
        try await withRig { rig in
            let marker = try await rig.store.openBrowserTab(url: "https://m.test/", region: .side, in: rig.session.id,
                                                            newID: BrowserTabID(host: Self.host, local: "m"))
            try await rig.service.reload(rig.target, origin: .person)
            try await rig.service.reload(BrowserTabTarget(tabID: marker), origin: .person)
            rig.emit(BrowserHostEventName.ctx, ["id": "5"])
            #expect(await rig.eventually { $0?.contextID == 5 })
            var archived = try #require(await rig.store.session(rig.session.id))
            archived.status = .archived
            rig.hub.publish(.sessionUpserted(archived))
            try await rig.store.applyLayout(.closeTab(.browser(marker)), to: rig.session.id)
            #expect(await rig.until { rig.fake.requests(op: BrowserHostOp.tabDestroy).map(\.tab) == [marker.local] })
            #expect(await rig.service.hostTabCount == 1)
            #expect(await rig.tabNow()?.contextID == 5, "live state kept")
        }
    }

    @Test func closingTheTabDestroysItsHostTab() async throws {
        try await withRig { rig in
            try await rig.service.reload(rig.target, origin: .person)
            try await rig.store.applyLayout(.closeTab(.browser(rig.tab)), to: rig.session.id)
            #expect(await rig.until { !rig.fake.requests(op: BrowserHostOp.tabDestroy).isEmpty })
            #expect(rig.fake.requests(op: BrowserHostOp.tabDestroy).first?.tab == rig.tab.local)
            #expect(await rig.until { await rig.service.hostTabCount == 0 })
        }
    }

    @Test func archivingOrRemovingTheSessionDropsItsHostTabsAndLiveState() async throws {
        try await withRig { rig in
            try await rig.service.reload(rig.target, origin: .person)
            rig.emit(BrowserHostEventName.ctx, ["id": "5"])
            #expect(await rig.eventually { $0?.contextID == 5 })
            try await rig.store.updateSession(rig.session.id) { $0.status = .archived }
            #expect(await rig.eventually { $0?.live == BrowserLiveState.none })
            #expect(await rig.until { await rig.service.hostTabCount == 0 })
            #expect(await rig.until { rig.fake.requests(op: BrowserHostOp.tabDestroy).count == 1 })
            // An archived session's tab is refused (the store refuses live state; no host tab is made).
            await expectCode(.invalidRequest) { try await rig.service.reload(rig.target, origin: .person) }
            #expect(rig.fake.requests(op: BrowserHostOp.tabCreate).count == 1)
        }
    }

    @Test func projectRemovalDropsItsHostTabs() async throws {
        try await withRig { rig in
            try await rig.service.reload(rig.target, origin: .person)
            try await rig.store.removeProject(rig.session.projectID)
            #expect(await rig.until { await rig.service.hostTabCount == 0 })
            #expect(await rig.until { rig.fake.requests(op: BrowserHostOp.tabDestroy).count == 1 })
        }
    }

    /// #667: a session removed (its create failed) drops its host tabs like a removed project.
    @Test func sessionRemovalDropsItsHostTabs() async throws {
        try await withRig { rig in
            try await rig.service.reload(rig.target, origin: .person)
            try await rig.store.removeSession(rig.session.id)
            #expect(await rig.until { await rig.service.hostTabCount == 0 })
            #expect(await rig.until { rig.fake.requests(op: BrowserHostOp.tabDestroy).count == 1 })
        }
    }

    /// The hub cut the service off (a slow subscriber): it subscribes again, reconciles what it missed and keeps following.
    @Test func aHubOverflowResubscribesAndReconciles() async throws {
        try await withRig(hubCapacity: 1) { rig in
            let second = try await rig.store.openBrowserTab(url: "https://two.test/", region: .side, in: rig.session.id,
                                                            newID: BrowserTabID(host: Self.host, local: "b2"))
            try await rig.service.reload(rig.target, origin: .person)
            try await rig.service.reload(BrowserTabTarget(tabID: second), origin: .person)
            let before = await rig.service.hubSubscriptions
            for _ in 0..<20_000 { rig.hub.publish(.accountsUpdated([])) }
            #expect(await rig.until { await rig.service.hubSubscriptions > before }, "the cut-off subscription was replaced")
            try await rig.store.applyLayout(.closeTab(.browser(rig.tab)), to: rig.session.id)
            #expect(await rig.until { rig.fake.requests(op: BrowserHostOp.tabDestroy).map(\.tab) == [rig.tab.local] })
            // Still following after the overflow.
            try await rig.store.applyLayout(.closeTab(.browser(second)), to: rig.session.id)
            #expect(await rig.until { await rig.service.hostTabCount == 0 })
            // `hostTabCount` drops before the destroy is written (`forget`): wait for the write.
            #expect(await rig.until { rig.fake.requests(op: BrowserHostOp.tabDestroy).count == 2 })
        }
    }

    /// A close published while the service's subscription is cut off (its follow is held in a destroy, the burst
    /// overflows it) never reaches the service as an event: only the reconcile after the resubscribe destroys that tab.
    @Test func aCloseLostInAnOverflowIsReconciled() async throws {
        try await withRig(hubCapacity: 1) { rig in
            let second = try await rig.store.openBrowserTab(url: "https://two.test/", region: .side, in: rig.session.id,
                                                            newID: BrowserTabID(host: Self.host, local: "b2"))
            try await rig.service.reload(rig.target, origin: .person)
            try await rig.service.reload(BrowserTabTarget(tabID: second), origin: .person)
            rig.fake.hang(BrowserHostOp.tabDestroy)
            try await rig.store.applyLayout(.closeTab(.browser(rig.tab)), to: rig.session.id)
            #expect(await rig.until { rig.fake.requests(op: BrowserHostOp.tabDestroy).count == 1 }, "the follow is held here")
            let before = await rig.service.hubSubscriptions
            for _ in 0..<100 { rig.hub.publish(.accountsUpdated([])) }
            try await rig.store.applyLayout(.closeTab(.browser(second)), to: rig.session.id)
            rig.fake.unhang(BrowserHostOp.tabDestroy)
            rig.answer(BrowserHostOp.tabDestroy)
            #expect(await rig.until { rig.fake.requests(op: BrowserHostOp.tabDestroy).map(\.tab) == [rig.tab.local, second.local] })
            #expect(await rig.until { await rig.service.hostTabCount == 0 })
            // Bounded wait: under load an earlier overflow can make the reconcile that destroys both run before this
            // overflow's resubscribe.
            #expect(await rig.until { await rig.service.hubSubscriptions > before }, "resubscribed after the overflow")
        }
    }

    @Test func stopStopsTheHostAndRefusesLaterRequests() async throws {
        try await withRig { rig in
            try await rig.service.reload(rig.target, origin: .person)
            await rig.service.stop()
            #expect(rig.fake.terminations.count == 1)
            await expectCode(.browserUnavailable) { try await rig.service.reload(rig.target, origin: .person) }
        }
    }
}
