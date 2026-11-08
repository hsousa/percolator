import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// `BrowserService` native UI (#344): viewers per connection, host native requests to them, validated answers back,
/// cancellations (host, detach, connection drop, host loss, tab end). Same rig as `BrowserServiceTests`.
extension BrowserServiceTests {
    private static let itemA = #"{"cmd":1,"title":"A","enabled":true,"checked":false,"sep":false}"#

    /// Reload + a live layer, so viewer events are published.
    private func live(_ rig: Rig) async throws {
        try await rig.service.reload(rig.target, origin: .person)
        rig.emit(BrowserHostEventName.ctx, ["id": "5"])
        #expect(await rig.eventually { $0?.contextID == 5 })
    }

    @Test func theHostHearsTheFirstAttachAndTheLastDetachOnly() async throws {
        try await withRig { rig in
            try await rig.service.reload(rig.target, origin: .person)
            let a = UUID(), b = UUID()
            let attach = BrowserViewerAttachParams(tabID: rig.tab, attached: true)
            let detach = BrowserViewerAttachParams(tabID: rig.tab, attached: false)
            try await rig.service.attachViewer(attach, connection: a)
            try await rig.service.attachViewer(attach, connection: b)
            try await rig.service.attachViewer(attach, connection: a)
            await rig.service.viewerSynced(rig.tab)
            #expect(rig.fake.requests(op: BrowserHostOp.viewer).map(\.args) == [["attached": "true"]])
            try await rig.service.attachViewer(detach, connection: a)
            await rig.service.viewerSynced(rig.tab)
            #expect(rig.fake.requests(op: BrowserHostOp.viewer).count == 1, "b still views it")
            try await rig.service.attachViewer(detach, connection: b)
            await rig.service.viewerSynced(rig.tab)
            #expect(rig.fake.requests(op: BrowserHostOp.viewer).map(\.args) == [["attached": "true"], ["attached": "false"]])
            #expect(rig.fake.requests(op: BrowserHostOp.viewer).allSatisfy { $0.tab == rig.tab.local })
        }
    }

    /// Viewer-state sends never overtake each other: each one sends the state current at its turn (a repeat is not sent).
    @Test func viewerStateSendsAreOrdered() async throws {
        try await withRig { rig in
            try await rig.service.reload(rig.target, origin: .person)
            let viewer = UUID()
            rig.fake.hang(BrowserHostOp.viewer)
            try await rig.service.attachViewer(BrowserViewerAttachParams(tabID: rig.tab, attached: true), connection: viewer)
            #expect(await rig.until { rig.fake.requests(op: BrowserHostOp.viewer).count == 1 })
            for attached in [false, true, false] {
                try await rig.service.attachViewer(BrowserViewerAttachParams(tabID: rig.tab, attached: attached), connection: viewer)
            }
            // Barrier: all three later sends are parked behind the first (still held by the fake).
            #expect(await rig.until { await rig.service.viewerSyncsWaiting == 3 })
            #expect(rig.fake.requests(op: BrowserHostOp.viewer).count == 1, "the later sends wait for the first")
            rig.fake.unhang(BrowserHostOp.viewer)
            rig.answer(BrowserHostOp.viewer)
            await rig.service.viewerSynced(rig.tab)
            #expect(rig.fake.requests(op: BrowserHostOp.viewer).map(\.args) == [["attached": "true"], ["attached": "false"]])
        }
    }

    @Test func anAttachBeforeTheHostTabExistsReachesTheHostRightAfterTheCreate() async throws {
        try await withRig { rig in
            try await rig.service.attachViewer(BrowserViewerAttachParams(tabID: rig.tab, attached: true), connection: UUID())
            await rig.service.viewerSynced(rig.tab)
            #expect(rig.fake.requests(op: BrowserHostOp.viewer).isEmpty && rig.fake.launchCount == 0, "no host tab: nothing sent, nothing launched")
            try await rig.service.reload(rig.target, origin: .person)
            #expect(await rig.until { rig.fake.requests(op: BrowserHostOp.viewer).count == 1 })
            let ops = rig.fake.received.map(\.request.op).filter { $0 == BrowserHostOp.tabCreate || $0 == BrowserHostOp.viewer }
            #expect(ops == [BrowserHostOp.tabCreate, BrowserHostOp.viewer])
        }
    }

