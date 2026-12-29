import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// Who drives a browser tab (#1679, `BrowserTab.driver`): the agent whose tool acted there last, from that action until
/// its turn ends or a person takes the tab over.
@Suite(.timeLimit(.minutes(1))) struct BrowserDriverTests {
    typealias Rig = BrowserRequestRoutingTests.Rig

    private func withRig(_ body: (Rig) async throws -> Void) async throws {
        let rig = try await Rig.make()
        do {
            try await body(rig)
        } catch {
            await rig.teardown()
            throw error
        }
        await rig.teardown()
    }

    private func setTurn(_ turn: AgentTurnState?, of agent: AgentID? = nil, _ rig: Rig) async throws {
        let id = agent ?? rig.scope.agentID
        try await rig.f.store.updateSession(rig.session.id) { session in
            for index in session.agents.indices where session.agents[index].id == id { session.agents[index].turn = turn }
        }
    }

    private func addAgent(_ rig: Rig) async throws -> ToolScope {
        let id = AgentID(host: ManagerFixture.host, local: "second")
        try await rig.f.store.updateSession(rig.session.id) {
            $0.agents.append(Agent(id: id, conversationID: nil, previousConversationIDs: [], turn: .running))
        }
        return ToolScope(sessionID: rig.session.id, agentID: id)
    }

    private func tab(_ rig: Rig) async -> BrowserTab? {
        await rig.f.store.session(rig.session.id)?.browserTabs?.first { $0.id == rig.tab }
    }

    /// Every op an agent's tool has names its agent, `browser.cdp` included; a person's never does.
    @Test func eachAgentOpNamesItsAgent() async throws {
        try await withRig { rig in
            try await setTurn(.running, rig)
            rig.fake.reply(for: BrowserHostOp.cdp, ok: true, result: ["m": #"{"result":{}}"#])
            let ops: [Request] = [
                .browserNavigate(BrowserNavigateParams(tabID: rig.tab, url: "https://b.test/")), .browserReload(rig.target),
                .browserBack(rig.target), .browserForward(rig.target),
                .browserCdp(BrowserCdpParams(tabID: rig.tab, method: "Page.getLayoutMetrics")),
            ]
            for op in ops {
                await rig.f.store.setBrowserLive(rig.tab) { $0.driver = nil }
                _ = await rig.scoped(op)
                #expect(await tab(rig)?.driver == BrowserDriver(agentID: rig.scope.agentID), "\(op.method)")
            }
            await rig.f.store.setBrowserLive(rig.tab) { ($0.agentActive, $0.driver) = (nil, nil) }
            _ = await rig.person(.browserReload(rig.target))
            #expect(await tab(rig)?.driver == nil)
        }
    }

    /// Waiting for the person's approval is still the agent's turn; the turn's end is the end, though the tab stays
    /// `agentActive` for the takeover, and the agent's next turn drives nothing until it acts there.
    @Test func theDriverStaysBetweenActionsAndGoesWithTheTurn() async throws {
        try await withRig { rig in
            try await setTurn(.running, rig)
            _ = await rig.scoped(.browserReload(rig.target))
            try await setTurn(.waiting, rig)
            #expect(await tab(rig)?.driver?.agentID == rig.scope.agentID)
            try await setTurn(nil, rig)
            #expect(await tab(rig)?.driver == nil)
            #expect(await tab(rig)?.agentActive == true)
            try await setTurn(.running, rig)
            #expect(await tab(rig)?.driver == nil, "the next turn hasn't touched the page")
            _ = await rig.scoped(.browserReload(rig.target))
            #expect(await tab(rig)?.driver?.agentID == rig.scope.agentID)
        }
    }

    /// The turn's end reaches clients with the same event that says the turn ended.
    @Test func oneEventEndsTheTurnAndTheDriving() async throws {
        try await withRig { rig in
            try await setTurn(.running, rig)
            _ = await rig.scoped(.browserReload(rig.target))
            var events = rig.f.hub.subscribe().makeAsyncIterator()
            try await setTurn(nil, rig)
            while let event = await events.next()?.event {
                guard case .sessionUpserted(let session) = event else { continue }
                #expect(session.agents.first?.turn == nil && session.browserTabs?.first?.driver == nil)
                break
            }
        }
    }

    @Test func aClosedAgentAndAnArchivedSessionDriveNothing() async throws {
        try await withRig { rig in
            let second = try await addAgent(rig)
            _ = await rig.handler.handle(.browserReload(rig.target), connection: UUID(), isRemote: false, scope: second)
            #expect(await tab(rig)?.driver?.agentID == second.agentID)
            try await rig.f.store.updateSession(rig.session.id) { $0.agents.removeAll { $0.id == second.agentID } }
            #expect(await tab(rig)?.driver == nil)
        }
    }

    @Test func thePersonsClickEndsIt() async throws {
        try await withRig { rig in
            try await setTurn(.running, rig)
            _ = await rig.scoped(.browserReload(rig.target))
            #expect(await rig.person(.browserInput(BrowserInputParams(tabID: rig.tab, args: BrowserUnverifiedCallerTests.move))) == .accepted)
            #expect(await tab(rig)?.driver != nil, "a hover takes nothing over")
            #expect(await rig.person(.browserInput(BrowserInputParams(tabID: rig.tab, args: BrowserUnverifiedCallerTests.click))) == .accepted)
            #expect(await tab(rig)?.driver == nil)
            _ = await rig.scoped(.browserReload(rig.target))
            #expect(await tab(rig)?.driver == nil, "browserTaken drives nothing")
            _ = await rig.scoped(.browserReload(rig.target))
            #expect(await tab(rig)?.driver != nil)
        }
    }

    /// An op in flight when the person takes over, or when the turn ends, names nobody once it finishes.
    @Test(arguments: [true, false]) func aLateOpNamesNobody(takenOver: Bool) async throws {
        try await withRig { rig in
            try await setTurn(.running, rig)
            _ = await rig.scoped(.browserReload(rig.target))
            rig.fake.hang(BrowserHostOp.reload)
            let late = Task { await rig.scoped(.browserReload(rig.target)) }
            #expect(await rig.until { rig.fake.requests(op: BrowserHostOp.reload).count == 2 })
            if takenOver { _ = await rig.person(.browserControl(rig.target)) } else { try await setTurn(nil, rig) }
            #expect(await tab(rig)?.driver == nil)
            rig.fake.unhang(BrowserHostOp.reload)
            let request = try #require(rig.fake.requests(op: BrowserHostOp.reload).last)
            rig.fake.sendReply(BrowserHostReply(id: request.id, ok: true, code: nil, message: nil))
            _ = await late.value
            #expect(await tab(rig)?.driver == nil)
        }
    }

    /// The last agent to act drives; the other one's turn ending changes nothing.
    @Test func ofTwoAgentsTheLastToActDrives() async throws {
        try await withRig { rig in
            let second = try await addAgent(rig)
            try await setTurn(.running, rig)
            _ = await rig.scoped(.browserReload(rig.target))
            _ = await rig.handler.handle(.browserReload(rig.target), connection: UUID(), isRemote: false, scope: second)
            #expect(await tab(rig)?.driver?.agentID == second.agentID)
            try await setTurn(nil, rig)
            #expect(await tab(rig)?.driver?.agentID == second.agentID)
            try await setTurn(nil, of: second.agentID, rig)
            #expect(await tab(rig)?.driver == nil)
        }
    }

    /// An op of an agent whose turn is over (a late one, a background task's) leaves the driving agent alone.
    @Test func anAgentWithoutATurnDoesNotEndAnothersDriving() async throws {
        try await withRig { rig in
            let second = try await addAgent(rig)
            _ = await rig.handler.handle(.browserReload(rig.target), connection: UUID(), isRemote: false, scope: second)
            #expect(await rig.scoped(.browserReload(rig.target)) == .accepted)
            #expect(await tab(rig)?.driver?.agentID == second.agentID)
        }
    }

    /// A local caller the daemon can't place (#520) is an unnamed agent, while some agent of the session has a turn.
    @Test func anUnplacedCallerIsAnUnnamedAgent() async throws {
        try await withRig { rig in
            _ = await rig.unverified(.browserReload(rig.target))
            #expect(await tab(rig)?.agentActive == true)
            #expect(await tab(rig)?.driver == nil, "no turn would end it")
            try await setTurn(.running, rig)
            _ = await rig.unverified(.browserReload(rig.target))
            #expect(await tab(rig)?.driver == BrowserDriver())
            try await setTurn(nil, rig)
            #expect(await tab(rig)?.driver == nil)
        }
    }

    /// In memory only; a remote or tool connection sees it (no `contextID`, as ever); a tab falling asleep keeps it.
    @Test func itIsLiveAndReachesRemoteClients() {
        let driver = BrowserDriver(agentID: AgentID(host: ManagerFixture.host, local: "a"))
        let tab = BrowserTab(id: BrowserTabID(host: ManagerFixture.host, local: "b"), url: "u", contextID: 4, agentActive: true, driver: driver)
        #expect(tab.withoutLive.driver == nil)
        #expect(tab.withoutContext.driver == driver && tab.withoutContext.contextID == nil)
        #expect(tab.live.asleep(on: BrowserPageHistory(url: "u")).driver == driver)
    }
}
