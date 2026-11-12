import Foundation
import PercolatorProtocol
import Synchronization
import Testing
@testable import PercolatorCore

/// `BrowserMedia` of a tab's inspector surface (#418, ADR 0003): its own session beside the page's (same connection and
/// tab), `encode` on `<tab>#inspector`, ended `tabGone` by `inspectorClosed` or the host's end of the surface (never
/// parked: the daemon never reopens an inspector), detached by surface.
extension BrowserMediaTests {
    static let inspectorHostID = BrowserHostSurface.inspector(of: "t1")

    @Test func theInspectorStreamsBesideThePageAndEndsAlone() async throws {
        try await withRig { rig in
            let page = try await rig.attach()
            let inspector = try await rig.attach(surface: .inspector)
            #expect(page.streamID != inspector.streamID && inspector.epoch == 1, "its own stream, not a supersede of the page's")
            #expect(await rig.media.sessionCount(connection: rig.connection) == 2)
            await rig.start(page)
            await rig.start(inspector)
            #expect(await rig.sent() == [rig.encode("m1"), rig.encode("m2", tab: Self.inspectorHostID)])
            await rig.media.inspectorClosed(Self.tab("t1"), epoch: 1)
            #expect(await pollUntil {
                rig.inbox.ended == [BrowserMediaEnded(tabID: Self.tab("t1"), streamID: inspector.streamID, reason: .tabGone)]
            })
            #expect(await rig.sent().last == .stop(sid: "m2"))
            #expect(await rig.media.sessionCount() == 1)
            #expect(rig.ids.owner(connection: rig.connection, id: inspector.streamID) == nil)
            // The page streams on.
            rig.host.current?.emit("m1", keyframe: true)
            #expect(await pollUntil { rig.inbox.frames.count == 1 })
            await rig.media.inspectorClosed(Self.tab("t1"), epoch: 1)
            #expect(await rig.media.sessionCount() == 1, "a second close: nothing")
            // The closed inspector can't be attached again; a later one is a new stream from epoch 1 again.
            await #expect(throws: ProtocolError.self) { try await rig.attach(surface: .inspector) }
            rig.host.setInspectorEpoch(2)
            let again = try await rig.attach(surface: .inspector)
            #expect(again.epoch == 1)
        }
    }

    /// The host ended the surface's encoder: gone with the surface, never parked for a `ctx` (the liveness check is the
    /// page's) and never `hostUnavailable`.
    @Test func theHostEndingTheSurfaceEndsTheStreamNotParksIt() async throws {
        try await withRig { rig in
            let page = try await rig.attach()
            let inspector = try await rig.attach(surface: .inspector)
            await rig.start(page)
            await rig.start(inspector)
            rig.host.hold(.isLive)
            rig.host.current?.end("m2", reason: "tabClosed")
            #expect(await pollUntil { rig.inbox.ended.map(\.reason) == [.tabGone] })
            #expect(rig.host.waiting(.isLive) == 0)
            #expect(await rig.sent().count == 2, "retired host-side: no stop")
            rig.host.release(.isLive)
            let third = try await rig.attach(surface: .inspector)
            await rig.start(third)
            #expect(rig.host.inspectorsGone.isEmpty, "a closed surface (`tabClosed`) ends with its `inspector.closed`")
            rig.host.current?.end("m3", reason: "unknownTab")
            #expect(await pollUntil { rig.inbox.ended.map(\.reason) == [.tabGone, .tabGone] })
            #expect(await pollUntil { rig.host.inspectorsGone == [1] }, "no surface and no close: the inspector itself is gone")
            #expect(await rig.media.sessionCount() == 1)
            // A page crash ends the page's encoder `tabClosed`: parked as before, the inspector's ctx changes nothing.
            rig.host.current?.end("m1", reason: "tabClosed")
            #expect(await pollUntil { await rig.media.isParked(connection: rig.connection, tab: Self.tab("t1")) })
        }
    }

    /// The inspector closed while its attach awaited `prepare`: refused, nothing registered; the page's attach racing
    /// it registers.
    @Test func anInspectorAttachRacingItsCloseRegistersNothing() async throws {
        try await withRig { rig in
            rig.host.hold(.prepare)
            let inspector = Mutex<Result<BrowserMediaAttached, any Error>?>(nil)
            let page = Mutex<Result<BrowserMediaAttached, any Error>?>(nil)
            Task {
                let result: Result<BrowserMediaAttached, any Error>
                do { result = .success(try await rig.attach(surface: .inspector)) } catch { result = .failure(error) }
                inspector.withLock { $0 = result }
            }
            Task {
                let result: Result<BrowserMediaAttached, any Error>
                do { result = .success(try await rig.attach()) } catch { result = .failure(error) }
                page.withLock { $0 = result }
            }
            #expect(await pollUntil { rig.host.waiting(.prepare) == 2 })
            await rig.media.inspectorClosed(Self.tab("t1"), epoch: 1)
            rig.host.release(.prepare)
            #expect(await pollUntil { inspector.withLock { $0 != nil } && page.withLock { $0 != nil } })
            switch inspector.withLock({ $0 }) {
            case .failure(let error as ProtocolError): #expect(error.code == .invalidRequest)
            default: Issue.record("attached a closed inspector")
            }
            if case .failure = page.withLock({ $0 }) { Issue.record("the page's attach was refused") }
            #expect(await rig.media.sessionCount() == 1)
            #expect(await rig.media.sid(connection: rig.connection, tab: Self.tab("t1"), surface: .inspector) == nil)
            // The tab going ends an inspector attach racing it the same way (`notFound`, like the page's).
            rig.host.hold(.prepare)
            Task { _ = try? await rig.attach(surface: .inspector) }
            #expect(await pollUntil { rig.host.waiting(.prepare) == 1 })
            await rig.media.tabGone(Self.tab("t1"))
            rig.host.release(.prepare)
            #expect(await pollUntil { await rig.media.sessionCount() == 0 })
        }
    }

    @Test func aDetachNamesItsSurface() async throws {
        try await withRig { rig in
            let page = try await rig.attach()
            let inspector = try await rig.attach(surface: .inspector)
            await rig.start(page)
            await rig.start(inspector)
            await rig.media.detach(BrowserMediaDetachParams(tabID: Self.tab("t1"), surface: .inspector), connection: rig.connection)
            #expect(await rig.sent().last == .stop(sid: "m2"))
            #expect(await rig.media.sessionCount() == 1)
            #expect(await rig.media.sid(connection: rig.connection, tab: Self.tab("t1")) == "m1")
            let again = try await rig.attach(surface: .inspector)
            #expect(again.epoch == 2, "the inspector's own epochs")
            await rig.media.detach(BrowserMediaDetachParams(tabID: Self.tab("t1")), connection: rig.connection)
            #expect(await rig.sent().last == .stop(sid: "m1"))
            #expect(await rig.media.sessionCount() == 1)
            #expect(rig.inbox.ended.isEmpty)
            // The tab going ends every surface.
            await rig.start(again)
            await rig.media.tabGone(Self.tab("t1"))
            #expect(await pollUntil { rig.inbox.ended.map(\.reason) == [.tabGone] })
            #expect(await rig.media.sessionCount() == 0)
        }
    }

    /// A lane `stop` on the inspector's stream ends only it.
    @Test func aLaneStopEndsOnlyItsSurface() async throws {
        try await withRig { rig in
            let page = try await rig.attach()
            let inspector = try await rig.attach(surface: .inspector)
            await rig.start(page)
            await rig.start(inspector)
            await rig.lane(.stop(.detached), inspector.streamID)
            #expect(await rig.sent().last == .stop(sid: "m2"))
            #expect(await rig.media.sid(connection: rig.connection, tab: Self.tab("t1")) == "m1")
        }
    }

    /// A close during `prepare` refuses only an attach of the closed inspector: one that prepared the reopened (newer)
    /// inspector registers, and a late close of the old one never ends the new one's stream.
    @Test func onlyTheClosedInspectorsEpochIsRefusedOrEnded() async throws {
        try await withRig { rig in
            rig.host.hold(.prepare)
            let outcome = Mutex<Result<BrowserMediaAttached, any Error>?>(nil)
            Task {
                let result: Result<BrowserMediaAttached, any Error>
                do { result = .success(try await rig.attach(surface: .inspector)) } catch { result = .failure(error) }
                outcome.withLock { $0 = result }
            }
            #expect(await pollUntil { rig.host.waiting(.prepare) == 1 })
            await rig.media.inspectorClosed(Self.tab("t1"), epoch: 1)
            rig.host.setInspectorEpoch(2)  // reopened before `prepare` looked
            rig.host.release(.prepare)
            #expect(await pollUntil { outcome.withLock { $0 != nil } })
            let attached = try #require(try outcome.withLock { $0 }?.get())
            await rig.start(attached)
            #expect(await rig.sent() == [rig.encode("m1", tab: Self.inspectorHostID)])
            await rig.media.inspectorClosed(Self.tab("t1"), epoch: 1)
            #expect(await rig.media.sessionCount() == 1 && rig.inbox.ended.isEmpty, "an older inspector's close")
            await rig.media.inspectorClosed(Self.tab("t1"), epoch: 2)
            #expect(await pollUntil { rig.inbox.ended.map(\.reason) == [.tabGone] })
        }
    }
}
