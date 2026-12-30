import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// The inspector as video (#418) through `BrowserService`: attach needs the open inspector, encodes its surface, and
/// every way the service ends the inspector ends that stream `tabGone` while the page's stream goes on.
extension BrowserServiceInspectorTests {
    static let pixels = 1280 * 720

    func mediaParams(_ rig: Rig, surface: BrowserSurface? = .inspector) -> BrowserMediaAttachParams {
        BrowserMediaAttachParams(tabID: rig.tab, maxPixels: Self.pixels, maxFps: 30, codecs: [.h264], surface: surface)
    }

    /// Attaches `surface` on `connection` and starts its lane; returns once its host encoder runs.
    func stream(_ rig: Rig, _ surface: BrowserSurface?, connection: UUID, inbox: MediaInbox) async throws -> BrowserMediaAttached {
        let media = try #require(await rig.service.media)
        let attached = try await rig.service.attachMedia(mediaParams(rig, surface: surface), connection: connection)
        let start = SimulatorLaneMessage.start(version: 1, epoch: attached.epoch, maxLongSide: 0, codecPrefs: [.h264])
        await media.route(connection: connection, data: TerminalData(frame: start.frame(streamID: attached.streamID))!, isRemote: false,
                          topics: [], send: inbox.send)
        #expect(await pollUntil { await media.sid(connection: connection, tab: rig.tab, surface: surface ?? .page) != nil })
        await media.controlsSent()
        return attached
    }

    func encodedTabs(_ rig: Rig) -> [String] {
        rig.fake.medias.flatMap(\.sent).compactMap { if case let .encode(tab, _, _, _, _, _, _) = $0 { tab } else { nil } }
    }

    @Test func inspectorVideoNeedsTheOpenInspectorAndEncodesItsSurface() async throws {
        try await withRig { rig in
            rig.fake.useFakeMedia()
            await rig.service.installMedia(ids: VideoStreamIDs())
            try await rig.service.reload(rig.target, origin: .person)
            await expectCode(.invalidRequest) { _ = try await rig.service.attachMedia(mediaParams(rig), connection: UUID()) }
            try await rig.service.openInspector(rig.target)
            let connection = UUID(), inbox = MediaInbox()
            let page = try await stream(rig, nil, connection: connection, inbox: inbox)
            let inspector = try await stream(rig, .inspector, connection: connection, inbox: inbox)
            #expect(page.streamID != inspector.streamID)
            #expect(encodedTabs(rig) == [rig.tab.local, surface(rig)])
            #expect(await rig.client.tabs.first { $0.id == rig.tab.local }?.origin == .person, "watching never hands the tab over")
        }
    }

    /// The host ended the inspector's video `unknownTab` (its surface is gone, no `inspector.closed` came): the inspector
    /// is cleared too, so clients collapse the pane instead of re-attaching to nothing.
    @Test func anInspectorStreamEndedUnknownTabClearsTheInspector() async throws {
        try await withRig { rig in
            rig.fake.useFakeMedia()
            await rig.service.installMedia(ids: VideoStreamIDs())
            let media = try #require(await rig.service.media)
            try await open(rig)
            let connection = UUID(), inbox = MediaInbox()
            _ = try await stream(rig, .inspector, connection: connection, inbox: inbox)
            let sid = try #require(await media.sid(connection: connection, tab: rig.tab, surface: .inspector))
            rig.fake.medias.last?.end(sid, reason: "unknownTab")
            #expect(await rig.eventually { $0?.inspector == nil })
            #expect(await rig.service.inspectorCount == 0)
            #expect(inbox.ended.map(\.reason) == [.tabGone])
        }
    }

    /// The host's `inspector.closed`, the person's close, a page crash and a host crash each end the inspector's stream
    /// (`tabGone`) and nothing else; the page's stream lives on (parked/restarted as before).
    @Test func everyInspectorEndEndsOnlyItsStream() async throws {
        let clock = ManualClock()
        try await withRig(hostClock: clock) { rig in
            rig.fake.useFakeMedia()
            await rig.service.installMedia(ids: VideoStreamIDs())
            let media = try #require(await rig.service.media)
            try await open(rig)
            let connection = UUID(), inbox = MediaInbox()
            _ = try await stream(rig, nil, connection: connection, inbox: inbox)
            func endsAlone(_ count: Int, _ end: () async throws -> Void, sourceLocation: SourceLocation = #_sourceLocation) async throws {
                let inspector = try await stream(rig, .inspector, connection: connection, inbox: inbox)
                try await end()
                #expect(await pollUntil { inbox.ended.count == count }, sourceLocation: sourceLocation)
                #expect(inbox.ended.last == BrowserMediaEnded(tabID: rig.tab, streamID: inspector.streamID, reason: .tabGone),
                        sourceLocation: sourceLocation)
                #expect(await media.sid(connection: connection, tab: rig.tab, surface: .inspector) == nil, sourceLocation: sourceLocation)
                #expect(await media.sessionCount(connection: connection) == 1, "the page's stays", sourceLocation: sourceLocation)
            }
            try await endsAlone(1) { emitSurface(rig, BrowserHostEventName.inspectorClosed, ["reason": "disconnected"]) }
            try await rig.service.openInspector(rig.target)
            try await endsAlone(2) { try await rig.service.closeInspector(rig.target) }
            try await rig.service.openInspector(rig.target)
            try await endsAlone(3) { rig.emit(BrowserHostEventName.tabCrashed, [:]) }
            rig.emit(BrowserHostEventName.ctx, ["id": "8"])
            #expect(await rig.eventually { $0?.contextID == 8 })
            try await rig.service.openInspector(rig.target)
            try await endsAlone(4) {
                rig.fake.crash()
                // Held on the manual clock: the page stream's relaunch kick would end it after 10 ms (#829).
                #expect(await rig.until { await rig.client.status == .restarting })
            }
            await clock.waitForSleepers()
            clock.advance(by: Rig.restartDelay)
            // The relaunch restarts the page's stream only: no encode of the old surface on the new host.
            try await rig.service.reload(rig.target, origin: .person)
            #expect(await pollUntil { await rig.client.launchCount == 2 })
            #expect(await pollUntil { encodedTabs(rig).last == rig.tab.local && rig.fake.medias.count >= 2 })
            #expect(rig.fake.medias.last.map { $0.sent.allSatisfy { if case let .encode(tab, _, _, _, _, _, _) = $0 { tab == rig.tab.local } else { true } } } == true)
            #expect(inbox.ended.count == 4)
        }
    }
}
