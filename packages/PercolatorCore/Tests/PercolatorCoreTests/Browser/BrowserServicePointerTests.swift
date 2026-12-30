import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// Where an agent acts, shown to the clients that have the page on screen before the page reacts (#1682).
@Suite(.timeLimit(.minutes(1))) struct BrowserServicePointerTests {
    typealias Rig = BrowserServiceTests.Rig

    private func withRig(viewed: Bool = true, hostTab: Bool = true, _ body: (Rig, ManualClock) async throws -> Void) async throws {
        let clock = ManualClock()
        let rig = try await Rig.make(clock: clock)
        rig.fake.reply(for: BrowserHostOp.cdp, ok: true, result: ["m": #"{"result":{}}"#])
        do {
            if viewed { try await rig.service.attachViewer(BrowserViewerAttachParams(tabID: rig.tab, attached: true), connection: UUID()) }
            if hostTab { try await rig.service.reload(rig.target, origin: .agent) }
            try await body(rig, clock)
        } catch {
            await rig.teardown()
            throw error
        }
        await rig.teardown()
    }

    private static func call(
        _ rig: Rig, _ kind: BrowserAgentPointer.Kind, _ x: Double = 0.5, _ y: Double = 0.5, method: String = "Input.dispatchMouseEvent",
        reads: Bool? = nil
    ) -> BrowserCdpParams {
        BrowserCdpParams(tabID: rig.tab, method: method, reads: reads, pointer: BrowserAgentPointer(kind: kind, x: x, y: y))
    }

    private static func sent(_ rig: Rig) -> Int { rig.fake.requests(op: BrowserHostOp.cdp).count }

    /// Lets the lane go to the next call.
    private static func pace(_ rig: Rig, _ clock: ManualClock) async {
        await clock.waitForSleepers(1)
        clock.advance(by: BrowserService.defaultAgentPacing)
        #expect(await rig.until { await rig.service.cdpLaneCount == 0 })
    }

    /// The pointers published from now until the marker this publishes itself.
    private static func pointers(_ rig: Rig, during body: () async throws -> Void) async throws -> [BrowserAgentPointer.Kind] {
        let events = rig.hub.subscribe()
        try await body()
        await rig.store.publishNotice(.usageUpdated([:]))
        var kinds: [BrowserAgentPointer.Kind] = []
        for await event in events {
            if case .usageUpdated = event.event { break }
            guard case .browserAgentPointer(let pointed) = event.event else { continue }
            #expect(pointed.sessionID == rig.session.id && pointed.tabID == rig.tab)
            kinds.append(pointed.pointer.kind)
        }
        return kinds
    }

    private static func code(_ task: Task<BrowserCdpResult, any Error>) async -> ProtocolError.Code? {
        let result = await withTaskCancellationHandler { await task.result } onCancel: { task.cancel() }
        if case .failure(let error) = result { return (error as? ProtocolError)?.code }
        return nil
    }

    @Test func aMoveIsShownThenWaitsForTheCursorAndTheClickDoesNot() async throws {
        try await withRig { rig, clock in
            let kinds = try await Self.pointers(rig) {
                let move = Task { try await rig.service.cdp(Self.call(rig, .move)) }
                await clock.waitForSleepers(1)
                clock.advance(by: BrowserAgentPointer.arrival - .milliseconds(1))
                #expect(clock.sleeperCount == 1 && Self.sent(rig) == 0, "the cursor is on its way")
                clock.advance(by: .milliseconds(1))
                #expect(try await move.value.waited == true)
                #expect(Self.sent(rig) == 1)
                await Self.pace(rig, clock)
                #expect(try await rig.service.cdp(Self.call(rig, .click)).waited == nil)
                #expect(Self.sent(rig) == 2)
                await Self.pace(rig, clock)
                _ = try await rig.service.cdp(Self.call(rig, .scroll, 0.1, 0.1, method: "Runtime.evaluate"))
                #expect(Self.sent(rig) == 3)
            }
            #expect(kinds == [.move, .click, .scroll])
        }
    }

    @Test func aMoveToWhereItIsAlreadyDoesNotWait() async throws {
        try await withRig { rig, clock in
            _ = try await rig.service.cdp(Self.call(rig, .scroll))
            await Self.pace(rig, clock)
            let kinds = try await Self.pointers(rig) { _ = try await rig.service.cdp(Self.call(rig, .move, 0.502)) }
            #expect(kinds == [.move])
            #expect(await rig.service.waitedForCursor.isEmpty)
            #expect(Self.sent(rig) == 2)
        }
    }

    @Test func withNoClientShowingThePageNothingIsSentAndNothingWaits() async throws {
        try await withRig(viewed: false) { rig, _ in
            let kinds = try await Self.pointers(rig) { _ = try await rig.service.cdp(Self.call(rig, .move)) }
            #expect(kinds.isEmpty)
            #expect(Self.sent(rig) == 1)
        }
    }

    /// Only the inspector on screen is not the page.
    @Test(arguments: [BrowserSurface.page, .inspector]) func aRemoteViewerOfThePageCounts(surface: BrowserSurface) async throws {
        try await withRig(viewed: false) { rig, clock in
            rig.fake.useFakeMedia()
            await rig.service.installMedia(ids: VideoStreamIDs())
            let media = try #require(await rig.service.media)
            if surface == .inspector { try await rig.service.openInspector(rig.target) }
            _ = try await media.attach(
                BrowserMediaAttachParams(tabID: rig.tab, maxPixels: 1_000_000, maxFps: 30, codecs: [.h264], surface: surface),
                connection: UUID(), session: rig.session.id)
            let move = Task { try await rig.service.cdp(Self.call(rig, .move)) }
            if surface == .page {
                await clock.waitForSleepers(1)
                #expect(Self.sent(rig) == 0)
                clock.advance(by: BrowserAgentPointer.arrival)
            }
            _ = try await move.value
            #expect(Self.sent(rig) == 1)
        }
    }

    @Test func aReadShowsNoCursor() async throws {
        try await withRig { rig, _ in
            let kinds = try await Self.pointers(rig) {
                _ = try await rig.service.cdp(Self.call(rig, .move, method: "Runtime.evaluate", reads: true))
            }
            #expect(kinds.isEmpty)
        }
    }

    enum Interruption: CaseIterable { case takeover, hold, close }

    /// The person sees where the click goes and stops it: nothing reaches the page.
    @Test(arguments: Interruption.allCases) func whatHappensOnTheWayStopsTheAction(_ interruption: Interruption) async throws {
        try await withRig { rig, clock in
            let move = Task { try await rig.service.cdp(Self.call(rig, .move)) }
            await clock.waitForSleepers(1)
            switch interruption {
            case .takeover: try await rig.service.control(rig.target)
            case .hold: try await rig.service.setHeld(BrowserSetHeldParams(tabID: rig.tab, held: true))
            case .close:
                try await rig.store.applyLayout(.closeTab(.browser(rig.tab)), to: rig.session.id)
                #expect(await rig.until { await rig.service.hostTabCount == 0 })
            }
            clock.advance(by: BrowserAgentPointer.arrival)
            let expected: ProtocolError.Code = switch interruption {
            case .takeover: .browserTaken
            case .hold: .browserHeld
            case .close: .notFound
            }
            #expect(await Self.code(move) == expected)
            #expect(Self.sent(rig) == 0)
            #expect(await rig.service.waitedForCursor.isEmpty)
            guard interruption == .takeover else { return }
            #expect(await rig.tabNow()?.agentActive == false)
            await Self.pace(rig, clock)
            _ = try await rig.service.cdp(Self.call(rig, .click))
            #expect(Self.sent(rig) == 1, "told once, then it carries on")
        }
    }

    @Test func aHeldTabShowsNoCursor() async throws {
        try await withRig { rig, _ in
            try await rig.service.setHeld(BrowserSetHeldParams(tabID: rig.tab, held: true))
            let kinds = try await Self.pointers(rig) {
                #expect(await Self.code(Task { try await rig.service.cdp(Self.call(rig, .move)) }) == .browserHeld)
            }
            #expect(kinds.isEmpty)
        }
    }

    /// The person took the page while the call still waited for its host tab: no cursor on their page, and no wait.
    @Test func aPageTakenBeforeTheCursorShowsNone() async throws {
        try await withRig(hostTab: false) { rig, _ in
            rig.fake.hang(BrowserHostOp.tabCreate)
            let kinds = try await Self.pointers(rig) {
                let move = Task { try await rig.service.cdp(Self.call(rig, .move)) }
                #expect(await rig.until { rig.fake.requests(op: BrowserHostOp.tabCreate).count == 1 })
                await rig.store.setBrowserLive(rig.tab) { $0.agentActive = true }
                try await rig.service.control(rig.target)
                rig.fake.unhang(BrowserHostOp.tabCreate)
                let create = try #require(rig.fake.requests(op: BrowserHostOp.tabCreate).last)
                rig.fake.sendReply(BrowserHostReply(id: create.id, ok: true, code: nil, message: nil))
                #expect(await Self.code(move) == .browserTaken)
            }
            #expect(kinds.isEmpty)
            #expect(Self.sent(rig) == 0)
        }
    }

    @Test func aCancelledCallSendsNothing() async throws {
        try await withRig { rig, clock in
            let move = Task { try await rig.service.cdp(Self.call(rig, .move)) }
            await clock.waitForSleepers(1)
            move.cancel()
            #expect(await Self.code(move) != nil)
            #expect(Self.sent(rig) == 0)
        }
    }

    @Test func aClosedTabLeavesNoPlaceBehind() async throws {
        try await withRig { rig, _ in
            _ = try await rig.service.cdp(Self.call(rig, .click))
            #expect(await rig.service.pointers[rig.tab] != nil)
            try await rig.store.applyLayout(.closeTab(.browser(rig.tab)), to: rig.session.id)
            #expect(await rig.until { await rig.service.pointers.isEmpty })
        }
    }
}
