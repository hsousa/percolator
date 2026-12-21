import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct BrowserStillSenderTests {
    private func ms(_ v: Int) -> Duration { .milliseconds(v) }

    private func still(content: UInt32? = 1, bytes: Int = 100_000) -> HostMediaRecord {
        HostMediaRecord(sid: "m1", flags: HostMediaRecord.still | HostMediaRecord.content, ptsUs: 0, width: 640, height: 480, ltr: 0, crop: nil,
                        content: content, payload: Data((0 ..< bytes).map { UInt8(truncatingIfNeeded: $0) }))
    }

    @Test func piecesCarryThePictureInOrderAndTheWindowGrowsOnFastAcks() {
        var s = BrowserStillSender()
        let record = still(bytes: 300_000)
        s.offer(record, bitrate: 50_000_000)
        var got = Data(), inFlight: [LaneStillChunk] = [], widest = 0, now = 0
        while s.isSending, now < 1000 {
            while let piece = s.next(epoch: 4, now: ms(now)) { inFlight.append(piece) }
            widest = max(widest, inFlight.count)
            now += 5
            for piece in inFlight {
                #expect(piece.epoch == 4 && piece.content == 1 && piece.count == 10 && piece.width == 640 && piece.height == 480)
                #expect(Int(piece.index) * 32 * 1024 == got.count)
                got += piece.bytes
                s.ack(content: 1, index: piece.index, now: ms(now))
            }
            inFlight = []
        }
        #expect(got == record.payload && !s.isSending)
        #expect(widest > 2 && widest <= 8)
    }

    @Test func aSlowLinkGetsSmallPiecesTwoAtATime() {
        var s = BrowserStillSender()
        s.offer(still(), bitrate: 1_000_000)  // 50 ms at 1 Mbit/s
        #expect(s.next(epoch: 1, now: .zero)?.bytes.count == 6250)
        #expect(s.next(epoch: 1, now: .zero) != nil && s.next(epoch: 1, now: .zero) == nil)
        s.ack(content: 1, index: 0, now: ms(50))
        #expect(s.next(epoch: 1, now: ms(50)) != nil && s.next(epoch: 1, now: ms(50)) == nil)
        // Never under 4 KB.
        s = BrowserStillSender()
        s.offer(still(), bitrate: 300_000)
        #expect(s.next(epoch: 1, now: .zero)?.bytes.count == 4096)
    }

    @Test func onlyVideoOfTheSameContentKeepsIt() {
        for other: UInt32? in [2, nil] {
            var s = BrowserStillSender()
            s.offer(still(), bitrate: 4_000_000)
            s.videoCame(content: 1)
            #expect(s.next(epoch: 1, now: .zero) != nil)
            s.videoCame(content: other)
            #expect(!s.isSending && s.next(epoch: 1, now: .zero) == nil)
            // Its piece is on the link all the same, until it arrives (or for 5 s).
            #expect(s.isOnLink(now: ms(1)) && s.isOnLink(now: ms(4999)) && !s.isOnLink(now: ms(5000)))
            s.offer(still(content: 3), bitrate: 4_000_000)
            #expect(s.next(epoch: 1, now: ms(1)) != nil && s.next(epoch: 1, now: ms(1)) == nil, "the window counts it")
            s.ack(content: 1, index: 0, now: ms(2))
            #expect(s.next(epoch: 1, now: ms(2)) != nil && s.isSending)
        }
    }

    @Test func givesUpOnlyWhenTheWholeWouldTakeTooLong() {
        // 100 KB in 25 KB pieces: one acked after 500 ms is 2 s in all, one after 800 ms 3.2 s.
        for (at, kept) in [(500, true), (800, false)] {
            var s = BrowserStillSender()
            s.offer(still(), bitrate: 4_000_000)
            _ = s.next(epoch: 1, now: .zero)
            s.ack(content: 1, index: 0, now: ms(at))
            s.dropIfSlow(now: ms(at))
            #expect(s.isSending == kept, "\(at) ms")
        }
        var silent = BrowserStillSender()
        silent.offer(still(), bitrate: 4_000_000)
        _ = silent.next(epoch: 1, now: .zero)
        silent.dropIfSlow(now: ms(499))
        #expect(silent.isSending)
        silent.dropIfSlow(now: ms(500))
        #expect(!silent.isSending)
    }

    /// Video that keeps the still waiting, before its first piece or between two, is no slow link.
    @Test func timeSpentWaitingForVideoIsNotTheLinks() {
        var s = BrowserStillSender()
        s.offer(still(), bitrate: 4_000_000)
        s.dropIfSlow(now: ms(2000))
        #expect(s.isSending)
        _ = s.next(epoch: 1, now: ms(2000))
        s.ack(content: 1, index: 0, now: ms(2010))
        s.dropIfSlow(now: ms(6000))
        #expect(s.isSending)
        _ = s.next(epoch: 1, now: ms(6000))
        s.dropIfSlow(now: ms(6480))
        #expect(s.isSending, "490 ms on the way in all")
        s.dropIfSlow(now: ms(6900))
        #expect(!s.isSending)
    }

    @Test func unusableStillsAndAcksChangeNothing() {
        var s = BrowserStillSender()
        s.offer(still(content: nil), bitrate: 4_000_000)
        s.offer(still(bytes: 0), bitrate: 4_000_000)
        var flat = still()
        flat.width = 0
        s.offer(flat, bitrate: 4_000_000)
        #expect(!s.isSending)
        s.offer(still(), bitrate: 4_000_000)
        _ = s.next(epoch: 1, now: .zero)
        s.ack(content: 2, index: 0, now: ms(1))
        s.ack(content: 1, index: 3, now: ms(1))
        #expect(s.isOnLink(now: ms(1)))
        s.ack(content: 1, index: 0, now: ms(1))
        s.ack(content: 1, index: 0, now: ms(1))
        #expect(!s.isOnLink(now: ms(1)) && s.isSending)
    }
}
