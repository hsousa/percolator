import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// `BrowserService` media + remote input (#317) on the `BrowserServiceTests` rig: remote input marshalling, selection,
/// takeover, errors; `attachMedia` through the service (host tab made, person origin), lifecycle hooks (forget, crash +
/// reload, relaunch, stop) reaching `BrowserMedia`.
extension BrowserServiceTests {
    private static let pixels = 1280 * 720

    private func attachParams(_ rig: Rig) -> BrowserMediaAttachParams {
        BrowserMediaAttachParams(tabID: rig.tab, maxPixels: Self.pixels, maxFps: 30, codecs: [.h264])
    }

    private func startLane(_ rig: Rig, _ attached: BrowserMediaAttached, connection: UUID, inbox: MediaInbox) async throws {
        let media = try #require(await rig.service.media)
        let start = SimulatorLaneMessage.start(version: 1, epoch: attached.epoch, maxLongSide: 0, codecPrefs: [.h264])
        await media.route(connection: connection, data: TerminalData(frame: start.frame(streamID: attached.streamID))!, isRemote: false,
                          topics: [], send: inbox.send)
    }

    // MARK: Remote input

    @Test func remoteInputSendsCanonicalArgsAndCopyReturnsTheSelection() async throws {
        try await withRig { rig in
            try await rig.service.reload(rig.target, origin: .person)
            let click = BrowserRemoteInput.mouse(.init(type: .down, button: .left, x: 1.5, y: 0.25, clicks: 1, modifiers: 8))
            #expect(try await rig.service.remoteInput(rig.tab, click) == nil)
            let sent = try #require(rig.fake.requests(op: BrowserHostOp.remoteInput).last)
            #expect(sent.tab == rig.tab.local)
            #expect(sent.args == ["type": "mouse", "phase": "down", "button": "left", "x": "1", "y": "0.25", "clicks": "1", "mods": "8"],
                    "validated (clamped) before marshalling")
            #expect(sent.args["origin"] == nil, "person origin: nothing flips the tab's origin")
            rig.fake.reply(for: BrowserHostOp.remoteInput, ok: true, result: ["text": "picked"])
            #expect(try await rig.service.remoteInput(rig.tab, .copy) == BrowserSelection(text: "picked"))
            #expect(try await rig.service.remoteInput(rig.tab, .cut) == BrowserSelection(text: "picked"))
            let big = String(repeating: "é", count: BrowserSelection.maxBytes / 2 + 3)
            rig.fake.reply(for: BrowserHostOp.remoteInput, ok: true, result: ["text": big])
            #expect(try await rig.service.remoteInput(rig.tab, .copy)?.text.utf8.count == BrowserSelection.maxBytes)
            rig.fake.reply(for: BrowserHostOp.remoteInput, ok: true, result: [:])
            #expect(try await rig.service.remoteInput(rig.tab, .copy) == BrowserSelection(text: ""))
            #expect(try await rig.service.remoteInput(rig.tab, .text("x")) == nil)
        }
    }

    @Test func remoteInputErrors() async throws {
        try await withRig { rig in
            await expectCode(.invalidRequest) { _ = try await rig.service.remoteInput(rig.tab, .text("a")) }
            #expect(rig.fake.requests(op: BrowserHostOp.remoteInput).isEmpty)
            try await rig.service.reload(rig.target, origin: .person)
            let bad: [BrowserRemoteInput] = [
                .mouse(.init(type: .down, button: .none, x: 0, y: 0, clicks: 1, modifiers: 0)),
                .mouse(.init(type: .move, button: .none, x: .nan, y: 0, clicks: 0, modifiers: 0)),
                .key(.init(type: .down, vk: 65, code: "KeyC", key: "c", text: "", modifiers: 8, commands: ["copy"])),
                .key(.init(type: .down, vk: 86, code: "KeyV", key: "v", text: "", modifiers: 8, commands: ["moveLeft", "paste"])),
                .key(.init(type: .down, vk: 9, code: "Tab", key: "Tab", text: "", modifiers: 0, commands: ["insertTab"])),
                .key(.init(type: .down, vk: 37, code: "ArrowLeft", key: "ArrowLeft", text: "", modifiers: 8, commands: ["moveLeft", "moveLeft"])),
                .key(.init(type: .down, vk: 37, code: "ArrowLeft", key: "ArrowLeft", text: "", modifiers: 8,
                           commands: Array(BrowserRemoteInput.allowedCommands.sorted().prefix(BrowserRemoteInput.maxCommands + 1)))),
                .text(String(repeating: "a", count: BrowserRemoteInput.maxTextBytes + 1)),
                .compose(.init(text: "ab", start: 2, end: 1)),
            ]
            for input in bad { await expectCode(.invalidRequest) { _ = try await rig.service.remoteInput(rig.tab, input) } }
            #expect(rig.fake.requests(op: BrowserHostOp.remoteInput).isEmpty, "refused before the host")
            rig.fake.reply(for: BrowserHostOp.remoteInput, ok: false, code: "invalidRequest", message: "malformed remote input")
            await expectCode(.invalidRequest) { _ = try await rig.service.remoteInput(rig.tab, .text("a")) }
            await expectCode(.notFound) { _ = try await rig.service.remoteInput(BrowserTabID(host: Self.host, local: "nope"), .text("a")) }
            // The raw-args path refuses a remote payload.
            await expectCode(.invalidRequest) { try await rig.service.input(BrowserInputParams(tabID: rig.tab, remote: .copy)) }
        }
    }

    /// Remote input is a person driving the page: it takes the tab over from the agent (copy only reads: it doesn't).
    @Test func remoteInputTakesOverLikePersonInputButCopyDoesNot() async throws {
        try await withRig { rig in
            try await rig.service.reload(rig.target, origin: .agent)
            #expect(await rig.tabNow()?.agentActive == true)
            _ = try await rig.service.remoteInput(rig.tab, .copy)
            #expect(await rig.tabNow()?.agentActive == true)
            _ = try await rig.service.remoteInput(rig.tab, .wheel(.init(x: 0.5, y: 0.5, dx: 0, dy: 1, modifiers: 0)))
            #expect(await rig.tabNow()?.agentActive == false)
            await expectCode(.browserTaken) { try await rig.service.back(rig.target, origin: .agent) }
        }
    }

    // MARK: Media through the service

    @Test func attachMediaMakesTheHostTabWithoutTakingOver() async throws {
        try await withRig { rig in
            rig.fake.useFakeMedia()
            await rig.service.installMedia(ids: VideoStreamIDs())
            try await rig.service.reload(rig.target, origin: .agent)
            let connection = UUID(), inbox = MediaInbox()
            let attached = try await rig.service.attachMedia(attachParams(rig), connection: connection)
            #expect(await rig.tabNow()?.agentActive == true, "a viewer watching is no takeover")
            try await startLane(rig, attached, connection: connection, inbox: inbox)
            let media = try #require(await rig.service.media)
            await media.controlsSent()
            #expect(rig.fake.medias.last?.sent == [.encode(tab: rig.tab.local, sid: "m1", bitrate: 4_000_000, fps: 30, maxPixels: Self.pixels)])
            try await rig.service.detachMedia(BrowserMediaDetachParams(tabID: rig.tab), connection: connection)
            #expect(await media.sessionCount() == 0)
            await expectCode(.notFound) {
                _ = try await rig.service.attachMedia(BrowserMediaAttachParams(tabID: BrowserTabID(host: Self.host, local: "nope"), maxPixels: Self.pixels,
                                                                               maxFps: 30, codecs: [.h264]), connection: connection)
            }
        }
    }

    @Test func attachMediaMakesAMissingHostTab() async throws {
        try await withRig { rig in
            await rig.service.installMedia(ids: VideoStreamIDs())
            _ = try await rig.service.attachMedia(attachParams(rig), connection: UUID())
            #expect(rig.fake.requests(op: BrowserHostOp.tabCreate).count == 1)
            #expect(await rig.service.hostTabCount == 1)
        }
    }

    @Test func noMediaWithoutAHostApp() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let paths = PercolatorPaths(root: temp.url)
        try paths.createDirectories()
        let hub = EventHub()
        let store = StateStore(paths: paths, hub: hub)
        let service = await BrowserService.make(store: store, hub: hub, home: temp.url, appURL: nil)
        #expect(await service.media == nil)
        await service.installMedia(ids: VideoStreamIDs())
        #expect(await service.media == nil, "no client: nothing to stream from")
        await expectCode(.browserUnavailable) {
            _ = try await service.attachMedia(BrowserMediaAttachParams(tabID: BrowserTabID(host: Self.host, local: "b"), maxPixels: Self.pixels,
                                                                       maxFps: 30, codecs: [.h264]), connection: UUID())
        }
        await expectCode(.browserUnavailable) {
            try await service.detachMedia(BrowserMediaDetachParams(tabID: BrowserTabID(host: Self.host, local: "b")), connection: UUID())
        }
    }

    /// Closing the tab ends its video (`tabGone`); a renderer crash parks it until the page's next `ctx`; a relaunched
    /// host restarts it with a new sid; `stop` ends it `stopped`.
    @Test func lifecycleHooksReachTheMedia() async throws {
        let clock = ManualClock()
        try await withRig(hostClock: clock) { rig in
            rig.fake.useFakeMedia()
            await rig.service.installMedia(ids: VideoStreamIDs())
            let media = try #require(await rig.service.media)
            try await live(rig, context: "5")
            let connection = UUID(), inbox = MediaInbox()
            let attached = try await rig.service.attachMedia(attachParams(rig), connection: connection)
            try await startLane(rig, attached, connection: connection, inbox: inbox)
            #expect(await pollUntil { await media.sid(connection: connection, tab: rig.tab) != nil })
            let sid1 = try #require(await media.sid(connection: connection, tab: rig.tab))
            await media.controlsSent()
            let first = try #require(rig.fake.medias.last)
            // Renderer crash: the host ends the encoder, the tab lives on: parked until the page is back.
            rig.emit(BrowserHostEventName.tabCrashed, [:])
            first.end(sid1, reason: "tabClosed")
            #expect(await pollUntil { await media.isParked(connection: connection, tab: rig.tab) })
            rig.emit(BrowserHostEventName.ctx, ["id": "9"])
            #expect(await pollUntil { await media.sid(connection: connection, tab: rig.tab).map { $0 != sid1 } ?? false })
            let sid2 = try #require(await media.sid(connection: connection, tab: rig.tab))
            #expect(inbox.ended.isEmpty, "the viewer keeps its last frame")
            // Host relaunch: `ready` of the new host = new media connection, a new sid.
            let opens = rig.fake.medias.count
            rig.fake.crash()
            await outlastRestart(rig, clock)
            try await live(rig, context: "7")
            #expect(await pollUntil { await media.sid(connection: connection, tab: rig.tab).map { $0 != sid2 } ?? false })
            #expect(rig.fake.medias.count > opens)
            #expect(await media.sessionCount() == 1 && inbox.ended.isEmpty)
            // The tab closes: `tabGone`.
            try await rig.store.applyLayout(.closeTab(.browser(rig.tab)), to: rig.session.id)
            #expect(await pollUntil { inbox.ended.map(\.reason) == [.tabGone] })
            #expect(await media.sessionCount() == 0)
            // Daemon stop: a started session ends `stopped`.
            let again = try await rig.store.openBrowserTab(url: "https://a.test/", region: .side, in: rig.session.id,
                                                           newID: BrowserTabID(host: Self.host, local: "c"))
            let second = try await rig.service.attachMedia(BrowserMediaAttachParams(tabID: again, maxPixels: Self.pixels, maxFps: 30, codecs: [.h264]),
                                                           connection: connection)
            try await startLane(rig, second, connection: connection, inbox: inbox)
            #expect(await pollUntil { await media.sid(connection: connection, tab: again) != nil })
            await rig.service.stop()
            #expect(await pollUntil { inbox.ended.map(\.reason) == [.tabGone, .stopped] })
        }
    }

    /// A crash keeps the video for the relaunch (`host.lost{restarting}`); a second crash soon after fuses the client
    /// (`host.lost{fused}`: no `ready` until `recover()`): the started session ends `hostUnavailable`.
    @Test func aFusedHostEndsTheVideo() async throws {
        let clock = ManualClock()
        try await withRig(hostClock: clock) { rig in
            rig.fake.useFakeMedia()
            await rig.service.installMedia(ids: VideoStreamIDs())
            let media = try #require(await rig.service.media)
            try await live(rig, context: "5")
            let connection = UUID(), inbox = MediaInbox()
            let attached = try await rig.service.attachMedia(attachParams(rig), connection: connection)
            try await startLane(rig, attached, connection: connection, inbox: inbox)
            #expect(await pollUntil { await media.sid(connection: connection, tab: rig.tab) != nil })
            rig.fake.crash()
            await outlastRestart(rig, clock)
            try await live(rig, context: "6")
            #expect(await media.sessionCount() == 1 && inbox.ended.isEmpty, "restarting: kept")
            rig.fake.crash()
            #expect(await pollUntil { await rig.client.status == .fused })
            #expect(await pollUntil { inbox.ended == [BrowserMediaEnded(tabID: rig.tab, streamID: attached.streamID, reason: .hostUnavailable)] })
            #expect(await media.sessionCount() == 0)
        }
    }

    /// A host crash (not fused) while a viewer only watches: no request comes, so the media's relaunch kick (after the
    /// client's `restartDelay`) relaunches the host and the session restarts with a new sid, no ended envelope.
    @Test func aCrashWithOnlyAViewerRelaunchesTheHost() async throws {
        try await withRig { rig in
            rig.fake.useFakeMedia()
            await rig.service.installMedia(ids: VideoStreamIDs())
            let media = try #require(await rig.service.media)
            try await live(rig, context: "5")
            let connection = UUID(), inbox = MediaInbox()
            let attached = try await rig.service.attachMedia(attachParams(rig), connection: connection)
            try await startLane(rig, attached, connection: connection, inbox: inbox)
            #expect(await pollUntil { await media.sid(connection: connection, tab: rig.tab) != nil })
            let sid1 = try #require(await media.sid(connection: connection, tab: rig.tab))
            let launches = await rig.client.launchCount
            rig.fake.crash()
            #expect(await pollUntil { await rig.client.launchCount > launches }, "relaunched without a request")
            #expect(await pollUntil { await media.sid(connection: connection, tab: rig.tab).map { $0 != sid1 } ?? false })
            #expect(inbox.ended.isEmpty && rig.fake.medias.count >= 2)
        }
    }

    /// Renderer crash where the page's `ctx` folds BEFORE the media `tabClosed` record: restarted at once, not parked.
    @Test func aCtxBeforeTheTabClosedRecordRestartsTheVideo() async throws {
        try await withRig { rig in
            rig.fake.useFakeMedia()
            await rig.service.installMedia(ids: VideoStreamIDs())
            let media = try #require(await rig.service.media)
            try await live(rig, context: "5")
            let connection = UUID(), inbox = MediaInbox()
            let attached = try await rig.service.attachMedia(attachParams(rig), connection: connection)
            try await startLane(rig, attached, connection: connection, inbox: inbox)
            #expect(await pollUntil { await media.sid(connection: connection, tab: rig.tab) != nil })
            let sid1 = try #require(await media.sid(connection: connection, tab: rig.tab))
            await media.controlsSent()
            let first = try #require(rig.fake.medias.last)
            rig.emit(BrowserHostEventName.tabCrashed, [:])
            rig.emit(BrowserHostEventName.ctx, ["id": "9"])
            #expect(await rig.eventually { $0?.contextID == 9 })
            first.end(sid1, reason: "tabClosed")
            #expect(await pollUntil { await media.sid(connection: connection, tab: rig.tab).map { $0 != sid1 } ?? false })
            #expect(await media.isParked(connection: connection, tab: rig.tab) == false)
            #expect(inbox.ended.isEmpty)
        }
    }

    /// `stop` marks the service stopped before awaiting the media: a second `stop` meanwhile returns at once, a request
    /// meanwhile is `browserUnavailable`.
    @Test func stopIsStoppedBeforeTheMediaStops() async throws {
        try await withRig { rig in
            rig.fake.useFakeMedia()
            await rig.service.installMedia(ids: VideoStreamIDs())
            let media = try #require(await rig.service.media)
            try await live(rig, context: "5")
            let connection = UUID(), inbox = MediaInbox(gated: true)
            let attached = try await rig.service.attachMedia(attachParams(rig), connection: connection)
            try await startLane(rig, attached, connection: connection, inbox: inbox)
            #expect(await pollUntil { await media.sid(connection: connection, tab: rig.tab) != nil })
            // The media's stop awaits its pump; a concurrent stop + attach run while it does.
            let first = Task { await rig.service.stop() }
            #expect(await pollUntil { await rig.service.isRunning == false })
            await rig.service.stop()
            await #expect(throws: ProtocolError.self) { _ = try await rig.service.attachMedia(attachParams(rig), connection: UUID()) }
            inbox.open()
            await first.value
        }
    }

    /// `BrowserMedia` holds the service weakly (`ServiceMediaHost`): the daemon's reference alone keeps it alive.
    @Test func theMediaDoesNotKeepTheServiceAlive() async throws {
        let temp = try TempDir()
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        try paths.createDirectories()
        let hub = EventHub()
        let store = StateStore(paths: paths, hub: hub)
        let client = BrowserHostClient(launcher: FakeBrowserHost(), bundledBuild: "build-1")
        weak var weakService: BrowserService?
        var media: BrowserMedia?
        do {
            let service = BrowserService(store: store, hub: hub, client: client)
            await service.installMedia(ids: VideoStreamIDs())
            media = await service.media
            weakService = service
        }
        #expect(media != nil)
        #expect(weakService == nil, "no service <-> media cycle")
        await expectCode(.browserUnavailable) {
            _ = try await media?.attach(BrowserMediaAttachParams(tabID: BrowserTabID(host: Self.host, local: "x"), maxPixels: Self.pixels,
                                                                 maxFps: 30, codecs: [.h264]), connection: UUID(), session: SessionID(host: Self.host, local: "s"))
        }
        await media?.stop()
        await client.stop()
    }

    /// After `fake.crash()` with started video: `.restarting` holds while the media's relaunch kick sleeps out
    /// `restartDelay` on the rig's `ManualClock` (on the real clock it lasts 10 ms and a loaded machine's poll misses it,
    /// #829); then the delay passes and the kick relaunches.
    private func outlastRestart(_ rig: Rig, _ clock: ManualClock, sourceLocation: SourceLocation = #_sourceLocation) async {
        #expect(await pollUntil { await rig.client.status == .restarting }, sourceLocation: sourceLocation)
        await clock.waitForSleepers()
        #expect(await rig.client.status == .restarting, "the kick waits out the delay", sourceLocation: sourceLocation)
        clock.advance(by: Rig.restartDelay)
    }

    /// Reload + a layer whose `ctx` was folded (so the host's `ready` before it was too).
    private func live(_ rig: Rig, context: String) async throws {
        try await rig.service.reload(rig.target, origin: .person)
        rig.emit(BrowserHostEventName.ctx, ["id": context])
        #expect(await rig.eventually { $0?.contextID == UInt32(context) })
    }
}
