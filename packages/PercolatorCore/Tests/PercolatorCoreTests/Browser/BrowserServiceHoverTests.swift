import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// The person's pointer passing over a page an agent drives (#1678): never a takeover, and nothing reaches the page while
/// the agent works.
@Suite(.timeLimit(.minutes(1))) struct BrowserServiceHoverTests {
    typealias Rig = BrowserServiceTests.Rig

    private static func setTurn(_ turn: AgentTurnState?, _ rig: Rig) async throws {
        var agent = Agent(id: AgentID(host: BrowserServiceTests.host, local: "a"), conversationID: nil, previousConversationIDs: [])
        agent.turn = turn
        try await rig.store.updateSession(rig.session.id) { [agent] in $0.agents = [agent] }
    }

    private static func local(_ phase: BrowserHostInput.MousePhase, _ rig: Rig) throws -> BrowserInputParams {
        BrowserInputParams(tabID: rig.tab, args: BrowserHostInput.mouse(try .init(phase: phase, x: 1, y: 1)).args())
    }

    private static func remote(_ type: BrowserRemoteInput.MouseType, _ button: BrowserRemoteInput.Button) -> BrowserRemoteInput {
        .mouse(.init(type: type, button: button, x: 0.5, y: 0.5, clicks: 0, modifiers: 0))
    }

    @Test func aHoverNeitherTakesOverNorReachesThePageWhileTheAgentWorks() async throws {
        try await BrowserServiceTests().withRig { rig in
            try await Self.setTurn(.running, rig)
            try await rig.service.reload(rig.target, origin: .agent)
            try await rig.service.input(Self.local(.move, rig))
            _ = try await rig.service.remoteInput(rig.tab, Self.remote(.move, .none))
            #expect(rig.fake.requests(op: BrowserHostOp.input).isEmpty && rig.fake.requests(op: BrowserHostOp.remoteInput).isEmpty)
            #expect(await rig.tabNow()?.agentActive == true)
            try await rig.service.back(rig.target, origin: .agent)
            #expect(rig.fake.requests(op: BrowserHostOp.back).count == 1, "no browserTaken")
        }
    }

    /// The tab stays `agentActive` after the agent's turn: the page's hover effects work again, still no takeover.
    @Test(arguments: [AgentTurnState.waiting, nil])
    func aHoverReachesThePageOnceTheAgentStopsWorking(turn: AgentTurnState?) async throws {
        try await BrowserServiceTests().withRig { rig in
            try await Self.setTurn(turn, rig)
            try await rig.service.reload(rig.target, origin: .agent)
            try await rig.service.input(Self.local(.move, rig))
            _ = try await rig.service.remoteInput(rig.tab, Self.remote(.move, .none))
            #expect(rig.fake.requests(op: BrowserHostOp.input).count == 1 && rig.fake.requests(op: BrowserHostOp.remoteInput).count == 1)
            #expect(await rig.tabNow()?.agentActive == true)
        }
    }

    /// The agent's next turn, which hasn't touched the page (no badge shows, #1679), doesn't stop the hover effects.
    @Test func aHoverReachesThePageInALaterTurnThatDrivesNothing() async throws {
        try await BrowserServiceTests().withRig { rig in
            try await Self.setTurn(.running, rig)
            try await rig.service.reload(rig.target, origin: .agent)
            try await Self.setTurn(nil, rig)
            try await Self.setTurn(.running, rig)
            try await rig.service.input(Self.local(.move, rig))
            #expect(rig.fake.requests(op: BrowserHostOp.input).count == 1)
            #expect(await rig.tabNow()?.agentActive == true)
        }
    }

    /// A click takes the tab over; the person's moves then reach the page though the agent's turn still runs.
    @Test func aClickTakesOverAndMovesThenReachThePage() async throws {
        try await BrowserServiceTests().withRig { rig in
            try await Self.setTurn(.running, rig)
            try await rig.service.reload(rig.target, origin: .agent)
            try await rig.service.input(Self.local(.down, rig))
            #expect(await rig.tabNow()?.agentActive == false)
            try await rig.service.input(Self.local(.move, rig))
            _ = try await rig.service.remoteInput(rig.tab, Self.remote(.move, .none))
            #expect(rig.fake.requests(op: BrowserHostOp.input).count == 2 && rig.fake.requests(op: BrowserHostOp.remoteInput).count == 1)
            await BrowserServiceTests().expectCode(.browserTaken) { try await rig.service.back(rig.target, origin: .agent) }
        }
    }

    /// A remote drag and scrolling (either way) are the person driving.
    @Test func dragsAndScrollsTakeOver() async throws {
        try await BrowserServiceTests().withRig { rig in
            try await Self.setTurn(.running, rig)
            let scroll = BrowserInputParams(tabID: rig.tab, args: BrowserHostInput.scroll(try .init(x: 1, y: 1, dy: 1)).args())
            let acts: [@Sendable () async throws -> Void] = [
                { try await rig.service.input(scroll) },
                { _ = try await rig.service.remoteInput(rig.tab, Self.remote(.move, .left)) },
                { _ = try await rig.service.remoteInput(rig.tab, .wheel(.init(x: 0.5, y: 0.5, dx: 0, dy: 1, modifiers: 0))) },
            ]
            for act in acts {
                try? await rig.service.reload(rig.target, origin: .agent)
                if await rig.tabNow()?.agentActive != true { try await rig.service.reload(rig.target, origin: .agent) }
                #expect(await rig.tabNow()?.agentActive == true)
                try await act()
                #expect(await rig.tabNow()?.agentActive == false)
            }
        }
    }
}
