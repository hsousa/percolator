import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// `BrowserMedia` recovery (#317 final review): the relaunch kick after a non-fused host crash, a renderer crash whose
/// `tabClosed` folds after the page's `ctx`, a late reconnect while the host recovers, local control refusals, the
/// outbox after an abandon.
extension BrowserMediaTests {
    /// `host.lost{restarting}` with a started session and no request coming: one kick after `relaunchDelay` (1 s default)
    /// relaunches the host; its `ready` restarts the session with a new sid, no ended envelope.
    @Test func aCrashWithStartedVideoRelaunchesTheHost() async throws {
        try await withRig { rig in
            let attached = try await rig.attach()
            await rig.start(attached)
            await rig.media.hostLost(fused: false)
            #expect(await rig.media.relaunchPending)
            await rig.clock.waitForSleepers(2) // the tick + the kick
            #expect(rig.host.relaunches == 0, "not before the delay")
            rig.clock.advance(by: .seconds(1))
            #expect(await pollUntil { rig.host.relaunches == 1 })
            #expect(await pollUntil { await rig.media.relaunchPending == false })
            await rig.media.hostRestarted()
            #expect(await rig.sent() == [rig.encode("m2")])
            #expect(rig.inbox.ended.isEmpty && rig.host.relaunches == 1)
        }
    }

    /// The kick failed (fused meanwhile, no app): no `ready` will come, the started session ends `hostUnavailable`.
    @Test func aFailedRelaunchEndsTheStartedVideo() async throws {
        try await withRig { rig in
            let attached = try await rig.attach()
            await rig.start(attached)
            rig.host.failRelaunch(ProtocolError(code: .browserUnavailable, message: "fused"))
            await rig.media.hostLost(fused: false)
            await rig.clock.waitForSleepers(2)
            rig.clock.advance(by: .seconds(1))
            #expect(await pollUntil { rig.inbox.ended == [BrowserMediaEnded(tabID: Self.tab("t1"), streamID: attached.streamID, reason: .hostUnavailable)] })
            #expect(await rig.media.sessionCount() == 0)
        }
    }

    /// A `ready` (a request relaunched the host first) cancels the kick; no started session = no kick.
    @Test func aReadyBeforeTheKickCancelsIt() async throws {
        try await withRig { rig in
            let unstarted = try await rig.attach("t2")
            await rig.media.hostLost(fused: false)
            #expect(await rig.media.relaunchPending == false, "nothing started: nothing to bring back")
            let attached = try await rig.attach()
            await rig.start(attached)
            await rig.media.hostLost(fused: false)
            #expect(await rig.media.relaunchPending)
            await rig.media.hostRestarted()
            #expect(await rig.media.relaunchPending == false)
            await rig.clock.waitForSleepers(1)
            rig.clock.advance(by: .seconds(2))
            #expect(await rig.sent() == [rig.encode("m2")])
            #expect(rig.host.relaunches == 0)
            _ = unstarted
        }
    }

    /// Renderer crash, the page's `ctx` folded BEFORE the media `tabClosed` (two connections): the record finds the page
    /// already back and restarts at once. The crash generation is used up: a later `tabClosed` whose `tab.crashed` has
    /// not folded yet parks again (waits for its `ctx`).
    @Test func aTabClosedAfterThePagesCtxRestartsAtOnce() async throws {
        try await withRig { rig in
            let attached = try await rig.attach()
            await rig.start(attached)
            let fake = try #require(rig.host.current)
            await rig.media.pageCrashed(Self.tab("t1"))
            await rig.media.pageReady(Self.tab("t1"))
            fake.end("m1", reason: "tabClosed")
            #expect(await pollUntil { await rig.sent() == [rig.encode("m1"), rig.encode("m2")] })
            #expect(await rig.media.isParked(connection: rig.connection, tab: Self.tab("t1")) == false)
            #expect(rig.inbox.ended.isEmpty)
            fake.end("m2", reason: "tabClosed")
            #expect(await pollUntil { await rig.media.isParked(connection: rig.connection, tab: Self.tab("t1")) })
            #expect(await rig.sent().count == 2)
            await rig.media.pageCrashed(Self.tab("t1"))
            await rig.media.pageReady(Self.tab("t1"))
            #expect(await pollUntil { await rig.sent() == [rig.encode("m1"), rig.encode("m2"), rig.encode("m3")] })
            // The usual order (record, then ctx) used the crash generation up: the next record with no crash folded parks.
            fake.end("m3", reason: "tabClosed")
            #expect(await pollUntil { await rig.media.isParked(connection: rig.connection, tab: Self.tab("t1")) })
            #expect(await rig.sent().count == 3)
        }
    }

