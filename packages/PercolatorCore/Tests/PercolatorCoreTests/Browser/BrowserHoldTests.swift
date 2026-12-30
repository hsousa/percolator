import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// The person holding a browser tab (#1680, `BrowserTab.held`): agents read it but don't act on it until it is handed back.
@Suite(.timeLimit(.minutes(1))) struct BrowserHoldTests {
    typealias Rig = BrowserRequestRoutingTests.Rig

    private func withRig(_ body: (Rig) async throws -> Void) async throws {
        let rig = try await Rig.make()
        rig.fake.reply(for: BrowserHostOp.cdp, ok: true, result: ["m": #"{"result":{}}"#])
        do {
            try await body(rig)
        } catch {
            await rig.teardown()
            throw error
        }
        await rig.teardown()
    }

    private func tab(_ rig: Rig) async -> BrowserTab? {
        await rig.f.store.session(rig.session.id)?.browserTabs?.first { $0.id == rig.tab }
    }

    private func nobodyDrives(_ rig: Rig) async -> Bool {
        let tab = await tab(rig)
        return tab?.driver == nil && tab?.agentActive == false
    }

    private static func setHeld(_ tab: BrowserTabID, _ held: Bool) -> Request {
        .browserSetHeld(BrowserSetHeldParams(tabID: tab, held: held))
    }

    private static func cdp(_ tab: BrowserTabID, _ method: String, reads: Bool? = nil) -> Request {
        .browserCdp(BrowserCdpParams(tabID: tab, method: method, reads: reads))
    }

    private static func acts(_ rig: Rig) -> [Request] {
        [.browserNavigate(BrowserNavigateParams(tabID: rig.tab, url: "https://b.test/")), .browserReload(rig.target), .browserBack(rig.target),
         .browserForward(rig.target), cdp(rig.tab, "Input.dispatchMouseEvent"), cdp(rig.tab, "Input.dispatchKeyEvent"),
         cdp(rig.tab, "Input.insertText"), cdp(rig.tab, "Runtime.evaluate"), cdp(rig.tab, "Runtime.callFunctionOn"),
         // The mark is for scripts: input is input whatever the call says.
         cdp(rig.tab, "Input.dispatchMouseEvent", reads: true)]
    }

    private func code(_ response: Response) -> ProtocolError.Code? {
        if case .failure(let error) = response { error.code } else { nil }
    }

    private func setTurn(_ turn: AgentTurnState?, _ rig: Rig) async throws {
        try await rig.f.store.updateSession(rig.session.id) { session in
            for index in session.agents.indices { session.agents[index].turn = turn }
        }
    }

    /// Everything the host was asked that touches the page.
    private func sent(_ rig: Rig) -> Int {
        [BrowserHostOp.nav, BrowserHostOp.reload, BrowserHostOp.back, BrowserHostOp.forward, BrowserHostOp.cdp, BrowserHostOp.input]
            .reduce(0) { $0 + rig.fake.requests(op: $1).count }
    }

    @Test func whileHeldEveryActIsRefusedEachTimeAndNothingIsSent() async throws {
        try await withRig { rig in
            _ = await rig.scoped(.browserReload(rig.target))
            #expect(await rig.person(Self.setHeld(rig.tab, true)) == .accepted)
            let before = sent(rig)
            for request in Self.acts(rig) + Self.acts(rig) {
                guard case .failure(let error) = await rig.scoped(request) else { Issue.record("\(request.method) went through"); continue }
                #expect(error.code == .browserHeld, "\(request.method): \(error.message)")
                for part in ["person", "read", "ask"] { #expect(error.message.lowercased().contains(part), "\(error.message)") }
            }
            #expect(sent(rig) == before)
        }
    }

    /// Reading works at once (no `browserTaken` first), and doesn't make the agent the driver again.
    @Test func whileHeldReadsWorkAndDriveNothing() async throws {
        try await withRig { rig in
            try await setTurn(.running, rig)
            _ = await rig.scoped(.browserReload(rig.target))
            #expect(await tab(rig)?.driver != nil)
            #expect(await rig.person(Self.setHeld(rig.tab, true)) == .accepted)
            #expect(await nobodyDrives(rig))
            for request in [Self.cdp(rig.tab, "Runtime.evaluate", reads: true), Self.cdp(rig.tab, "Page.captureScreenshot"),
                            Self.cdp(rig.tab, "Page.getLayoutMetrics")] {
                #expect(code(await rig.scoped(request)) == nil)
            }
            #expect(rig.fake.requests(op: BrowserHostOp.cdp).count == 3)
            #expect(await nobodyDrives(rig))
        }
    }

    /// The person may have changed the page: the agent hears it once, then carries on.
    @Test func handingBackTellsTheAgentToReadAgainOnce() async throws {
        try await withRig { rig in
            _ = await rig.scoped(.browserReload(rig.target))
            _ = await rig.person(Self.setHeld(rig.tab, true))
            #expect(await tab(rig)?.held == true)
            #expect(await rig.person(Self.setHeld(rig.tab, false)) == .accepted)
            #expect(await tab(rig)?.held == nil)
            #expect(code(await rig.scoped(.browserReload(rig.target))) == .browserTaken)
            #expect(await rig.scoped(.browserReload(rig.target)) == .accepted)
            #expect(await rig.person(Self.setHeld(rig.tab, false)) == .accepted)
            #expect(await rig.scoped(.browserReload(rig.target)) == .accepted, "nothing was held: nothing to tell")
        }
    }

    /// The person works in the page as ever, and that neither ends nor needs the hold.
    @Test func thePersonsOwnUseKeepsTheHold() async throws {
        try await withRig { rig in
            _ = await rig.person(.browserReload(rig.target))
            _ = await rig.person(Self.setHeld(rig.tab, true))
            for request in [Request.browserReload(rig.target), .browserInput(BrowserInputParams(tabID: rig.tab, args: BrowserUnverifiedCallerTests.click)),
                            .browserInput(BrowserInputParams(tabID: rig.tab, args: BrowserUnverifiedCallerTests.move)), .browserControl(rig.target)] {
                #expect(await rig.person(request) == .accepted)
            }
            #expect(await tab(rig)?.held == true)
            #expect(code(await rig.scoped(.browserReload(rig.target))) == .browserHeld)
        }
    }

    @Test func onlyThePersonTakesOrHandsBack() async throws {
        try await withRig { rig in
            #expect(code(await rig.scoped(Self.setHeld(rig.tab, true))) != nil)
            #expect(code(await rig.unverified(Self.setHeld(rig.tab, true))) == .personRequired)
            #expect(await tab(rig)?.held == nil)
            _ = await rig.person(Self.setHeld(rig.tab, true))
            #expect(code(await rig.scoped(Self.setHeld(rig.tab, false))) != nil)
            #expect(code(await rig.unverified(Self.setHeld(rig.tab, false))) == .personRequired)
            #expect(code(await rig.unverified(.browserReload(rig.target))) == .browserHeld, "a caller the daemon can't place is an agent")
            #expect(await tab(rig)?.held == true)
            let ghost = BrowserTabID(host: ManagerFixture.host, local: "ghost")
            #expect(code(await rig.person(Self.setHeld(ghost, true))) == .notFound)
        }
    }

    /// Closing the tab would end the hold.
    @Test func anAgentCannotCloseAHeldTab() async throws {
        try await withRig { rig in
            let close = Request.layoutApply(LayoutApplyParams(sessionID: rig.session.id, op: .closeTab(.browser(rig.tab))))
            _ = await rig.person(Self.setHeld(rig.tab, true))
            #expect(code(await rig.scoped(close)) == .browserHeld)
            #expect(await tab(rig) != nil)
            #expect(code(await rig.person(close)) == nil)
            #expect(await tab(rig) == nil)
        }
    }

    /// Opening the held page's address again only shows the tab.
    @Test func openingItsAddressAgainDoesNotTouchThePage() async throws {
        try await withRig { rig in
            _ = await rig.person(.browserReload(rig.target))
            _ = await rig.person(Self.setHeld(rig.tab, true))
            let before = sent(rig)
            #expect(await rig.scoped(.browserOpen(BrowserOpenParams(sessionID: rig.session.id, url: "https://a.test/"))) == .browserTab(rig.tab))
            #expect(sent(rig) == before)
            #expect(await tab(rig)?.held == true)
        }
    }

    /// An op running when the person takes the tab makes nobody the driver, and what follows it is refused.
    @Test func anOpInFlightIsTheLast() async throws {
        try await withRig { rig in
            try await setTurn(.running, rig)
            _ = await rig.scoped(.browserReload(rig.target))
            rig.fake.hang(BrowserHostOp.cdp)
            let press = Task { await rig.scoped(Self.cdp(rig.tab, "Input.dispatchMouseEvent")) }
            #expect(await rig.until { rig.fake.requests(op: BrowserHostOp.cdp).count == 1 })
            _ = await rig.person(Self.setHeld(rig.tab, true))
            rig.fake.unhang(BrowserHostOp.cdp)
            let request = try #require(rig.fake.requests(op: BrowserHostOp.cdp).last)
            rig.fake.sendReply(BrowserHostReply(id: request.id, ok: true, result: ["m": #"{"result":{}}"#]))
            #expect(code(await press.value) == nil)
            #expect(await nobodyDrives(rig))
            #expect(code(await rig.scoped(Self.cdp(rig.tab, "Input.dispatchMouseEvent"))) == .browserHeld)
            #expect(rig.fake.requests(op: BrowserHostOp.cdp).count == 1)
        }
    }

    /// The tab was free when the op began, held by the time its page was there: nothing is sent.
    @Test func anOpStillWaitingForItsPageSendsNothing() async throws {
        try await withRig { rig in
            rig.fake.hang(BrowserHostOp.tabCreate)
            let press = Task { await rig.scoped(Self.cdp(rig.tab, "Input.insertText")) }
            #expect(await rig.until { rig.fake.requests(op: BrowserHostOp.tabCreate).count == 1 })
            _ = await rig.person(Self.setHeld(rig.tab, true))
            rig.fake.unhang(BrowserHostOp.tabCreate)
            let create = try #require(rig.fake.requests(op: BrowserHostOp.tabCreate).last)
            rig.fake.sendReply(BrowserHostReply(id: create.id, ok: true, code: nil, message: nil))
            #expect(code(await press.value) == .browserHeld)
            #expect(rig.fake.requests(op: BrowserHostOp.cdp).isEmpty)
        }
    }

    /// A navigation that makes the host tab carries its address in the create: taken before that is sent, the page is the tab's own.
    @Test func aNavigationStillWaitingToMakeItsPageDoesNotLoadItsAddress() async throws {
        try await withRig { rig in
            _ = await rig.person(.browserReload(rig.target))
            rig.fake.hang(BrowserHostOp.tabDestroy)
            let gone = Task { await rig.service.forget(rig.tab, destroy: true) }
            #expect(await rig.until { rig.fake.requests(op: BrowserHostOp.tabDestroy).count == 1 })
            let navigation = Task { await rig.scoped(.browserNavigate(BrowserNavigateParams(tabID: rig.tab, url: "https://b.test/"))) }
            #expect(await rig.until { await rig.service.destroyWaiters == 1 })
            _ = await rig.person(Self.setHeld(rig.tab, true))
            rig.fake.unhang(BrowserHostOp.tabDestroy)
            let destroy = try #require(rig.fake.requests(op: BrowserHostOp.tabDestroy).last)
            rig.fake.sendReply(BrowserHostReply(id: destroy.id, ok: true, code: nil, message: nil))
            #expect(code(await navigation.value) == .browserHeld)
            await gone.value
            #expect(rig.fake.requests(op: BrowserHostOp.tabCreate).allSatisfy { $0.args["url"] == "https://a.test/" })
            #expect(rig.fake.requests(op: BrowserHostOp.nav).isEmpty)
        }
    }

    /// Taken and handed back while the op ran: the agent hasn't acted since, so it drives nothing.
    @Test func anOpFromBeforeAQuickHandBackDrivesNothing() async throws {
        try await withRig { rig in
            try await setTurn(.running, rig)
            _ = await rig.scoped(.browserReload(rig.target))
            rig.fake.hang(BrowserHostOp.reload)
            let late = Task { await rig.scoped(.browserReload(rig.target)) }
            #expect(await rig.until { rig.fake.requests(op: BrowserHostOp.reload).count == 2 })
            _ = await rig.person(Self.setHeld(rig.tab, true))
            _ = await rig.person(Self.setHeld(rig.tab, false))
            rig.fake.unhang(BrowserHostOp.reload)
            let request = try #require(rig.fake.requests(op: BrowserHostOp.reload).last)
            rig.fake.sendReply(BrowserHostReply(id: request.id, ok: true, code: nil, message: nil))
            #expect(await late.value == .accepted)
            #expect(await nobodyDrives(rig))
        }
    }

    /// The host's crash ends a tab's live state, never the hold; nor does the turn's end, or archiving and restoring.
    @Test func itOutlastsTheHostTheTurnAndAnArchive() async throws {
        try await withRig { rig in
            try await setTurn(.running, rig)
            _ = await rig.scoped(.browserReload(rig.target))
            _ = await rig.person(Self.setHeld(rig.tab, true))
            try await setTurn(nil, rig)
            await rig.service.forget(rig.tab, destroy: false)
            #expect(await tab(rig)?.held == true)
            try await rig.f.store.updateSession(rig.session.id) { $0.status = .archived }
            #expect(await rig.until { await tab(rig)?.agentActive == nil })
            try await rig.f.store.updateSession(rig.session.id) { $0.status = .idle }
            #expect(await tab(rig)?.held == true)
            #expect(code(await rig.scoped(.browserReload(rig.target))) == .browserHeld)
        }
    }

    @Test func aRestartedDaemonStillHoldsIt() async throws {
        try await withRig { rig in
            _ = await rig.person(Self.setHeld(rig.tab, true))
            await rig.f.store.flush()
            let reloaded = StateStore(paths: rig.f.paths, hub: EventHub())
            try await reloaded.load()
            #expect(await reloaded.session(rig.session.id)?.browserTabs?.first?.held == true)
        }
    }

    /// One event says both that the tab is held and that nobody drives it.
    @Test func aTabThatIsGoneIsNotFound() async throws {
        try await withRig { rig in
            let gone = BrowserTabID(host: rig.tab.host, local: "gone")
            let before = try #require(await rig.f.store.session(rig.session.id))
            let fromStore = await #expect(throws: ProtocolError.self) {
                try await rig.f.store.setBrowserHeld(BrowserSetHeldParams(tabID: gone, held: true))
            }
            #expect(fromStore?.code == .notFound)
            let fromTabs = #expect(throws: ProtocolError.self) { try BrowserTabs.setHeld(true, of: gone, in: before) }
            #expect(fromTabs?.code == .notFound)
            #expect(await rig.f.store.session(rig.session.id) == before)
        }
    }

    @Test func oneEventTakesTheTab() async throws {
        try await withRig { rig in
            try await setTurn(.running, rig)
            _ = await rig.scoped(.browserReload(rig.target))
            var events = rig.f.hub.subscribe().makeAsyncIterator()
            _ = await rig.person(Self.setHeld(rig.tab, true))
            while let event = await events.next()?.event {
                guard case .sessionUpserted(let session) = event else { continue }
                #expect(session.browserTabs?.first?.held == true && session.browserTabs?.first?.driver == nil)
                break
            }
        }
    }
}
