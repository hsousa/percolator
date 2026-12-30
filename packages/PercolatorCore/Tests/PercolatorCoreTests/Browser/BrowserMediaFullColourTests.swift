import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// Full colour (HEVC 4:4:4) through `BrowserMedia` (#1528), on `BrowserMediaTests`' rig.
@Suite(.timeLimit(.minutes(1))) struct BrowserMediaFullColourTests {
    typealias Rig = BrowserMediaTests.Rig
    private static let tab = BrowserMediaTests.tab("t1")

    private func attach(_ rig: Rig, codecs: [SimulatorCodec] = [.hevc444, .h264]) async throws -> BrowserMediaAttached {
        let attached = try await rig.media.attach(BrowserMediaAttachParams(tabID: Self.tab, maxPixels: BrowserMediaTests.pixels, maxFps: 30,
                                                                           codecs: codecs, stills: true),
                                                  connection: rig.connection, session: BrowserMediaTests.session)
        await rig.start(attached)
        return attached
    }

    private func encodes(_ rig: Rig) async -> [(sid: String, fullColour: Bool)] {
        await rig.sent().compactMap { if case let .encode(_, sid, _, _, _, _, full) = $0 { (sid, full) } else { nil } }
    }

    private func codecs(_ rig: Rig) -> [SimulatorCodec] {
        rig.inbox.messages.compactMap { if case let .config(codec, _, _, _, _, _, _) = $0 { codec } else { nil } }
    }

    private func hevcKeyframe(_ sid: String, content: UInt32) -> HostMediaRecord {
        let payload = FakeHostMedia.nal(32 << 1, [1]) + FakeHostMedia.nal(33 << 1, [2]) + FakeHostMedia.nal(34 << 1, [3])
            + FakeHostMedia.nal(19 << 1, [7, 7])
        return HostMediaRecord(sid: sid, flags: HostMediaRecord.keyframe | HostMediaRecord.hevc | HostMediaRecord.content, ptsUs: 0,
                               width: 1280, height: 720, ltr: 0, crop: nil, content: content, payload: payload)
    }

    private func delta(_ sid: String, content: UInt32) -> HostMediaRecord {
        HostMediaRecord(sid: sid, flags: HostMediaRecord.content, ptsUs: 0, width: 1280, height: 720, ltr: 0, crop: nil, content: content,
                        payload: FakeHostMedia.nal(0x02, [3, 3]))
    }

    private func tick(_ rig: Rig) async {
        await rig.clock.waitForSleeper(dueWithin: .milliseconds(100))
        rig.clock.advance(by: .milliseconds(100))
        await rig.clock.waitForSleeper(dueWithin: .milliseconds(100))
    }

    /// A changing page, each frame acked at once, for up to `ticks` tenths of a second or until `sid` encodes. The last seq.
    @discardableResult
    private func play(_ rig: Rig, _ attached: BrowserMediaAttached, sid: String, from first: UInt32 = 0, ticks: Int = 90,
                      until next: String? = nil) async throws -> UInt32 {
        let fake = try #require(rig.host.current)
        var seq = first
        for step in 0 ..< ticks {
            if let next, await encodes(rig).contains(where: { $0.sid == next }) { break }
            let seen = rig.inbox.frames.count
            if step == 0, first == 0 { fake.emit(sid, keyframe: true) } else { fake.emitRaw(delta(sid, content: 1000 + seq)) }
            #expect(await pollUntil { rig.inbox.frames.count > seen })
            await rig.ack(attached, seq)
            seq += 1
            await tick(rig)
        }
        return seq
    }

    @Test func aGoodLinkGoesToFullColour() async throws {
        try await BrowserMediaTests().withRig { rig in
            let attached = try await attach(rig)
            #expect(await encodes(rig).map(\.fullColour) == [false], "H.264 first")
            try await play(rig, attached, sid: "m1", until: "m2")
            let encodes = await encodes(rig)
            #expect(encodes.map(\.sid) == ["m1", "m2"] && encodes.map(\.fullColour) == [false, true])
            let sent = await rig.sent()
            let start = try #require(sent.firstIndex { if case .encode(_, "m2", _, _, _, _, _) = $0 { true } else { false } })
            #expect(sent.firstIndex(of: .stop(sid: "m1")).map { $0 > start } == true, "the tab never stops casting")
            let fake = try #require(rig.host.current)
            fake.emitRaw(delta("m1", content: 5000))  // the old encoder's last word
            fake.emitRaw(hevcKeyframe("m2", content: 5001))
            #expect(await pollUntil { codecs(rig) == [.h264, .hevc444] })
            guard case let .config(_, 1280, 720, _, _, epoch, sets) = rig.inbox.configs.last else { Issue.record("no config"); return }
            #expect(epoch == attached.epoch && sets == [Data([64, 1]), Data([66, 2]), Data([68, 3])])
            #expect(await pollUntil { rig.inbox.frames.last?.payload == FakeHostMedia.nal(19 << 1, [7, 7]) })
        }
    }

    @Test func aViewerThatDidNotListItStaysOnH264() async throws {
        try await BrowserMediaTests().withRig { rig in
            let attached = try await attach(rig, codecs: [.h264])
            try await play(rig, attached, sid: "m1")
            #expect(await rig.media.senderState(connection: rig.connection, tab: Self.tab)?.bitrate == 50_000_000)
            #expect(await encodes(rig).map(\.sid) == ["m1"])
        }
    }

    @Test func aLinkThatDegradesDropsToH264() async throws {
        try await BrowserMediaTests().withRig { rig in
            let attached = try await attach(rig)
            try await play(rig, attached, sid: "m1", until: "m2")
            let fake = try #require(rig.host.current)
            fake.emitRaw(hevcKeyframe("m2", content: 5001))
            #expect(await pollUntil { codecs(rig).last == .hevc444 })
            // Nothing acked for more than 400 ms.
            for _ in 0 ..< 5 { await tick(rig) }
            #expect(await pollUntil { await encodes(rig).map(\.fullColour) == [false, true, false] })
            #expect(await !rig.sent().contains(.keyframe(sid: "m2")), "the new encoder starts with one")
            fake.emit("m3", keyframe: true)
            #expect(await pollUntil { codecs(rig) == [.h264, .hevc444, .h264] })
        }
    }

    /// The next video starts at the last one's rate (at most full colour's) and goes up at once: the same connection, or the same
    /// device on a new one; not another viewer, a minute later, or after a glance.
    @Test(arguments: [(device: nil, again: true, later: 1, bitrate: 16_000_000), ("phone", false, 59, 16_000_000),
                      (nil, false, 1, 4_000_000), ("phone", false, 61, 4_000_000)] as [(device: String?, again: Bool, later: Int, bitrate: Int)])
    func aViewerBackSoonStartsWhereItWas(device: String?, again: Bool, later: Int, bitrate: Int) async throws {
        try await BrowserMediaTests().withRig { rig in
            func open(_ connection: UUID) async throws -> BrowserMediaAttached {
                let attached = try await rig.media.attach(BrowserMediaAttachParams(tabID: Self.tab, maxPixels: BrowserMediaTests.pixels, maxFps: 30,
                                                                                   codecs: [.hevc444, .h264], stills: true),
                                                          connection: connection, session: BrowserMediaTests.session)
                let start = SimulatorLaneMessage.start(version: 1, epoch: attached.epoch, maxLongSide: 0, codecPrefs: [.h264])
                await rig.media.route(connection: connection, device: device, data: try #require(TerminalData(frame: start.frame(streamID: attached.streamID))),
                                      isRemote: false, topics: [], send: rig.inbox.send)
                await rig.media.controlsSent()
                return attached
            }
            let attached = try await open(rig.connection)
            try await play(rig, attached, sid: "m1", until: "m2")
            await rig.media.connectionEnded(rig.connection)
            rig.clock.advance(by: .seconds(later))
            let connection = again ? rig.connection : UUID()
            _ = try await open(connection)
            let last = await rig.sent().last { if case .encode = $0 { true } else { false } }
            guard case let .encode(_, _, started, _, _, _, full) = last else { Issue.record("no encoder"); return }
            #expect(started == bitrate && !full, "H.264 first all the same")
            #expect(await rig.media.senderState(connection: connection, tab: Self.tab)?.bitrate == bitrate)
        }
    }

    @Test func aGlanceIsNotRemembered() async throws {
        try await BrowserMediaTests().withRig { rig in
            let attached = try await attach(rig)
            try await play(rig, attached, sid: "m1", ticks: 25)
            await rig.media.detach(BrowserMediaDetachParams(tabID: Self.tab), connection: rig.connection)
            _ = try await attach(rig)
            #expect(await rig.media.senderState(connection: rig.connection, tab: Self.tab)?.bitrate == 4_000_000)
        }
    }

    /// The tab was full of encoders when it went down: refused, then started again once the old one had stopped.
    @Test func aRefusedStepDownStartsAgain() async throws {
        try await BrowserMediaTests().withRig { rig in
            let attached = try await attach(rig)
            try await play(rig, attached, sid: "m1", until: "m2")
            let fake = try #require(rig.host.current)
            fake.emitRaw(hevcKeyframe("m2", content: 5001))
            #expect(await pollUntil { codecs(rig).last == .hevc444 })
            for _ in 0 ..< 5 { await tick(rig) }
            #expect(await pollUntil { await encodes(rig).count == 3 })
            fake.end("m3", reason: "invalidRequest")
            #expect(await pollUntil { await encodes(rig).map(\.fullColour) == [false, true, false, false] })
            fake.end("m4", reason: "invalidRequest")
            #expect(await pollUntil { rig.inbox.ended.map(\.reason) == [.hostUnavailable] }, "no loop")
        }
    }

    /// The host has no 4:4:4 encoder (or no room for another): the stream goes on, and it isn't tried again.
    @Test(arguments: ["encoderFailed", "invalidRequest"]) func aHostThatCannotEncodeItGoesOnWithH264(reason: String) async throws {
        try await BrowserMediaTests().withRig { rig in
            let attached = try await attach(rig)
            let seq = try await play(rig, attached, sid: "m1", until: "m2")
            let fake = try #require(rig.host.current)
            fake.end("m2", reason: reason)
            #expect(await pollUntil { await encodes(rig).map(\.fullColour) == [false, true, false] })
            fake.emit("m3", keyframe: true)
            #expect(await pollUntil { rig.inbox.frames.count == Int(seq) + 1 })
            await rig.ack(attached, seq)
            try await play(rig, attached, sid: "m3", from: seq + 1, ticks: 50)
            #expect(await encodes(rig).count == 3)
            #expect(rig.inbox.ended.isEmpty)
        }
    }

    /// Its encoder starts but sends nothing: H.264 after two seconds, for good.
    @Test func aSilentFullColourEncoderIsReplaced() async throws {
        try await BrowserMediaTests().withRig { rig in
            let attached = try await attach(rig)
            let seq = try await play(rig, attached, sid: "m1", until: "m2")
            for _ in 0 ..< 18 { await tick(rig) }
            #expect(await encodes(rig).count == 2)
            for _ in 0 ..< 3 { await tick(rig) }
            #expect(await pollUntil { await encodes(rig).map(\.fullColour) == [false, true, false] })
            #expect(await rig.sent().contains(.stop(sid: "m2")))
            let seen = rig.inbox.frames.count
            try #require(rig.host.current).emit("m3", keyframe: true)
            #expect(await pollUntil { rig.inbox.frames.count > seen })
            await rig.ack(attached, seq)
            try await play(rig, attached, sid: "m3", from: seq + 1, ticks: 50)
            #expect(await encodes(rig).count == 3)
        }
    }

    /// A new host process must not start with HEVC (`encoder.h`), and a crashed page's next one starts over too.
    @Test func aNewHostStartsWithH264() async throws {
        try await BrowserMediaTests().withRig { rig in
            let attached = try await attach(rig)
            try await play(rig, attached, sid: "m1", until: "m2")
            await rig.media.hostRestarted()
            #expect(await encodes(rig).map(\.fullColour) == [false])
        }
    }

    @Test func aTabThatClosesInFullColourEnds() async throws {
        try await BrowserMediaTests().withRig { rig in
            let attached = try await attach(rig)
            try await play(rig, attached, sid: "m1", until: "m2")
            rig.host.markDead(Self.tab)
            try #require(rig.host.current).end("m2", reason: "tabClosed")
            #expect(await pollUntil { rig.inbox.ended.map(\.reason) == [.tabGone] })
            #expect(await encodes(rig).count == 2)
        }
    }
}