    /// A relaunched host starts without viewers: the client replays the tab's right after its create.
    @Test func aRelaunchedHostIsToldTheViewerAgain() async throws {
        try await withRig { rig in
            try await rig.service.reload(rig.target, origin: .person)
            try await rig.service.attachViewer(BrowserViewerAttachParams(tabID: rig.tab, attached: true), connection: UUID())
            await rig.service.viewerSynced(rig.tab)
            rig.fake.crash()
            #expect(await rig.until { await rig.client.status == .restarting })
            try await rig.service.reload(rig.target, origin: .person)
            let second = rig.fake.received.filter { $0.launch == 2 }.map(\.request)
            #expect(second.map(\.op) == [BrowserHostOp.tabCreate, BrowserHostOp.viewer, BrowserHostOp.reload])
            #expect(second.dropFirst().first?.args == ["attached": "true"])
            #expect(await rig.service.isViewed(rig.tab))
        }
    }

    @Test func attachingAGoneTabFailsDetachingOneIsFine() async throws {
        try await withRig { rig in
            let ghost = BrowserTabID(host: Self.host, local: "ghost")
            await expectCode(.notFound) {
                try await rig.service.attachViewer(BrowserViewerAttachParams(tabID: ghost, attached: true), connection: UUID())
            }
            try await rig.service.attachViewer(BrowserViewerAttachParams(tabID: ghost, attached: false), connection: UUID())
            #expect(!(await rig.service.isViewed(ghost)) && rig.fake.launchCount == 0)
        }
    }

    @Test func withoutAHostAppNativeRequestsAreUnavailable() async throws {
        let rig = try await Rig.make()
        let service = BrowserService(store: rig.store, hub: rig.hub, client: nil)
        await service.start()
        await expectCode(.browserUnavailable) {
            try await service.attachViewer(BrowserViewerAttachParams(tabID: rig.tab, attached: true), connection: UUID())
        }
        await expectCode(.browserUnavailable) {
            try await service.answerNative(BrowserNativeAnswerParams(tabID: rig.tab, id: 1, answer: .index(-1)), connection: UUID())
        }
        await service.connectionEnded(UUID())
        await service.stop()
        await rig.teardown()
    }

    @Test func aDroppedConnectionStopsViewingEveryTab() async throws {
        try await withRig { rig in
            let second = try await rig.store.openBrowserTab(url: "https://b.test/", region: .side, in: rig.session.id,
                                                            newID: BrowserTabID(host: Self.host, local: "c"))
            try await rig.service.reload(rig.target, origin: .person)
            try await rig.service.reload(BrowserTabTarget(tabID: second), origin: .person)
            let viewer = UUID(), other = UUID()
            try await rig.service.attachViewer(BrowserViewerAttachParams(tabID: rig.tab, attached: true), connection: viewer)
            try await rig.service.attachViewer(BrowserViewerAttachParams(tabID: second, attached: true), connection: viewer)
            try await rig.service.attachViewer(BrowserViewerAttachParams(tabID: second, attached: true), connection: other)
            await rig.service.connectionEnded(viewer)
            await rig.service.viewerSynced(rig.tab)
            await rig.service.viewerSynced(second)
            let sent = rig.fake.requests(op: BrowserHostOp.viewer).map { "\($0.tab ?? "") \($0.args["attached"] ?? "")" }
            #expect(sent.sorted() == ["b false", "b true", "c true"])
            await rig.service.connectionEnded(UUID())
            #expect(rig.fake.requests(op: BrowserHostOp.viewer).count == 3)
        }
    }

