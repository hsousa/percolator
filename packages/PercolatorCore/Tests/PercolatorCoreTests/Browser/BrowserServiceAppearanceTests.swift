import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// A tab's light/dark override (v79): stored, and applied to the page as `Emulation.setEmulatedMedia` through the host's
/// `appearance` op (never `cdp`) whenever a page exists (set, new page context, host restart, restored tab).
@Suite(.timeLimit(.minutes(1))) struct BrowserServiceAppearanceTests {
    typealias Rig = BrowserServiceTests.Rig

    static func message(_ value: String) -> String { value }

    func withRig(_ body: (Rig) async throws -> Void) async throws {
        let rig = try await Rig.make()
        do {
            try await body(rig)
        } catch {
            await rig.teardown()
            throw error
        }
        await rig.teardown()
    }

    /// The `scheme` argument of every host `appearance` request so far.
    func sent(_ rig: Rig) -> [String] { rig.fake.requests(op: BrowserHostOp.appearance).compactMap { $0.args["scheme"] } }

    func params(_ rig: Rig, _ appearance: BrowserAppearance?) -> BrowserSetAppearanceParams {
        BrowserSetAppearanceParams(tabID: rig.tab, appearance: appearance)
    }

    /// `setAppearance`, then waits for the (unawaited) apply chain: the answer no longer covers the host op.
    func set(_ rig: Rig, _ appearance: BrowserAppearance?) async throws {
        try await rig.service.setAppearance(params(rig, appearance))
        await rig.service.appearanceIdle()
    }

    @Test func settingAnAppearanceOnALiveTabStoresItAndSendsTheMediaOverride() async throws {
        try await withRig { rig in
            try await rig.service.reload(rig.target, origin: .person)
            #expect(sent(rig).isEmpty, "a tab without an override gets none at creation")
            try await set(rig, .dark)
            #expect(await rig.tabNow()?.appearance == .dark)
            #expect(sent(rig) == [Self.message("dark")])
            let request = try #require(rig.fake.requests(op: BrowserHostOp.appearance).first)
            #expect(request.args == ["scheme": "dark"])
            #expect(request.tab == rig.tab.local)
            try await set(rig, .light)
            #expect(sent(rig).last == Self.message("light"))
        }
    }

    @Test func clearingTheAppearanceSendsAnEmptyValue() async throws {
        try await withRig { rig in
            try await rig.service.reload(rig.target, origin: .person)
            try await set(rig, .dark)
            try await set(rig, nil)
            #expect(await rig.tabNow()?.appearance == nil)
            #expect(sent(rig) == [Self.message("dark"), Self.message("")])
        }
    }

    @Test func aTabWithoutAHostTabStoresTheValueAndSendsNothingUntilItsPageExists() async throws {
        try await withRig { rig in
            try await set(rig, .dark)
            #expect(await rig.tabNow()?.appearance == .dark)
            #expect(rig.fake.launchCount == 0, "no host launched for a preference")
            #expect(sent(rig).isEmpty)
            try await rig.service.reload(rig.target, origin: .person) // the page is made
            #expect(await rig.until { sent(rig).contains(Self.message("dark")) })
        }
    }

    @Test func aRestoredTabGetsItsStoredOverrideWhenItsPageIsMade() async throws {
        try await withRig { rig in
            // As after a daemon restart: the store already holds the override, no host tab exists yet.
            try await rig.store.setBrowserAppearance(params(rig, .light))
            try await rig.service.navigate(BrowserNavigateParams(tabID: rig.tab, url: "https://a.test/x"), origin: .person)
            #expect(await rig.until { sent(rig) == [Self.message("light")] })
        }
    }

    @Test func aNewPageContextResendsTheOverride() async throws {
        try await withRig { rig in
            try await rig.service.reload(rig.target, origin: .person)
            try await set(rig, .dark)
            rig.emit(BrowserHostEventName.ctx, ["id": "5"]) // e.g. the renderer came back after a crash
            #expect(await rig.until { sent(rig).count == 2 })
            #expect(sent(rig) == [Self.message("dark"), Self.message("dark")])
            rig.emit(BrowserHostEventName.ctx, ["id": "not-a-number"]) // no context: nothing to restore
            await rig.service.appearanceIdle()
            #expect(sent(rig).count == 2)
        }
    }

    @Test func aHostRestartReappliesTheOverrideToTheReplayedTab() async throws {
        try await withRig { rig in
            try await rig.service.reload(rig.target, origin: .person)
            try await set(rig, .dark)
            rig.fake.crash()
            #expect(await rig.until { await rig.client.status == .restarting })
            try await rig.service.reload(rig.target, origin: .person) // relaunch + replay
            #expect(rig.fake.launchCount == 2)
            rig.fake.emit(BrowserHostEvent(event: BrowserHostEventName.ctx, tab: rig.tab.local, data: ["id": "6"]), launch: 2)
            #expect(await rig.until {
                rig.fake.received.contains { $0.launch == 2 && $0.request.op == BrowserHostOp.appearance && $0.request.args["scheme"] == "dark" }
            })
        }
    }

    @Test func aContextWithoutAnOverrideSendsNothing() async throws {
        try await withRig { rig in
            try await rig.service.reload(rig.target, origin: .person)
            rig.emit(BrowserHostEventName.ctx, ["id": "5"])
            #expect(await rig.eventually { $0?.contextID == 5 })
            await rig.service.appearanceIdle()
            #expect(sent(rig).isEmpty)
        }
    }

    @Test func aTabClosedBetweenTheSetAndTheApplyNeitherCrashesNorLeavesAWaiter() async throws {
        try await withRig { rig in
            try await rig.service.reload(rig.target, origin: .person)
            rig.fake.hang(BrowserHostOp.appearance)
            let call = Task { try await rig.service.setAppearance(params(rig, .dark)) }
            #expect(await rig.until { sent(rig).count == 1 })
            rig.emit(BrowserHostEventName.ctx, ["id": "5"]) // a second apply queues behind the first
            try await rig.store.applyLayout(.closeTab(.browser(rig.tab)), to: rig.session.id)
            rig.answer(BrowserHostOp.appearance)
            try await call.value
            await rig.service.appearanceIdle()
            #expect(sent(rig).count == 1, "the queued apply found the tab gone")
            #expect(await rig.service.appearanceTails.isEmpty)
        }
    }

    /// A hung host (relaunching, stuck) delays the apply, never the answer: the value is stored and the op completes
    /// cleanly once the host answers.
    @Test func aHungHostOpDoesNotDelayTheAnswer() async throws {
        try await withRig { rig in
            try await rig.service.reload(rig.target, origin: .person)
            rig.fake.hang(BrowserHostOp.appearance)
            try await rig.service.setAppearance(params(rig, .dark)) // returns while the op is parked
            #expect(await rig.tabNow()?.appearance == .dark)
            #expect(await rig.until { sent(rig) == [Self.message("dark")] }, "the op reached the host and is parked")
            #expect(await rig.service.appearanceTails.count == 1, "the apply is still in flight")
            rig.answer(BrowserHostOp.appearance)
            await rig.service.appearanceIdle()
            #expect(await rig.service.appearanceTails.isEmpty)
            #expect(await rig.tabNow()?.appearance == .dark)
        }
    }

    @Test func aFailedApplyStillAnswersSuccessAndKeepsTheValue() async throws {
        try await withRig { rig in
            try await rig.service.reload(rig.target, origin: .person)
            rig.fake.reply(for: BrowserHostOp.appearance, ok: false, code: "invalidRequest", message: "no")
            try await set(rig, .dark)
            #expect(await rig.tabNow()?.appearance == .dark)
            #expect(sent(rig).count == 1)
        }
    }

    @Test func anUnknownTabIsNotFoundAndNothingIsSent() async throws {
        try await withRig { rig in
            let ghost = BrowserTabID(host: BrowserServiceTests.host, local: "ghost")
            do {
                try await rig.service.setAppearance(BrowserSetAppearanceParams(tabID: ghost, appearance: .dark))
                Issue.record("expected notFound")
            } catch let error as ProtocolError {
                #expect(error.code == .notFound)
            }
            #expect(rig.fake.launchCount == 0)
        }
    }

    @Test func theOverrideDoesNotTakeTheTabOverFromAPerson() async throws {
        try await withRig { rig in
            try await rig.service.reload(rig.target, origin: .person)
            try await set(rig, .dark)
            #expect(await rig.tabNow()?.agentActive == nil)
        }
    }

    @Test func applyingTheOverrideKeepsTheMirroredHostOriginPersonAndSendsNoCdp() async throws {
        try await withRig { rig in
            try await rig.service.reload(rig.target, origin: .person)
            try await set(rig, .dark)
            try await set(rig, nil)
            #expect(sent(rig) == [Self.message("dark"), Self.message("")])
            #expect(rig.fake.requests(op: BrowserHostOp.cdp).isEmpty, "never the agent's cdp path")
            let mirrored = await rig.client.tabs.first { $0.id == rig.tab.local }
            #expect(mirrored?.origin == .person)
            #expect(await rig.tabNow()?.agentActive == nil)
        }
    }

    @Test func anOlderHostAnsweringUnknownOpKeepsTheValueAndTheOrigin() async throws {
        try await withRig { rig in
            try await rig.service.reload(rig.target, origin: .person)
            rig.fake.reply(for: BrowserHostOp.appearance, ok: false, code: "unknownOp", message: "unknown op appearance")
            try await set(rig, .dark)
            #expect(await rig.tabNow()?.appearance == .dark)
            #expect(await rig.client.tabs.first { $0.id == rig.tab.local }?.origin == .person)
        }
    }

    @Test func theRequestCarriesExactlyTheSchemeArgument() {
        for (appearance, scheme) in [(BrowserAppearance.light, "light"), (.dark, "dark"), (nil, "")] {
            let request = BrowserService.appearanceRequest(tab: BrowserTabID(host: BrowserServiceTests.host, local: "t1"), appearance: appearance)
            #expect(request.op == "appearance")
            #expect(request.tab == "t1")
            #expect(request.args == ["scheme": scheme])
        }
    }
}