    /// The 500 ms reconnect after a dropped media connection finds no host yet (its `host.lost` has not folded): while the
    /// client may recover, the sessions are kept for the coming `ready`; when it cannot, they end `hostUnavailable`.
    @Test func aLateReconnectKeepsSessionsWhileTheHostRecovers() async throws {
        try await withRig { rig in
            let attached = try await rig.attach()
            await rig.start(attached)
            let first = try #require(rig.host.current)
            rig.host.setAvailable(false)
            rig.host.setRecovering(true)
            first.drop()
            #expect(await pollUntil { await rig.media.reconnectPending })
            await rig.clock.waitForSleepers(2)
            rig.clock.advance(by: .milliseconds(500))
            #expect(await pollUntil { await rig.media.reconnectPending == false })
            await rig.media.controlsSent()
            #expect(rig.inbox.ended.isEmpty)
            #expect(await rig.media.sessionCount() == 1)
            rig.host.setAvailable(true)
            await rig.media.hostRestarted()
            #expect(await rig.sent() == [rig.encode("m2")])
            // No host to come (fused/stopped): the same miss ends them.
            let second = try #require(rig.host.current)
            rig.host.setAvailable(false)
            rig.host.setRecovering(false)
            second.drop()
            #expect(await pollUntil { await rig.media.reconnectPending })
            await rig.clock.waitForSleepers(2)
            rig.clock.advance(by: .milliseconds(500))
            #expect(await pollUntil { rig.inbox.ended.map(\.reason) == [.hostUnavailable] })
        }
    }

    /// A control refused locally (`HostMediaControl.isValid`, `.host(invalidRequest)`, nothing written) is dropped: the
    /// media connection stays, later controls go out.
    @Test func aLocallyRefusedControlIsDroppedNotALostConnection() async throws {
        try await withRig { rig in
            let attached = try await rig.attach()
            await rig.start(attached)
            let fake = try #require(rig.host.current)
            fake.refuse { if case .stop = $0 { true } else { false } }
            await rig.media.detach(BrowserMediaDetachParams(tabID: Self.tab("t1")), connection: rig.connection)
            await rig.media.controlsSent()
            #expect(await rig.media.reconnectPending == false)
            #expect(fake.isClosed == false)
            let two = try await rig.attach("t2")
            await rig.start(two)
            #expect(await rig.sent() == [rig.encode("m1"), rig.encode("m2", tab: "t2")], "the refused stop dropped, the next sent")
            #expect(rig.host.opens == 1)
        }
    }

    /// At most `maxSessionsPerConnection` sessions per connection (a supersede of an attached tab still works; another
    /// connection is not affected).
    @Test func attachesPerConnectionAreCapped() async throws {
        try await withRig { rig in
            for n in 0..<BrowserMedia.maxSessionsPerConnection { _ = try await rig.attach("t\(n)") }
            await #expect(throws: ProtocolError.self) { _ = try await rig.attach("extra") }
            #expect(try await rig.attach("t0").epoch == 2)
            _ = try await rig.attach("extra", connection: UUID())
            #expect(await rig.media.sessionCount(connection: rig.connection) == BrowserMedia.maxSessionsPerConnection)
        }
    }

    /// An abandon drops every unacked frame: the queued deltas of that gap go with them (never delivered).
    @Test func anAbandonPurgesTheQueuedDeltas() async throws {
        try await withRig(gated: true) { rig in
            let attached = try await rig.attach()
            await rig.start(attached)
            let fake = try #require(rig.host.current)
            fake.emit("m1", keyframe: true)
            fake.emit("m1")
            fake.emit("m1")
            #expect(await pollUntil { rig.inbox.parkedCount == 1 })
            #expect(await rig.records(3))
            #expect(await rig.media.outboxBytes(connection: rig.connection, tab: Self.tab("t1")) > 0)
            await rig.clock.waitForSleepers(2) // the tick + the delivery's stall timer
            rig.clock.advance(by: .milliseconds(500))
            #expect(await pollUntil { await rig.media.outboxBytes(connection: rig.connection, tab: Self.tab("t1")) == 0 })
            rig.inbox.open()
            await rig.media.controlsSent()
            #expect(await pollUntil { await rig.sent().contains(.keyframe(sid: "m1")) })
            #expect(await pollUntil { rig.inbox.frames.count == 1 })
            await rig.media.controlsSent()
            #expect(rig.inbox.frames.count == 1, "only the frame already in flight")
        }
    }
}
