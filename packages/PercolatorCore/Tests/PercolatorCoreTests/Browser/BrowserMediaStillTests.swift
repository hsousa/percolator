import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// Lossless stills through `BrowserMedia` (#1521), on `BrowserMediaTests`' rig.
@Suite(.timeLimit(.minutes(1))) struct BrowserMediaStillTests {
    typealias Rig = BrowserMediaTests.Rig
    private static let tab = BrowserMediaTests.tab("t1")

    private func attach(_ rig: Rig, stills: Bool? = true) async throws -> BrowserMediaAttached {
        let attached = try await rig.media.attach(BrowserMediaAttachParams(tabID: Self.tab, maxPixels: BrowserMediaTests.pixels, maxFps: 30,
                                                                           codecs: [.h264], stills: stills),
                                                  connection: rig.connection, session: BrowserMediaTests.session)
        await rig.start(attached)
        return attached
    }

    private func video(_ content: UInt32, keyframe: Bool = false, sid: String = "m1") -> HostMediaRecord {
        HostMediaRecord(sid: sid, flags: HostMediaRecord.content | (keyframe ? HostMediaRecord.keyframe : 0), ptsUs: 0, width: 1280, height: 720,
                        ltr: 0, crop: nil, content: content,
                        payload: keyframe ? FakeHostMedia.keyframePayload(bytes: 800) : FakeHostMedia.nal(0x41, [3, 3]))
    }

    /// 25 000 byte pieces at the start bitrate.
    private func still(_ content: UInt32, bytes: Int = 100_000, sid: String = "m1") -> HostMediaRecord {
        HostMediaRecord(sid: sid, flags: HostMediaRecord.content | HostMediaRecord.still, ptsUs: 0, width: 2560, height: 1440, ltr: 0, crop: nil,
                        content: content, payload: Data(repeating: 5, count: bytes))
    }

    private func pieces(_ rig: Rig) -> [LaneStillChunk] {
        rig.inbox.messages.compactMap { if case let .still(piece) = $0 { piece } else { nil } }
    }

    private func pending(_ rig: Rig) async -> Bool { await rig.media.stillPending(connection: rig.connection, tab: Self.tab) }

    @Test func aStillGoesInAckedPiecesAfterItsFrame() async throws {
        try await BrowserMediaTests().withRig { rig in
            let attached = try await attach(rig)
            #expect(await rig.sent() == [.encode(tab: "t1", sid: "m1", bitrate: 4_000_000, fps: 30, maxPixels: BrowserMediaTests.pixels, stills: true)])
            let fake = try #require(rig.host.current)
            fake.emitRaw(video(7, keyframe: true))
            fake.emitRaw(still(7))
            #expect(await pollUntil { pieces(rig).count == 2 }, "two unacked pieces at most to start with")
            guard case .frame(_, true, _, _, _, _, 7) = rig.inbox.messages[1] else { Issue.record("no content id on the frame"); return }
            // An ack of another epoch is no ack.
            await rig.lane(.stillAck(epoch: attached.epoch + 1, content: 7, index: 0), attached.streamID)
            #expect(pieces(rig).count == 2)
            for index: UInt16 in 0 ..< 4 { await rig.lane(.stillAck(epoch: attached.epoch, content: 7, index: index), attached.streamID) }
            #expect(await pollUntil { pieces(rig).count == 4 })
            #expect(pieces(rig).map(\.index) == [0, 1, 2, 3] && pieces(rig).allSatisfy { $0.count == 4 && $0.epoch == attached.epoch })
            #expect(pieces(rig).reduce(0) { $0 + $1.bytes.count } == 100_000)
        }
    }

    @Test func videoOfOtherContentDropsTheRest() async throws {
        try await BrowserMediaTests().withRig { rig in
            let attached = try await attach(rig)
            let fake = try #require(rig.host.current)
            fake.emitRaw(video(1, keyframe: true))
            fake.emitRaw(still(1))
            #expect(await pollUntil { pieces(rig).count == 2 })
            fake.emitRaw(video(1))
            #expect(await rig.records(3))
            #expect(await pending(rig), "the same page")
            fake.emitRaw(video(2))
            #expect(await pollUntil { rig.inbox.frames.count == 3 })
            #expect(await !pending(rig))
            await rig.lane(.stillAck(epoch: attached.epoch, content: 1, index: 0), attached.streamID)
            await rig.media.controlsSent()
            #expect(pieces(rig).count == 2)
        }
    }

    @Test func videoGoesFirst() async throws {
        try await BrowserMediaTests().withRig(gated: true) { rig in
            _ = try await attach(rig)
            let fake = try #require(rig.host.current)
            fake.emitRaw(video(1, keyframe: true))
            #expect(await pollUntil { rig.inbox.parkedCount == 1 })
            fake.emitRaw(still(1))
            fake.emitRaw(video(1))
            #expect(await rig.records(3))
            rig.inbox.open()
            #expect(await pollUntil { pieces(rig).count == 2 })
            #expect(rig.inbox.messages.prefix(3).allSatisfy { if case .still = $0 { false } else { true } })
        }
    }

    @Test func aViewerThatDidNotAskGetsNeitherStillsNorContentIds() async throws {
        try await BrowserMediaTests().withRig { rig in
            _ = try await attach(rig, stills: nil)
            #expect(await rig.sent() == [rig.encode("m1")])
            let fake = try #require(rig.host.current)
            fake.emitRaw(video(1, keyframe: true))
            fake.emitRaw(still(1))
            fake.emitRaw(video(1))
            #expect(await pollUntil { rig.inbox.frames.count == 2 })
            #expect(pieces(rig).isEmpty)
            for message in rig.inbox.messages { if case let .frame(_, _, _, _, _, _, content) = message { #expect(content == nil) } }
        }
    }

    @Test func aViewerThatAcksNothingIsGivenUp() async throws {
        try await BrowserMediaTests().withRig { rig in
            let attached = try await attach(rig)
            let fake = try #require(rig.host.current)
            fake.emitRaw(video(1, keyframe: true))
            #expect(await pollUntil { rig.inbox.frames.count == 1 })
            await rig.ack(attached, 0)
            fake.emitRaw(still(1))
            #expect(await pollUntil { pieces(rig).count == 2 })
            for _ in 0 ..< 5 {
                await rig.clock.waitForSleepers(1)
                rig.clock.advance(by: .milliseconds(100))
            }
            #expect(await pollUntil { await !pending(rig) })
        }
    }

    @Test func aCrashedPageAndANewHostDropIt() async throws {
        for restart in [false, true] {
            try await BrowserMediaTests().withRig { rig in
                _ = try await attach(rig)
                let fake = try #require(rig.host.current)
                fake.emitRaw(video(1, keyframe: true))
                fake.emitRaw(still(1))
                #expect(await pollUntil { pieces(rig).count == 2 })
                if restart {
                    await rig.media.hostRestarted()
                    await rig.media.controlsSent()
                } else {
                    fake.end("m1", reason: "tabClosed")
                    #expect(await pollUntil { await rig.media.isParked(connection: rig.connection, tab: Self.tab) })
                }
                #expect(await !pending(rig))
            }
        }
    }
}