    /// The last viewer's connection drops with a prompt open: the host hears the detach (it cancels the prompt), the
    /// daemon forgets it and publishes its cancellation; a late answer from that connection is refused.
    @Test func aDroppedViewerCancelsItsOpenRequests() async throws {
        try await withRig { rig in
            try await live(rig)
            let viewer = UUID()
            try await rig.service.attachViewer(BrowserViewerAttachParams(tabID: rig.tab, attached: true), connection: viewer)
            let events = rig.hub.subscribe()
            rig.emit(BrowserHostEventName.permission, ["id": "3", "origin": "o", "kinds": #"["camera"]"#])
            #expect(await rig.until { await rig.service.nativePendingCount(rig.tab) == 1 })
            await rig.service.connectionEnded(viewer)
            let seen = await viewers(events, count: 2)
            #expect(seen.map(\.kind) == [.permission(BrowserPermission(id: 3, origin: "o", kinds: ["camera"])), .nativeCancelled(3)])
            await rig.service.viewerSynced(rig.tab)
            #expect(rig.fake.requests(op: BrowserHostOp.viewer).map(\.args) == [["attached": "true"], ["attached": "false"]])
            #expect(await rig.service.nativePendingCount(rig.tab) == 0)
            #expect(!(await rig.service.isViewed(rig.tab)))
            await expectCode(.invalidRequest) {
                try await rig.service.answerNative(.init(tabID: rig.tab, id: 3, answer: .allow(true)), connection: viewer)
            }
            #expect(rig.fake.requests(op: BrowserHostOp.answer).isEmpty)
        }
    }

    @Test func aNativeRequestReachesTheViewerAndItsAnswerTheHost() async throws {
        try await withRig { rig in
            try await live(rig)
            let viewer = UUID()
            try await rig.service.attachViewer(BrowserViewerAttachParams(tabID: rig.tab, attached: true), connection: viewer)
            let events = rig.hub.subscribe()
            rig.emit(BrowserHostEventName.menu, ["kind": "context", "id": "7", "x": "10", "y": "20", "items": "[\(Self.itemA),\(Self.itemA)]"])
            let seen = await viewers(events, count: 1)
            #expect(seen.first?.kind == .menu(BrowserMenu(id: 7, kind: .context, x: 10, y: 20,
                                                          items: [BrowserMenuItem(title: "A"), BrowserMenuItem(title: "A")])))
            #expect(seen.first?.sessionID == rig.session.id && seen.first?.tabID == rig.tab)
            try await rig.service.answerNative(BrowserNativeAnswerParams(tabID: rig.tab, id: 7, answer: .index(1)), connection: viewer)
            #expect(rig.fake.requests(op: BrowserHostOp.answer).map(\.args) == [["id": "7", "index": "1"]])
            await expectCode(.invalidRequest) {
                try await rig.service.answerNative(BrowserNativeAnswerParams(tabID: rig.tab, id: 7, answer: .index(1)), connection: viewer)
            }
            #expect(rig.fake.requests(op: BrowserHostOp.answer).count == 1, "a duplicate never reaches the host")
        }
    }

    @Test func answersMustFitTheirRequestAndComeFromAViewer() async throws {
        try await withRig { rig in
            try await live(rig)
            let viewer = UUID()
            try await rig.service.attachViewer(BrowserViewerAttachParams(tabID: rig.tab, attached: true), connection: viewer)
            let events = rig.hub.subscribe()
            rig.emit(BrowserHostEventName.menu, ["kind": "context", "id": "1", "x": "0", "y": "0", "items": "[\(Self.itemA)]"])
            rig.emit(BrowserHostEventName.file, ["id": "2", "mode": "open", "exts": "[]"])
            rig.emit(BrowserHostEventName.permission, ["id": "3", "origin": "https://a.test", "kinds": #"["camera"]"#])
            #expect(await viewers(events, count: 3).count == 3)
            let refused: [(BrowserNativeAnswerParams, UUID)] = [
                (.init(tabID: rig.tab, id: 1, answer: .index(0)), UUID()),
                (.init(tabID: rig.tab, id: 99, answer: .index(0)), viewer),
                (.init(tabID: rig.tab, id: 1, answer: .index(1)), viewer),
                (.init(tabID: rig.tab, id: 1, answer: .index(-2)), viewer),
                (.init(tabID: rig.tab, id: 1, answer: .allow(true)), viewer),
                (.init(tabID: rig.tab, id: 2, answer: .paths(["relative"])), viewer),
                (.init(tabID: rig.tab, id: 2, answer: .paths(["/a", "/b"])), viewer),
                (.init(tabID: rig.tab, id: 2, answer: .paths(["/a\u{0}b"])), viewer),
                (.init(tabID: rig.tab, id: 2, answer: .paths(["/" + String(repeating: "a", count: 4096)])), viewer),
                (.init(tabID: rig.tab, id: 3, answer: .index(0)), viewer),
            ]
            for (params, connection) in refused {
                await expectCode(.invalidRequest) { try await rig.service.answerNative(params, connection: connection) }
            }
            #expect(rig.fake.requests(op: BrowserHostOp.answer).isEmpty)
            try await rig.service.answerNative(.init(tabID: rig.tab, id: 2, answer: .paths(["/Users/me/a é.png"])), connection: viewer)
            try await rig.service.answerNative(.init(tabID: rig.tab, id: 3, answer: .allow(false)), connection: viewer)
            #expect(rig.fake.requests(op: BrowserHostOp.answer).map(\.args)
                == [["id": "2", "paths": #"["/Users/me/a é.png"]"#], ["id": "3", "allow": "false"]])
        }
    }

    /// A multiple chooser takes up to `maxPaths` paths; one more is refused and the prompt stays open.
    @Test func aMultipleChooserTakesAtMostMaxPaths() async throws {
        try await withRig { rig in
            try await live(rig)
            let viewer = UUID()
            try await rig.service.attachViewer(BrowserViewerAttachParams(tabID: rig.tab, attached: true), connection: viewer)
            rig.emit(BrowserHostEventName.file, ["id": "2", "mode": "multiple", "exts": "[]"])
            #expect(await rig.until { await rig.service.nativePendingCount(rig.tab) == 1 })
            let many = (0...BrowserService.maxPaths).map { "/p\($0)" }
            await expectCode(.invalidRequest) {
                try await rig.service.answerNative(.init(tabID: rig.tab, id: 2, answer: .paths(many)), connection: viewer)
            }
            #expect(await rig.service.nativePendingCount(rig.tab) == 1, "a refused answer leaves the prompt open")
            try await rig.service.answerNative(.init(tabID: rig.tab, id: 2, answer: .paths(Array(many.dropLast()))), connection: viewer)
            #expect(rig.fake.requests(op: BrowserHostOp.answer).count == 1)
        }
    }

    /// A prompt id belongs to its tab: the same id on another tab the connection views is not it.
    @Test func anAnswerNamingAnotherTabIsRefused() async throws {
        try await withRig { rig in
            let second = try await rig.store.openBrowserTab(url: "https://b.test/", region: .side, in: rig.session.id,
                                                            newID: BrowserTabID(host: Self.host, local: "c"))
            try await live(rig)
            try await rig.service.reload(BrowserTabTarget(tabID: second), origin: .person)
            let viewer = UUID()
            try await rig.service.attachViewer(BrowserViewerAttachParams(tabID: rig.tab, attached: true), connection: viewer)
            try await rig.service.attachViewer(BrowserViewerAttachParams(tabID: second, attached: true), connection: viewer)
            rig.emit(BrowserHostEventName.permission, ["id": "4", "origin": "o", "kinds": #"["camera"]"#])
            #expect(await rig.until { await rig.service.nativePendingCount(rig.tab) == 1 })
            await expectCode(.invalidRequest) {
                try await rig.service.answerNative(.init(tabID: second, id: 4, answer: .allow(true)), connection: viewer)
            }
            #expect(rig.fake.requests(op: BrowserHostOp.answer).isEmpty)
            #expect(await rig.service.nativePendingCount(rig.tab) == 1)
        }
    }

    /// One viewer answers: the answer reaches the host and every viewer hears `nativeCancelled` (a second local viewer
    /// of the tab drops its UI); a viewer may also answer `dismiss` (any kind).
    @Test func anAnswerDismissesTheOtherViewersUI() async throws {
        try await withRig { rig in
            try await live(rig)
            let a = UUID(), b = UUID()
            try await rig.service.attachViewer(BrowserViewerAttachParams(tabID: rig.tab, attached: true), connection: a)
            try await rig.service.attachViewer(BrowserViewerAttachParams(tabID: rig.tab, attached: true), connection: b)
            let events = rig.hub.subscribe()
            rig.emit(BrowserHostEventName.permission, ["id": "6", "origin": "o", "kinds": #"["camera"]"#])
            rig.emit(BrowserHostEventName.menu, ["kind": "context", "id": "7", "x": "0", "y": "0", "items": "[\(Self.itemA)]"])
            #expect(await viewers(events, count: 2).count == 2)
            let after = rig.hub.subscribe()
            try await rig.service.answerNative(.init(tabID: rig.tab, id: 6, answer: .allow(true)), connection: a)
            try await rig.service.answerNative(.init(tabID: rig.tab, id: 7, answer: .dismiss), connection: b)
            #expect(await viewers(after, count: 2).map(\.kind) == [.nativeCancelled(6), .nativeCancelled(7)])
            #expect(rig.fake.requests(op: BrowserHostOp.answer).map(\.args) == [["id": "6", "allow": "true"], ["id": "7", "dismiss": "true"]])
            #expect(await rig.service.nativePendingCount(rig.tab) == 0)
        }
    }

    /// Two viewers answering the same prompt at once: one answer reaches the host, the other is `invalidRequest`.
    @Test func racingViewersAnswerOnce() async throws {
        try await withRig { rig in
            try await live(rig)
            let a = UUID(), b = UUID()
            try await rig.service.attachViewer(BrowserViewerAttachParams(tabID: rig.tab, attached: true), connection: a)
            try await rig.service.attachViewer(BrowserViewerAttachParams(tabID: rig.tab, attached: true), connection: b)
            rig.emit(BrowserHostEventName.permission, ["id": "6", "origin": "o", "kinds": #"["camera"]"#])
            #expect(await rig.until { await rig.service.nativePendingCount(rig.tab) == 1 })
            let service = rig.service, tab = rig.tab
            async let first: Bool = (try? await service.answerNative(.init(tabID: tab, id: 6, answer: .allow(true)), connection: a)) != nil
            async let second: Bool = (try? await service.answerNative(.init(tabID: tab, id: 6, answer: .allow(false)), connection: b)) != nil
            let results = await [first, second]
            #expect(results.filter { $0 }.count == 1)
            #expect(rig.fake.requests(op: BrowserHostOp.answer).count == 1)
        }
    }

    @Test func aNativeRequestNobodyViewsIsRefusedAtOnce() async throws {
        try await withRig { rig in
            try await live(rig)
            rig.emit(BrowserHostEventName.file, ["id": "4", "mode": "multiple", "exts": "[]"])
            rig.emit(BrowserHostEventName.menu, ["kind": "context", "id": "5", "items": "garbage"])
            rig.emit(BrowserHostEventName.permission, ["id": "6", "origin": "o", "kinds": #"["camera"]"#])
            #expect(await rig.until { rig.fake.requests(op: BrowserHostOp.answer).count == 3 })
            #expect(Set(rig.fake.requests(op: BrowserHostOp.answer).map(\.args))
                == [["id": "4", "dismiss": "true"], ["id": "5", "dismiss": "true"], ["id": "6", "dismiss": "true"]],
                "a permission nobody views is dismissed, never denied (a deny sticks to the origin)")
        }
    }

    /// Past `maxNativePending` open requests a tab's next one is refused at once (a page can't grow the daemon's state).
    @Test func excessNativeRequestsAreRefused() async throws {
        try await withRig { rig in
            try await live(rig)
            try await rig.service.attachViewer(BrowserViewerAttachParams(tabID: rig.tab, attached: true), connection: UUID())
            for id in 1...(BrowserService.maxNativePending + 1) {
                rig.emit(BrowserHostEventName.permission, ["id": "\(id)", "origin": "o", "kinds": #"["camera"]"#])
            }
            #expect(await rig.until { rig.fake.requests(op: BrowserHostOp.answer).count == 1 })
            #expect(rig.fake.requests(op: BrowserHostOp.answer).first?.args == ["id": "\(BrowserService.maxNativePending + 1)", "dismiss": "true"])
            #expect(await rig.service.nativePendingCount(rig.tab) == BrowserService.maxNativePending)
        }
    }

    /// Malformed requests and a crashed page's are refused, never published; a fresh layer's next one is.
    @Test func aMalformedOrStaleNativeRequestIsRefusedNotPublished() async throws {
        try await withRig { rig in
            try await live(rig)
            try await rig.service.attachViewer(BrowserViewerAttachParams(tabID: rig.tab, attached: true), connection: UUID())
            let events = rig.hub.subscribe()
            rig.emit(BrowserHostEventName.menu, ["kind": "context", "id": "8", "x": "1", "y": "1", "items": "[]"])
            rig.emit(BrowserHostEventName.file, ["id": "9", "mode": "upload", "exts": "[]"])
            rig.emit(BrowserHostEventName.menu, ["kind": "context", "x": "1", "y": "1", "items": "[]"])  // no id: nothing to answer
            rig.emit(BrowserHostEventName.tabCrashed, ["status": "crashed", "code": "1"])
            rig.emit(BrowserHostEventName.permission, ["id": "10", "origin": "o", "kinds": #"["camera"]"#])
            #expect(await rig.until { rig.fake.requests(op: BrowserHostOp.answer).count == 3 })
            #expect(Set(rig.fake.requests(op: BrowserHostOp.answer).map(\.args))
                == [["id": "8", "dismiss": "true"], ["id": "9", "dismiss": "true"], ["id": "10", "dismiss": "true"]])
            rig.emit(BrowserHostEventName.ctx, ["id": "6"])
            rig.emit(BrowserHostEventName.permission, ["id": "11", "origin": "o", "kinds": #"["camera"]"#])
            let seen = await viewers(events, count: 1)
            #expect(seen.map(\.kind) == [.permission(BrowserPermission(id: 11, origin: "o", kinds: ["camera"]))])
        }
    }

    @Test func hostCancellationsAndALostHostDismissTheViewersUI() async throws {
        try await withRig { rig in
            try await live(rig)
            let viewer = UUID()
            try await rig.service.attachViewer(BrowserViewerAttachParams(tabID: rig.tab, attached: true), connection: viewer)
            let events = rig.hub.subscribe()
            rig.emit(BrowserHostEventName.permission, ["id": "3", "origin": "o", "kinds": #"["camera"]"#])
            rig.emit(BrowserHostEventName.nativeCancelled, ["id": "3"])
            rig.emit(BrowserHostEventName.nativeCancelled, ["id": "3"])  // again: nothing
            rig.emit(BrowserHostEventName.menu, ["kind": "context", "id": "4", "x": "1", "y": "1", "items": "[\(Self.itemA)]"])
            #expect(await rig.until { await rig.service.nativePendingCount(rig.tab) == 1 })
            rig.fake.crash()
            let seen = await viewers(events, count: 4)
            #expect(seen.map(\.kind) == [
                .permission(BrowserPermission(id: 3, origin: "o", kinds: ["camera"])), .nativeCancelled(3),
                .menu(BrowserMenu(id: 4, kind: .context, x: 1, y: 1, items: [BrowserMenuItem(title: "A")])), .nativeCancelled(4),
            ])
            await expectCode(.invalidRequest) {
                try await rig.service.answerNative(.init(tabID: rig.tab, id: 4, answer: .index(0)), connection: viewer)
            }
        }
    }

    @Test func closingATabDropsItsViewersAndOpenRequests() async throws {
        try await withRig { rig in
            try await live(rig)
            let viewer = UUID()
            try await rig.service.attachViewer(BrowserViewerAttachParams(tabID: rig.tab, attached: true), connection: viewer)
            let events = rig.hub.subscribe()
            rig.emit(BrowserHostEventName.file, ["id": "5", "mode": "open", "exts": "[]"])
            #expect(await viewers(events, count: 1).count == 1)
            try await rig.store.applyLayout(.closeTab(.browser(rig.tab)), to: rig.session.id)
            #expect(await rig.until { await rig.service.hostTabCount == 0 })
            #expect(await rig.service.nativePendingCount(rig.tab) == 0)
            #expect(!(await rig.service.isViewed(rig.tab)))
        }
    }

    /// Archiving the session or removing its project ends the host tab: its open prompts are published cancelled and
    /// its viewers dropped.
    @Test(arguments: [false, true]) func archiveOrProjectRemovalCancelsOpenRequests(removeProject: Bool) async throws {
        try await withRig { rig in
            try await live(rig)
            try await rig.service.attachViewer(BrowserViewerAttachParams(tabID: rig.tab, attached: true), connection: UUID())
            let events = rig.hub.subscribe()
            rig.emit(BrowserHostEventName.permission, ["id": "7", "origin": "o", "kinds": #"["camera"]"#])
            #expect(await rig.until { await rig.service.nativePendingCount(rig.tab) == 1 })
            if removeProject {
                try await rig.store.removeProject(rig.session.projectID)
            } else {
                try await rig.store.updateSession(rig.session.id) { $0.status = .archived }
            }
            let seen = await viewers(events, count: 2)
            #expect(seen.map(\.kind).last == .nativeCancelled(7))
            #expect(await rig.until { await rig.service.hostTabCount == 0 })
            #expect(await rig.service.nativePendingCount(rig.tab) == 0)
            #expect(!(await rig.service.isViewed(rig.tab)))
        }
    }

    /// A host native event repeating an id that is open: dropped (not refused: that would answer the open prompt, not
    /// published again); the open prompt stays answerable.
    @Test func aRepeatedOpenIDIsDroppedSilently() async throws {
        try await withRig { rig in
            try await live(rig)
            let viewer = UUID()
            try await rig.service.attachViewer(BrowserViewerAttachParams(tabID: rig.tab, attached: true), connection: viewer)
            let events = rig.hub.subscribe()
            rig.emit(BrowserHostEventName.permission, ["id": "3", "origin": "o", "kinds": #"["camera"]"#])
            rig.emit(BrowserHostEventName.menu, ["kind": "context", "id": "3", "x": "1", "y": "1", "items": "[\(Self.itemA)]"])
            rig.emit(BrowserHostEventName.file, ["id": "3", "mode": "upload", "exts": "[]"])  // malformed too: still dropped
            rig.emit(BrowserHostEventName.permission, ["id": "4", "origin": "o", "kinds": #"["camera"]"#])  // marker
            let seen = await viewers(events, count: 2)
            #expect(seen.map(\.kind) == [.permission(BrowserPermission(id: 3, origin: "o", kinds: ["camera"])),
                                         .permission(BrowserPermission(id: 4, origin: "o", kinds: ["camera"]))])
            await rig.service.refusalsSent()
            #expect(rig.fake.requests(op: BrowserHostOp.answer).isEmpty)
            #expect(await rig.service.nativePendingCount(rig.tab) == 2)
            try await rig.service.answerNative(.init(tabID: rig.tab, id: 3, answer: .allow(true)), connection: viewer)
            #expect(rig.fake.requests(op: BrowserHostOp.answer).map(\.args) == [["id": "3", "allow": "true"]])
        }
    }

    /// The host crashed after sending a request nobody views: its refusal goes nowhere (no relaunch for it, no restart
    /// budget spent: the client stays `.restarting` with one launch).
    @Test func aRefusalForACrashedHostNeverRelaunchesIt() async throws {
        try await withRig { rig in
            try await live(rig)
            rig.emit(BrowserHostEventName.permission, ["id": "4", "origin": "o", "kinds": #"["camera"]"#])
            rig.fake.crash()
            #expect(await rig.until { await rig.client.status == .restarting })
            // `host.lost` folded (live state cleared): the permission event, folded before it, queued its refusal.
            #expect(await rig.eventually { $0?.contextID == nil })
            await rig.service.refusalsSent()
            #expect(rig.fake.launchCount == 1)
            #expect(await rig.client.status == .restarting)
            // A refusal folded after the crash (gated: no host of its launch) sends nothing on any later host either.
            try await rig.service.reload(rig.target, origin: .person)
            #expect(rig.fake.received.filter { $0.launch == 2 }.allSatisfy { $0.request.op != BrowserHostOp.answer })
        }
    }

    /// An answer racing a crash: the prompt is gone (`invalidRequest`), the host is not relaunched for it.
    @Test func anAnswerAfterACrashNeverRelaunchesTheHost() async throws {
        try await withRig { rig in
            try await live(rig)
            let viewer = UUID()
            try await rig.service.attachViewer(BrowserViewerAttachParams(tabID: rig.tab, attached: true), connection: viewer)
            rig.emit(BrowserHostEventName.permission, ["id": "4", "origin": "o", "kinds": #"["camera"]"#])
            #expect(await rig.until { await rig.service.nativePendingCount(rig.tab) == 1 })
            rig.fake.crash()
            #expect(await rig.until { await rig.client.status == .restarting })
            await expectCode(.invalidRequest) {
                try await rig.service.answerNative(.init(tabID: rig.tab, id: 4, answer: .allow(true)), connection: viewer)
            }
            #expect(rig.fake.launchCount == 1)
            #expect(await rig.client.status == .restarting)
            #expect(rig.fake.requests(op: BrowserHostOp.answer).isEmpty)
        }
    }
}
