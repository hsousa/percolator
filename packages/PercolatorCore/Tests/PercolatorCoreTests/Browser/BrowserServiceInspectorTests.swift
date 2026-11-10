import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// The person's DevTools inspector of a tab (#416, ADR 0003) against `FakeBrowserHost`: open/close, live
/// `BrowserTab.inspector`, every lifecycle end, the surface's own requests and events, and no takeover.
@Suite(.timeLimit(.minutes(1))) struct BrowserServiceInspectorTests {
    typealias Rig = BrowserServiceTests.Rig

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

    func expectCode(_ code: ProtocolError.Code, sourceLocation: SourceLocation = #_sourceLocation, _ body: () async throws -> Void) async {
        await BrowserServiceTests().expectCode(code, sourceLocation: sourceLocation, body)
    }

    func surface(_ rig: Rig) -> String { BrowserHostSurface.inspector(of: rig.tab.local) }

    /// Emits `event` from the tab's inspector surface (id `<tab>#inspector`).
    func emitSurface(_ rig: Rig, _ event: String, _ data: [String: String]) {
        rig.fake.emit(BrowserHostEvent(event: event, tab: surface(rig), data: data))
    }

    /// Loads the tab, then opens its inspector.
    func open(_ rig: Rig) async throws {
        try await rig.service.reload(rig.target, origin: .person)
        try await rig.service.openInspector(rig.target)
    }

    func opens(_ rig: Rig) -> [BrowserHostRequest] { rig.fake.requests(op: BrowserHostOp.inspectorOpen) }

    // MARK: Open / close

    @Test func openSendsTheHostOpAndPublishesTheInspector() async throws {
        try await withRig { rig in
            try await open(rig)
            #expect(opens(rig).count == 1)
            #expect(opens(rig).first?.tab == rig.tab.local && opens(rig).first?.args.isEmpty == true, "the tab's id, no args")
            #expect(await rig.tabNow()?.inspector == BrowserInspector())
            #expect(await rig.tabNow()?.agentActive == nil)
            #expect(await rig.client.tabs.first { $0.id == rig.tab.local }?.origin == .person, "a person path: the tab stays the person's")
        }
    }

    @Test func openingAnUnloadedTabIsRefusedAndLaunchesNothing() async throws {
        try await withRig { rig in
            await expectCode(.invalidRequest) { try await rig.service.openInspector(rig.target) }
            #expect(rig.fake.launchCount == 0)
            #expect(await rig.tabNow()?.inspector == nil)
            let ghost = BrowserTabTarget(tabID: BrowserTabID(host: BrowserServiceTests.host, local: "ghost"))
            await expectCode(.notFound) { try await rig.service.openInspector(ghost) }
        }
    }

    @Test func aSecondOpenReturnsTheLiveOneAndConcurrentOpensShareOneSend() async throws {
        try await withRig { rig in
            try await rig.service.reload(rig.target, origin: .person)
            rig.fake.hang(BrowserHostOp.inspectorOpen)
            let service = rig.service, target = rig.target
            let first = Task { try await service.openInspector(target) }
            try #require(await rig.until { opens(rig).count == 1 })
            let second = Task { try await service.openInspector(target) }
            #expect(await rig.tabNow()?.inspector == nil, "published only once the host answered")
            rig.answer(BrowserHostOp.inspectorOpen)
            try await first.value
            try await second.value
            rig.fake.unhang(BrowserHostOp.inspectorOpen)
            try await service.openInspector(target)
            #expect(opens(rig).count == 1)
            #expect(await rig.tabNow()?.inspector == BrowserInspector())
        }
    }

    @Test func aRefusedOpenIsMappedAndLeavesNoInspector() async throws {
        try await withRig { rig in
            try await rig.service.reload(rig.target, origin: .person)
            rig.fake.reply(for: BrowserHostOp.inspectorOpen, ok: false, code: "tabLimit", message: "at most 16 inspectors")
            await expectCode(.invalidRequest) { try await rig.service.openInspector(rig.target) }
            #expect(await rig.tabNow()?.inspector == nil)
            #expect(await rig.service.inspectorCount == 0)
            rig.fake.reply(for: BrowserHostOp.inspectorOpen, ok: true)
            try await rig.service.openInspector(rig.target)
            #expect(opens(rig).count == 2, "a failed open is not remembered")
        }
    }

    @Test func closeSendsTheHostOpAndClears() async throws {
        try await withRig { rig in
            try await open(rig)
            try await rig.service.closeInspector(rig.target)
            try #require(await rig.until { rig.fake.requests(op: BrowserHostOp.inspectorClose).count == 1 })
            let close = try #require(rig.fake.requests(op: BrowserHostOp.inspectorClose).first)
            #expect(close.tab == rig.tab.local && close.args.isEmpty)
            #expect(await rig.tabNow()?.inspector == nil)
            #expect(await rig.service.inspectorCount == 0)
            // Closing again (or a tab that never had one) is fine and sends nothing.
            try await rig.service.closeInspector(rig.target)
            #expect(rig.fake.requests(op: BrowserHostOp.inspectorClose).count == 1)
        }
    }

    @Test func closingAnUnloadedTabSendsNothingAndLaunchesNothing() async throws {
        try await withRig { rig in
            try await rig.service.closeInspector(rig.target)
            #expect(rig.fake.launchCount == 0)
        }
    }

    /// Host writes aren't ordered across requests: a reopen right after a close must reach the host after the close.
    @Test func aReopenWaitsForTheCloseBeforeIt() async throws {
        try await withRig { rig in
            try await open(rig)
            rig.fake.hang(BrowserHostOp.inspectorClose)
            try await rig.service.closeInspector(rig.target)
            let service = rig.service, target = rig.target
            let reopen = Task { try await service.openInspector(target) }
            try #require(await rig.until { rig.fake.requests(op: BrowserHostOp.inspectorClose).count == 1 })
            try #require(await rig.until { await service.inspectorReopenWaiters == 1 })
            #expect(opens(rig).count == 1, "the reopen waits for the close's answer")
            rig.answer(BrowserHostOp.inspectorClose)
            try await reopen.value
            #expect(opens(rig).count == 2)
            #expect(await rig.tabNow()?.inspector == BrowserInspector())
        }
    }

    // MARK: Lifecycle

    @Test func theHostClosingItClearsTheInspector() async throws {
        try await withRig { rig in
            try await open(rig)
            emitSurface(rig, BrowserHostEventName.inspectorClosed, ["reason": "inspectorCrashed"])
            #expect(await rig.eventually { $0?.inspector == nil })
            #expect(await rig.service.inspectorCount == 0)
        }
    }

    @Test func aPageCrashClearsTheInspector() async throws {
        try await withRig { rig in
            try await open(rig)
            rig.emit(BrowserHostEventName.tabCrashed, [:])
            #expect(await rig.eventually { $0?.inspector == nil })
            rig.emit(BrowserHostEventName.ctx, ["id": "8"]) // the page comes back: the inspector does not
            #expect(await rig.eventually { $0?.contextID == 8 })
            #expect(await rig.tabNow()?.inspector == nil)
            #expect(opens(rig).count == 1)
        }
    }

    @Test func aHostCrashClearsTheInspectorAndTheRelaunchNeverReopensIt() async throws {
        try await withRig { rig in
            try await open(rig)
            rig.fake.crash()
            #expect(await rig.eventually { $0?.inspector == nil })
            try #require(await rig.until { await rig.client.status == .restarting })
            try await rig.service.reload(rig.target, origin: .person) // relaunch + replay
            #expect(rig.fake.launchCount == 2)
            try #require(await rig.until { await rig.service.hostLaunch == 2 })
            #expect(!rig.fake.received.contains { $0.launch == 2 && $0.request.op == BrowserHostOp.inspectorOpen })
            #expect(await rig.tabNow()?.inspector == nil)
        }
    }

    @Test func closingTheTabDropsTheInspector() async throws {
        try await withRig { rig in
            try await open(rig)
            try await rig.store.applyLayout(.closeTab(.browser(rig.tab)), to: rig.session.id)
            try #require(await rig.until { await rig.service.inspectorCount == 0 })
            try #require(await rig.until { rig.fake.requests(op: BrowserHostOp.tabDestroy).count == 1 })
        }
    }

    @Test func aReplayDroppedTabDropsTheInspector() async throws {
        try await withRig { rig in
            try await open(rig)
            rig.emit(BrowserHostEventName.tabDropped, ["reason": "blocked"])
            #expect(await rig.eventually { $0?.inspector == nil })
            #expect(await rig.service.inspectorCount == 0)
        }
    }

    @Test func anOpenInFlightWhenThePageCrashesIsNeverPublished() async throws {
        try await withRig { rig in
            try await rig.service.reload(rig.target, origin: .person)
            rig.fake.hang(BrowserHostOp.inspectorOpen)
            let service = rig.service, target = rig.target
            let request = Task { try await service.openInspector(target) }
            try #require(await rig.until { opens(rig).count == 1 })
            rig.emit(BrowserHostEventName.tabCrashed, [:])
            try #require(await rig.until { await service.inspectorCount == 0 })
            rig.answer(BrowserHostOp.inspectorOpen)
            await expectCode(.invalidRequest) { try await request.value }
            #expect(await rig.tabNow()?.inspector == nil)
        }
    }

    @Test func theInspectorIsNeverSaved() async throws {
        try await withRig { rig in
            try await open(rig)
            let restored = StateStore(paths: PercolatorPaths(root: rig.temp.url.appending(path: "home", directoryHint: .isDirectory)), hub: EventHub())
            try await restored.load()
            #expect(await restored.session(rig.session.id)?.browserTabs?.first?.inspector == nil)
        }
    }

    // MARK: Control

    @Test func openingAndUsingTheInspectorIsNoTakeoverAndAgentOpsContinue() async throws {
        try await withRig { rig in
            try await rig.service.navigate(BrowserNavigateParams(tabID: rig.tab, url: "https://a.test/x"), origin: .agent)
            #expect(await rig.tabNow()?.agentActive == true)
            try await rig.service.openInspector(rig.target)
            emitSurface(rig, BrowserHostEventName.ctx, ["id": "9"])
            #expect(await rig.eventually { $0?.inspector?.contextID == 9 })
            try await rig.service.input(BrowserInputParams(tabID: rig.tab, args: ["type": "mouse", "phase": "down", "x": "1", "y": "2"],
                                                           surface: .inspector))
            let click = BrowserRemoteInput.mouse(.init(type: .down, button: .left, x: 0.5, y: 0.5, clicks: 1, modifiers: 0))
            _ = try await rig.service.remoteInput(rig.tab, click, surface: .inspector)
            #expect(await rig.tabNow()?.agentActive == true)
            try await rig.service.navigate(BrowserNavigateParams(tabID: rig.tab, url: "https://a.test/y"), origin: .agent)
            #expect(rig.fake.requests(op: BrowserHostOp.nav).count == 1, "the agent's op ran, no browserTaken")
            #expect(await rig.tabNow()?.inspector?.contextID == 9)
        }
    }

    // MARK: Surface

    @Test func theSurfaceContextIsTheInspectorsAndNeverThePages() async throws {
        try await withRig { rig in
            try await rig.service.reload(rig.target, origin: .person)
            emitSurface(rig, BrowserHostEventName.ctx, ["id": "4"]) // no inspector open: ignored
            rig.emit(BrowserHostEventName.ctx, ["id": "3"])
            #expect(await rig.eventually { $0?.contextID == 3 })
            #expect(await rig.tabNow()?.inspector == nil)
            try await rig.service.openInspector(rig.target)
            emitSurface(rig, BrowserHostEventName.ctx, ["id": "9"])
            #expect(await rig.eventually { $0?.inspector?.contextID == 9 })
            #expect(await rig.tabNow()?.contextID == 3)
            emitSurface(rig, BrowserHostEventName.ctx, ["id": "x"])
            #expect(await rig.eventually { $0?.inspector == BrowserInspector() })
        }
    }

    /// A surface `ctx` folded before the open's answer is kept for the publish.
    @Test func aContextBeforeTheOpenAnswerIsKept() async throws {
        try await withRig { rig in
            try await rig.service.reload(rig.target, origin: .person)
            rig.fake.hang(BrowserHostOp.inspectorOpen)
            let service = rig.service, target = rig.target
            let request = Task { try await service.openInspector(target) }
            try #require(await rig.until { opens(rig).count == 1 })
            emitSurface(rig, BrowserHostEventName.ctx, ["id": "9"])
            try #require(await rig.until { await service.inspectorContext(rig.tab) == 9 })
            rig.answer(BrowserHostOp.inspectorOpen)
            try await request.value
            #expect(await rig.tabNow()?.inspector == BrowserInspector(contextID: 9))
        }
    }

    @Test func surfaceGeometryGoesToTheSurfaceAndLeavesThePageViewport() async throws {
        try await withRig { rig in
            rig.fake.reply(for: BrowserHostOp.geometry, ok: true, result: ["w": "800", "h": "600", "backing": "2"])
            _ = try await rig.service.geometry(BrowserGeometryParams(tabID: rig.tab, w: 800, h: 600, scale: 2))
            try await rig.service.openInspector(rig.target)
            rig.fake.reply(for: BrowserHostOp.geometry, ok: true, result: ["w": "800", "h": "300", "backing": "2"])
            let viewport = try await rig.service.geometry(BrowserGeometryParams(tabID: rig.tab, w: 799, h: 300, scale: 2, x: 1, y: 2, below: 7,
                                                                                surface: .inspector))
            #expect(viewport == BrowserViewport(w: 800, h: 300, scale: 2))
            let sent = try #require(rig.fake.requests(op: BrowserHostOp.geometry).last)
            #expect(sent.tab == surface(rig))
            #expect(sent.args == ["w": "799", "h": "300", "scale": "2", "x": "1", "y": "2", "below": "7"])
            #expect(await rig.tabNow()?.viewport == BrowserViewport(w: 800, h: 600, scale: 2), "the page's viewport is untouched")
        }
    }

    @Test func surfaceRequestsWithoutAnOpenInspectorAreRefusedAndSendNothing() async throws {
        try await withRig { rig in
            try await rig.service.reload(rig.target, origin: .person)
            await expectCode(.invalidRequest) {
                _ = try await rig.service.geometry(BrowserGeometryParams(tabID: rig.tab, w: 10, h: 10, surface: .inspector))
            }
            await expectCode(.invalidRequest) {
                try await rig.service.input(BrowserInputParams(tabID: rig.tab, args: ["type": "focus", "on": "true"], surface: .inspector))
            }
            await expectCode(.invalidRequest) { _ = try await rig.service.remoteInput(rig.tab, .copy, surface: .inspector) }
            let viewer = BrowserViewerAttachParams(tabID: rig.tab, attached: true, surface: .inspector)
            await expectCode(.invalidRequest) { try await rig.service.attachViewer(viewer, connection: UUID()) }
            #expect(rig.fake.requests.allSatisfy { $0.tab != surface(rig) })
        }
    }

    @Test func surfaceInputGoesToTheSurface() async throws {
        try await withRig { rig in
            try await open(rig)
            try await rig.service.input(BrowserInputParams(tabID: rig.tab, args: ["type": "focus", "on": "true"], surface: .inspector))
            #expect(rig.fake.requests(op: BrowserHostOp.input).last?.tab == surface(rig))
            rig.fake.reply(for: BrowserHostOp.remoteInput, ok: true, result: ["text": "sel"])
            #expect(try await rig.service.remoteInput(rig.tab, .copy, surface: .inspector) == BrowserSelection(text: "sel"))
            #expect(rig.fake.requests(op: BrowserHostOp.remoteInput).last?.tab == surface(rig))
            try await rig.service.input(BrowserInputParams(tabID: rig.tab, args: ["type": "focus", "on": "true"], surface: .page))
            #expect(rig.fake.requests(op: BrowserHostOp.input).last?.tab == rig.tab.local, "an explicit page surface is the page")
        }
    }

    @Test func surfaceViewersPlaceTheSurfaceOnFirstAttachAndLastDetachOnly() async throws {
        try await withRig { rig in
            try await open(rig)
            let a = UUID(), b = UUID()
            let attach = BrowserViewerAttachParams(tabID: rig.tab, attached: true, surface: .inspector)
            try await rig.service.attachViewer(attach, connection: a)
            try await rig.service.attachViewer(attach, connection: b)
            await rig.service.surfaceViewerSynced(rig.tab)
            func viewerSends() -> [BrowserHostRequest] { rig.fake.requests(op: BrowserHostOp.viewer).filter { $0.tab == surface(rig) } }
            #expect(viewerSends().map(\.args) == [["attached": "true"]])
            #expect(await !rig.service.isViewed(rig.tab), "the page's viewers (native UI) are another set")
            await rig.service.connectionEnded(a)
            try await rig.service.attachViewer(BrowserViewerAttachParams(tabID: rig.tab, attached: false, surface: .inspector), connection: b)
            await rig.service.surfaceViewerSynced(rig.tab)
            #expect(viewerSends().map(\.args) == [["attached": "true"], ["attached": "false"]])
        }
    }

    @Test func closingTheTabDropsItsSurfaceViewers() async throws {
        try await withRig { rig in
            try await open(rig)
            try await rig.service.attachViewer(BrowserViewerAttachParams(tabID: rig.tab, attached: true, surface: .inspector), connection: UUID())
            #expect(await rig.service.surfaceViewerCount(rig.tab) == 1)
            try await rig.store.applyLayout(.closeTab(.browser(rig.tab)), to: rig.session.id)
            try #require(await rig.until { await rig.service.surfaceViewerCount(rig.tab) == 0 })
        }
    }

    @Test func surfaceViewerEventsArePublishedWithTheirSurfaceAndNativeUIIsNot() async throws {
        try await withRig { rig in
            try await open(rig)
            let events = rig.hub.subscribe()
            emitSurface(rig, BrowserHostEventName.menu, ["id": "1", "kind": "context", "x": "1", "y": "2", "items": "[]"])
            emitSurface(rig, BrowserHostEventName.cursor, ["type": "2"])
            rig.emit(BrowserHostEventName.cursor, ["type": "3"])
            let seen = await BrowserServiceTests().viewers(events, count: 2)
            #expect(seen.map(\.kind) == [.cursor(2), .cursor(3)])
            #expect(seen.map(\.surface) == [.inspector, nil])
            #expect(await rig.service.nativePendingCount(rig.tab) == 0)
        }
    }

    @Test func aSurfacePopupOpensAPersonTabInTheSameSession() async throws {
        try await withRig { rig in
            try await open(rig)
            emitSurface(rig, BrowserHostEventName.popup, ["url": "https://b.test/blocked", "gesture": "true", "blocked": "local-network"])
            emitSurface(rig, BrowserHostEventName.popup, ["url": "https://b.test/nogesture", "gesture": "false"])
            emitSurface(rig, BrowserHostEventName.popup, ["url": "file:///etc/passwd", "gesture": "true"])
            rig.emit(BrowserHostEventName.popup, ["url": "https://b.test/page", "gesture": "true"]) // the page's: not this path
            emitSurface(rig, BrowserHostEventName.popup, ["url": "https://b.test/doc", "gesture": "true"])
            try #require(await rig.until { await rig.store.session(rig.session.id)?.browserTabs?.count == 2 })
            let tabs = try #require(await rig.store.session(rig.session.id)?.browserTabs)
            #expect(tabs.map(\.url) == ["https://a.test/", "https://b.test/doc"])
            #expect(tabs.last?.agentActive == nil)
        }
    }

    /// The host follows a page crash with `inspector.closed{crashed}` for the old surface: folded after a quick reopen, it
    /// must not end the new inspector.
    @Test func theCrashsTrailingCloseDoesNotEndAReopenedInspector() async throws {
        try await withRig { rig in
            try await open(rig)
            rig.emit(BrowserHostEventName.tabCrashed, [:])
            #expect(await rig.eventually { $0?.inspector == nil })
            try await rig.service.openInspector(rig.target)
            emitSurface(rig, BrowserHostEventName.inspectorClosed, ["reason": "crashed"])
            emitSurface(rig, BrowserHostEventName.ctx, ["id": "9"]) // the new surface's, folded after the stale close
            #expect(await rig.eventually { $0?.inspector?.contextID == 9 })
            emitSurface(rig, BrowserHostEventName.inspectorClosed, ["reason": "crashed"]) // a real one now
            #expect(await rig.eventually { $0?.inspector == nil })
        }
    }

    /// The host answering `unknownTab` for the surface (its end never reached the daemon): the inspector is gone.
    @Test func aSurfaceTheHostNoLongerKnowsClearsTheInspector() async throws {
        try await withRig { rig in
            try await open(rig)
            rig.fake.reply(for: BrowserHostOp.geometry, ok: false, code: "unknownTab", message: "no inspector")
            await expectCode(.invalidRequest) {
                _ = try await rig.service.geometry(BrowserGeometryParams(tabID: rig.tab, w: 10, h: 10, surface: .inspector))
            }
            #expect(await rig.tabNow()?.inspector == nil)
            #expect(await rig.service.inspectorCount == 0)
        }
    }

    @Test func aSurfaceRefusalIsMappedAndKeepsTheInspector() async throws {
        try await withRig { rig in
            try await open(rig)
            rig.fake.reply(for: BrowserHostOp.geometry, ok: false, code: "invalidRequest", message: "bad size")
            await expectCode(.invalidRequest) {
                _ = try await rig.service.geometry(BrowserGeometryParams(tabID: rig.tab, w: 10, h: 10, surface: .inspector))
            }
            #expect(await rig.tabNow()?.inspector == BrowserInspector())
        }
    }

    /// A crashed host is never relaunched for an inspector: the open is refused until a request brings the host back.
    @Test func openingWhileTheHostIsDownIsUnavailableAndLaunchesNothing() async throws {
        try await withRig { rig in
            try await rig.service.reload(rig.target, origin: .person)
            rig.fake.crash()
            try #require(await rig.until { await rig.client.status == .restarting })
            await expectCode(.browserUnavailable) { try await rig.service.openInspector(rig.target) }
            #expect(rig.fake.launchCount == 1)
            #expect(await rig.service.inspectorCount == 0)
        }
    }

    /// A viewer still attached when the inspector ended is placed again on the next one.
    @Test func attachedViewersArePlacedOnAReopenedInspector() async throws {
        try await withRig { rig in
            try await open(rig)
            try await rig.service.attachViewer(BrowserViewerAttachParams(tabID: rig.tab, attached: true, surface: .inspector), connection: UUID())
            emitSurface(rig, BrowserHostEventName.inspectorClosed, ["reason": "disconnected"])
            #expect(await rig.eventually { $0?.inspector == nil })
            try await rig.service.openInspector(rig.target)
            await rig.service.surfaceViewerSynced(rig.tab)
            let sends = rig.fake.requests(op: BrowserHostOp.viewer).filter { $0.tab == surface(rig) }
            #expect(sends.map(\.args) == [["attached": "true"], ["attached": "true"]])
        }
    }

    /// `host.lost` ends inspectors of the lost host and older; `ready` of launch n those before n. One opened on a newer
    /// host whose `ready` isn't folded yet survives both.
    @Test func hostEndsClearOnlyInspectorsOfTheirOwnOrOlderHosts() {
        #expect(BrowserService.inspectorEnded(launch: 1, through: 1))
        #expect(BrowserService.inspectorEnded(launch: 1, through: 2))
        #expect(!BrowserService.inspectorEnded(launch: 3, through: 2))
        #expect(BrowserService.inspectorEnded(launch: 3, through: nil), "no host known: everything")
    }

    @Test func inspectorMediaIsRefusedForNow() async throws {
        try await withRig { rig in
            try await open(rig)
            await rig.service.installMedia(ids: VideoStreamIDs())
            let params = BrowserMediaAttachParams(tabID: rig.tab, maxPixels: 4096, maxFps: 30, codecs: [.h264], surface: .inspector)
            await expectCode(.invalidRequest) { _ = try await rig.service.attachMedia(params, connection: UUID()) }
        }
    }
}
