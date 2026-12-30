import Foundation
import Testing
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct BrowserMediaSenderTests {
    private func rec(key: Bool = false, refresh: Bool = false, ltr: UInt64 = 0, bytes: Int = 1000) -> HostMediaRecord {
        let flags: UInt8 = (key ? HostMediaRecord.keyframe : 0) | (refresh ? HostMediaRecord.refresh : 0)
        return HostMediaRecord(sid: "m1", flags: flags, ptsUs: 0, width: 1280, height: 720, ltr: ltr, crop: nil, payload: Data(count: bytes))
    }
    private func ms(_ v: Int) -> Duration { .milliseconds(v) }

    @Test func startsNeedingAKeyframeAndDropsDeltasUntilThen() {
        var s = BrowserMediaSender()
        #expect(s.need == .keyframe)
        #expect(s.admit(rec(), generation: 0, now: ms(0)).send == nil)
        #expect(s.admit(rec(refresh: true), generation: 0, now: ms(1)).send == nil)  // refresh isn't enough without a keyframe
        let first = s.admit(rec(key: true), generation: 0, now: ms(2)).send
        #expect(first?.seq == 0 && s.need == .none)
        #expect(s.admit(rec(), generation: 0, now: ms(3)).send?.seq == 1)
    }

    @Test func recordsOfAnOldGenerationAreDropped() {
        var s = BrowserMediaSender()
        s.encoderRestarted()
        #expect(s.generation == 1)
        #expect(s.admit(rec(key: true), generation: 0, now: ms(0)).send == nil)
        #expect(s.admit(rec(key: true), generation: 1, now: ms(0)).send != nil)
    }

    @Test func recordsOfAFutureOrNegativeGenerationAreDropped() {
        var s = BrowserMediaSender()
        #expect(s.admit(rec(key: true), generation: 1, now: ms(0)).send == nil)
        #expect(s.admit(rec(key: true), generation: -1, now: ms(0)).send == nil)
        #expect(s.need == .keyframe && s.unackedCount == 0)
    }

    @Test func holdOnPastRateTimes100msAndReleasedBelow() {
        var s = BrowserMediaSender()  // 4 Mbps -> 50_000 bytes per 100 ms
        _ = s.admit(rec(key: true, bytes: 30_000), generation: 0, now: ms(0))
        let second = s.admit(rec(bytes: 30_000), generation: 0, now: ms(1))
        #expect(second.send != nil && second.actions == [.hold(true)] && s.held)
        #expect(s.admit(rec(bytes: 10), generation: 0, now: ms(2)).actions.isEmpty)  // already held: not re-sent
        #expect(s.ack(seq: 0, now: ms(20)) == [.hold(false)])
        #expect(!s.held)
    }

    /// Undeliverable frames leave the unacked set (hold re-evaluated, released first), their LTR tokens are never
    /// released, a keyframe is asked unless one is queued; later acks never abandon them.
    @Test func discardedFramesAreNoLongerUnacked() {
        var s = BrowserMediaSender()
        _ = s.admit(rec(key: true, ltr: 3, bytes: 1000), generation: 0, now: ms(0))
        _ = s.admit(rec(ltr: 4, bytes: 60_000), generation: 0, now: ms(1))  // over the budget: held
        _ = s.admit(rec(ltr: 5, bytes: 10), generation: 0, now: ms(2))
        #expect(s.held && s.unackedCount == 3)
        #expect(s.discard(seqs: [1, 2, 99], keyframeQueued: false, now: ms(3)) == [.hold(false), .keyframe])
        #expect(s.unackedCount == 1 && !s.held && s.need == .keyframe)
        #expect(s.ack(seq: 0, now: ms(4)).isEmpty, "the keyframe's token was cleared by the keyframe request; 4 and 5 never released")
        #expect(s.unackedCount == 0)
        var queued = BrowserMediaSender()
        _ = queued.admit(rec(key: true), generation: 0, now: ms(0))
        #expect(queued.discard(seqs: [0], keyframeQueued: true, now: ms(1)).isEmpty, "a keyframe already waits: nothing asked")
        #expect(queued.unackedCount == 0 && queued.need == .none)
    }

    @Test func holdBoundaryIsStrictlyAboveAndReleaseIsSentOnce() {
        var s = BrowserMediaSender()
        #expect(s.admit(rec(key: true, bytes: 50_000), generation: 0, now: ms(0)).actions.isEmpty)  // == budget: not held
        #expect(s.unackedBytes == 50_000)
        #expect(s.admit(rec(bytes: 1), generation: 0, now: ms(1)).actions == [.hold(true)])
        #expect(s.admit(rec(bytes: 1), generation: 0, now: ms(2)).actions.isEmpty)
        #expect(s.ack(seq: 0, now: ms(3)) == [.hold(false)])
        #expect(s.ack(seq: 1, now: ms(4)).isEmpty)              // already released
        #expect(s.ack(seq: 1, now: ms(5)).isEmpty)              // duplicate
        #expect(!s.held && s.unackedCount == 1)
    }

    @Test func abandonAfter400msDropsLaterFramesCutsRateAndAsksRefresh() {
        var s = BrowserMediaSender()
        _ = s.admit(rec(key: true), generation: 0, now: ms(0))
        _ = s.ack(seq: 0, now: ms(10))                              // a keyframe acked: refresh is usable
        _ = s.admit(rec(), generation: 0, now: ms(100))             // seq 1
        _ = s.admit(rec(), generation: 0, now: ms(120))             // seq 2
        #expect(s.pace(now: ms(499)).isEmpty)
        let actions = s.pace(now: ms(501))
        #expect(actions.contains(.refresh) && actions.contains(.rate(bitrate: 2_400_000)))
        #expect(s.unackedCount == 0 && s.need == .refresh && s.bitrate == 2_400_000)
        // A late ack of an abandoned frame changes nothing.
        #expect(s.ack(seq: 1, now: ms(520)).isEmpty)
        // Non-recovery frames dropped while recovering; re-request every 300 ms.
        #expect(s.admit(rec(), generation: 0, now: ms(550)).send == nil)
        #expect(s.pace(now: ms(700)).isEmpty)
        #expect(s.pace(now: ms(801)) == [.refresh])
        let recovered = s.admit(rec(refresh: true), generation: 0, now: ms(810))
        #expect(recovered.send?.seq == 3 && s.need == .none)
    }

    /// What `BrowserVideoTier` reads (#1528).
    @Test func countsGiveUpsAndKnowsAMovingPage() {
        var s = BrowserMediaSender()
        #expect(!s.isMoving(now: ms(0)))
        var frame = rec(key: true)
        frame.content = 1
        _ = s.admit(frame, generation: 0, now: ms(0))
        #expect(s.isMoving(now: ms(150)) && !s.isMoving(now: ms(151)))
        #expect(s.pace(now: ms(400)).isEmpty && s.giveUps == 0)
        _ = s.pace(now: ms(401))
        #expect(s.giveUps == 1)
        _ = s.keyframeRequested(now: ms(800))
        #expect(s.giveUps == 1, "the viewer's own request is no slow link")
        #expect(s.overflowed(now: ms(1200)) == [.keyframe] && s.giveUps == 2)
        // A settled page's pass shows nothing new.
        _ = s.admit(frame, generation: 0, now: ms(1500))
        #expect(!s.isMoving(now: ms(1500)))
    }

    /// #1528: small frames prove nothing; a big one that came quickly does, until one doesn't.
    @Test func bigFramesProveTheLink() {
        var s = BrowserMediaSender()
        var seq: UInt32 = 0
        var now = 0
        func send(_ bytes: Int, key: Bool = false, taking latency: Int) {
            _ = s.admit(rec(key: key, bytes: bytes), generation: 0, now: ms(now))
            _ = s.ack(seq: seq, now: ms(now + latency))
            seq += 1
            now += latency
        }
        #expect(!s.carriesFullColour)
        send(100_000, key: true, taking: 270)  // 3 Mbit/s
        for _ in 0 ..< 50 { send(500, taking: 5) }
        #expect(!s.carriesFullColour, "a spinner's frames")
        send(60_000, taking: 20)
        #expect(s.carriesFullColour)
        send(40_000, taking: 300)
        #expect(!s.carriesFullColour)
        send(1_000, key: true, taking: 10)
        #expect(s.carriesFullColour, "a simple page's keyframe is all it has to carry")
        var far = BrowserMediaSender()
        for (seq, latency) in [(UInt32(0), 160), (1, 150)] {  // a long way, but a fast one
            _ = far.admit(rec(key: seq == 0, bytes: seq == 0 ? 100_000 : 500), generation: 0, now: ms(Int(seq) * 200))
            _ = far.ack(seq: seq, now: ms(Int(seq) * 200 + latency))
        }
        #expect(far.carriesFullColour)
        _ = s.admit(rec(bytes: 200_000), generation: 0, now: ms(now))
        _ = s.pace(now: ms(now + 401))
        #expect(!s.carriesFullColour, "given up")
    }

    @Test func abandonBoundaryIsExactly400msKept() {
        var s = BrowserMediaSender()
        _ = s.admit(rec(key: true), generation: 0, now: ms(0))
        #expect(s.pace(now: ms(400)).isEmpty)
        #expect(s.unackedCount == 1)
        #expect(!s.pace(now: .milliseconds(400) + .nanoseconds(1)).isEmpty)
        #expect(s.unackedCount == 0)
    }

    @Test func abandonBeforeAnyAckedKeyframeAsksAKeyframe() {
        var s = BrowserMediaSender()
        _ = s.admit(rec(key: true), generation: 0, now: ms(0))
        #expect(s.pace(now: ms(401)).contains(.keyframe))
        #expect(s.need == .keyframe)
        #expect(s.admit(rec(refresh: true), generation: 0, now: ms(402)).send == nil)
    }

    @Test func abandonWithAnUnackedNewerKeyframeAsksAKeyframe() {
        var s = BrowserMediaSender()
        _ = s.admit(rec(key: true), generation: 0, now: ms(0))
        _ = s.ack(seq: 0, now: ms(5))
        _ = s.admit(rec(key: true), generation: 0, now: ms(10))   // pending keyframe, lost with the abandon
        #expect(s.pace(now: ms(411)).contains(.keyframe))
        #expect(s.need == .keyframe)
    }

    @Test func abandonWhileHeldReleasesAfterTheRateCutAndBeforeTheRequest() {
        var s = BrowserMediaSender()
        _ = s.admit(rec(key: true, bytes: 60_000), generation: 0, now: ms(0))
        #expect(s.held)
        #expect(s.pace(now: ms(401)) == [.rate(bitrate: 2_400_000), .hold(false), .keyframe])
        #expect(!s.held)
        #expect(s.pace(now: ms(500)).isEmpty)                  // release not repeated
    }

    @Test func refreshNeedReadmitsAKeyframeToo() {
        var s = BrowserMediaSender()
        _ = s.admit(rec(key: true), generation: 0, now: ms(0))
        _ = s.ack(seq: 0, now: ms(5))
        _ = s.admit(rec(), generation: 0, now: ms(10))
        _ = s.pace(now: ms(411))
        #expect(s.need == .refresh)
        #expect(s.admit(rec(), generation: 0, now: ms(420)).send == nil)
        #expect(s.admit(rec(key: true), generation: 0, now: ms(430)).send?.seq == 2)
        #expect(s.need == .none)
        #expect(s.pace(now: ms(800)).isEmpty)                  // recovered: no more re-requests
    }

    @Test func recoveryReRequestsEvery300ms() {
        var s = BrowserMediaSender()
        _ = s.admit(rec(key: true), generation: 0, now: ms(0))
        _ = s.pace(now: ms(401))
        #expect(s.pace(now: ms(600)).isEmpty)
        #expect(s.pace(now: ms(701)) == [.keyframe])
        #expect(s.pace(now: ms(900)).isEmpty)
        #expect(s.pace(now: ms(1001)) == [.keyframe])
        #expect(s.admit(rec(), generation: 0, now: ms(1010)).send == nil)
        #expect(s.admit(rec(key: true), generation: 0, now: ms(1020)).send != nil)
        #expect(s.pace(now: ms(1400)).isEmpty)
    }

    @Test func rateFloorAndRepeatedAbandons() {
        var s = BrowserMediaSender()
        var now = 0
        for _ in 0..<12 {
            _ = s.admit(rec(key: true), generation: 0, now: ms(now))
            now += 401
            _ = s.pace(now: ms(now))
        }
        #expect(s.bitrate == 300_000)
    }

    @Test func rateStepsFromQueueingDelay() {
        var s = BrowserMediaSender()
        _ = s.admit(rec(key: true, bytes: 100), generation: 0, now: ms(0))
        _ = s.ack(seq: 0, now: ms(10))                // floor = 10 ms
        var seq: UInt32 = 1
        func round(sendAt: Int, delay: Int) {
            _ = s.admit(rec(bytes: 100), generation: 0, now: ms(sendAt))
            _ = s.ack(seq: seq, now: ms(sendAt + 10 + delay))
            seq += 1
        }
        round(sendAt: 100, delay: 120)
        #expect(s.rateTick(now: ms(300)) == [.rate(bitrate: 3_200_000)])   // > 100 ms: x0.8
        round(sendAt: 400, delay: 60)
        #expect(s.rateTick(now: ms(500)) == [.rate(bitrate: 3_008_000)])   // > 50 ms: x0.94
        round(sendAt: 600, delay: 30)
        #expect(s.rateTick(now: ms(700)).isEmpty)                          // 25...50: unchanged
        round(sendAt: 800, delay: 0)
        #expect(s.rateTick(now: ms(900)) == [.rate(bitrate: 3_248_640)])   // < 25 ms: x1.08
        #expect(s.rateTick(now: ms(1100)).isEmpty)                         // no samples: nothing
    }

    @Test func rateChangesUnder2PercentAreNotSentAndMaxCaps() {
        var s = BrowserMediaSender(limits: .init(startBitrate: 15_900_000, maxBitrate: 16_000_000))
        _ = s.admit(rec(key: true, bytes: 10), generation: 0, now: ms(0))
        _ = s.ack(seq: 0, now: ms(1))
        _ = s.admit(rec(bytes: 10), generation: 0, now: ms(10))
        _ = s.ack(seq: 1, now: ms(11))
        #expect(s.rateTick(now: ms(200)).isEmpty)   // 16_000_000 cap is < 2% above 15.9 M: kept unsent
        #expect(s.bitrate == 16_000_000)
    }

    /// A frame sent behind a still's pieces or a settled page's pass, and a pass itself, says nothing about the video's rate
    /// (#1521): late acks of any of them cut nothing, one of a frame alone on the link does.
    @Test func onlyFramesAloneOnTheLinkAreMeasured() {
        func picture(_ content: UInt32, key: Bool = false) -> HostMediaRecord {
            var record = rec(key: key)
            record.content = content
            return record
        }
        func rate(_ second: HostMediaRecord, shared: Bool = false, passFirst: Bool = false) -> Int {
            var s = BrowserMediaSender()
            _ = s.admit(picture(1, key: true), generation: 0, now: ms(0))
            _ = s.ack(seq: 0, now: ms(5))
            if passFirst { _ = s.admit(picture(1), generation: 0, now: ms(9)) }
            _ = s.rateTick(now: ms(9))
            let before = s.bitrate
            _ = s.admit(second, generation: 0, now: ms(10), linkShared: shared)
            _ = s.ack(seq: passFirst ? 2 : 1, now: ms(310))
            _ = s.rateTick(now: ms(400))
            return s.bitrate - before
        }
        #expect(rate(picture(2)) < 0)
        #expect(rate(picture(2), shared: true) == 0)
        #expect(rate(picture(1)) == 0, "a pass")
        #expect(rate(picture(2), passFirst: true) == 0, "behind a pass")
        #expect(rate(rec()) < 0, "no content ids: every frame counts")
        #expect(BrowserMediaSender.Limits().maxBitrate == 50_000_000)
    }

    /// A settled page's 12 passes at 4 x the rate, on a link just as fast as the rate with a long way to go: the hold spaces
    /// them out, so none is abandoned (which would ask for a refresh and start them again) and the rate stays.
    @Test(arguments: [50, 150]) func passesOnALinkAtItsRateNeverAbandon(rtt: Int) {
        var s = BrowserMediaSender()
        var linkFree = 0.0, acks: [(seq: UInt32, at: Double)] = [], passes = 0, held = false, now = 0
        func send(_ bytes: Int, key: Bool) {
            var record = rec(key: key, bytes: bytes)
            record.content = 1
            let (out, actions) = s.admit(record, generation: 0, now: ms(now))
            guard let out else { return }
            linkFree = max(linkFree, Double(now)) + Double(bytes * 8) / 4000
            acks.append((out.seq, linkFree + Double(rtt)))
            if actions.contains(.hold(true)) { held = true }
        }
        send(60_000, key: true)
        while now < 5000, passes < 12 || !acks.isEmpty {
            now += 1
            while let first = acks.first, first.at <= Double(now) {
                acks.removeFirst()
                if s.ack(seq: first.seq, now: ms(now)).contains(.hold(false)) { held = false }
            }
            if now >= 100, now.isMultiple(of: 33), !held, passes < 12 {
                passes += 1
                send(33_000, key: false)
            }
            if now.isMultiple(of: 100) { #expect(s.pace(now: ms(now)).isEmpty, "abandoned at \(now) ms") }
            if now.isMultiple(of: 200) { _ = s.rateTick(now: ms(now)) }
        }
        #expect(passes == 12 && acks.isEmpty)
        #expect(s.bitrate >= 4_000_000)
    }

    @Test func rateGateComparesAgainstTheLastSentRate() {
        var s = BrowserMediaSender(limits: .init(startBitrate: 15_700_000, maxBitrate: 16_000_000))
        _ = s.admit(rec(key: true, bytes: 10), generation: 0, now: ms(0))
        _ = s.ack(seq: 0, now: ms(10))
        #expect(s.rateTick(now: ms(200)).isEmpty)              // 16 M cap: +1.9 % of 15.7 M, unsent
        #expect(s.bitrate == 16_000_000)
        _ = s.admit(rec(bytes: 10), generation: 0, now: ms(300))
        _ = s.ack(seq: 1, now: ms(370))                        // 60 ms over the floor: x0.94 = 15.04 M
        #expect(s.rateTick(now: ms(400)) == [.rate(bitrate: 15_040_000)])  // -4.2 % of the last sent 15.7 M
    }

    @Test func rateTickNeverGoesBelowTheMinimum() {
        var s = BrowserMediaSender(limits: .init(startBitrate: 300_000))
        _ = s.admit(rec(key: true, bytes: 10), generation: 0, now: ms(0))
        _ = s.ack(seq: 0, now: ms(10))
        _ = s.admit(rec(bytes: 10), generation: 0, now: ms(100))
        _ = s.ack(seq: 1, now: ms(310))                        // 200 ms queueing: x0.8
        _ = s.admit(rec(bytes: 10), generation: 0, now: ms(320))
        _ = s.ack(seq: 2, now: ms(530))
        #expect(s.rateTick(now: ms(600)).isEmpty)
        #expect(s.bitrate == 300_000)
    }

    @Test func latencyFloorRollsOverTheFiveSecondWindow() {
        var s = BrowserMediaSender()
        _ = s.admit(rec(key: true, bytes: 10), generation: 0, now: ms(0))
        _ = s.ack(seq: 0, now: ms(10))                         // floor 10 ms
        _ = s.admit(rec(bytes: 10), generation: 0, now: ms(1000))
        _ = s.ack(seq: 1, now: ms(1050))                       // 50 ms = 40 over the floor
        #expect(s.rateTick(now: ms(1100)).isEmpty)             // median of [0, 40 ms]: unchanged
        _ = s.admit(rec(bytes: 10), generation: 0, now: ms(6000))
        _ = s.ack(seq: 2, now: ms(6050))                       // the 10 ms sample is older than 5 s: floor 50 ms
        #expect(s.rateTick(now: ms(6100)) == [.rate(bitrate: 4_320_000)])
    }

    @Test func linkEstimateCountsOnlyTheLastSecondOfDeliveries() {
        var s = BrowserMediaSender()
        _ = s.admit(rec(key: true, bytes: 100), generation: 0, now: ms(0))
        _ = s.ack(seq: 0, now: ms(10))                         // floor 10 ms
        _ = s.admit(rec(bytes: 500_000), generation: 0, now: ms(100))
        _ = s.admit(rec(bytes: 500_000), generation: 0, now: ms(110))
        _ = s.ack(seq: 1, now: ms(1110))
        _ = s.ack(seq: 2, now: ms(1120))
        // 8 Mbit delivered in the last second: link 8 Mbps, size term 0.5 s, queueing 0.5 s -> x0.8.
        #expect(s.rateTick(now: ms(1200)) == [.rate(bitrate: 3_200_000)])
        _ = s.admit(rec(bytes: 500_000), generation: 0, now: ms(3000))
        _ = s.ack(seq: 3, now: ms(4010))
        // The earlier deliveries decayed out: link 4 Mbps, size term 1 s, queueing 0 -> x1.08.
        #expect(s.rateTick(now: ms(4100)) == [.rate(bitrate: 3_456_000)])
    }

    @Test func zeroAndNegativeReceiptTimesClampToZeroLatency() {
        var s = BrowserMediaSender()
        _ = s.admit(rec(key: true, bytes: 10), generation: 0, now: .zero)
        #expect(s.ack(seq: 0, now: .zero).isEmpty)             // zero latency
        _ = s.admit(rec(bytes: 10), generation: 0, now: ms(200))
        _ = s.ack(seq: 1, now: ms(100))                        // receipt before send: latency 0, not -100 ms
        _ = s.admit(rec(bytes: 10), generation: 0, now: ms(300))
        _ = s.ack(seq: 2, now: ms(310))
        // Floor 0: delays [0, 0, 10 ms] -> x1.08 (an unclamped -100 ms floor would read 110 ms -> x0.8).
        #expect(s.rateTick(now: ms(400)) == [.rate(bitrate: 4_320_000)])
    }

    @Test func hugeReceiptTimesCutTheRateWithoutTrapping() {
        var s = BrowserMediaSender()
        _ = s.admit(rec(key: true, bytes: 10), generation: 0, now: ms(0))
        _ = s.ack(seq: 0, now: ms(10))
        _ = s.admit(rec(bytes: 10), generation: 0, now: ms(20))
        let huge = Duration.seconds(Int64.max / 4)
        _ = s.ack(seq: 1, now: huge)                           // the 10 ms sample rolls out; this one is its own floor
        #expect(s.rateTick(now: huge + ms(100)) == [.rate(bitrate: 4_320_000)])
        _ = s.admit(rec(bytes: 10), generation: 0, now: huge + ms(150))
        _ = s.ack(seq: 2, now: huge + ms(160))                 // floor 10 ms again
        #expect(s.rateTick(now: huge + ms(300)) == [.rate(bitrate: 4_665_600)])
        _ = s.admit(rec(bytes: 10), generation: 0, now: ms(0))
        _ = s.ack(seq: 3, now: huge + ms(400))                 // latency ~ Int64.max / 4 s
        #expect(s.rateTick(now: huge + ms(500)) == [.rate(bitrate: 3_732_480)])
    }

    @Test func acksOfUnknownDuplicateOrOldSeqChangeNothing() {
        var s = BrowserMediaSender()
        _ = s.admit(rec(key: true, ltr: 1), generation: 0, now: ms(0))   // seq 0
        _ = s.admit(rec(ltr: 2), generation: 0, now: ms(1))              // seq 1
        #expect(s.ack(seq: 7, now: ms(2)).isEmpty)
        #expect(s.ack(seq: UInt32.max, now: ms(2)).isEmpty)
        #expect(s.unackedCount == 2)
        #expect(s.ack(seq: 1, now: ms(3)).isEmpty)
        #expect(s.ack(seq: 1, now: ms(4)).isEmpty)
        #expect(s.unackedCount == 1)
        #expect(s.ack(seq: 0, now: ms(5)) == [.ltr([1, 2])])
        #expect(s.ack(seq: 0, now: ms(6)).isEmpty)
        #expect(s.unackedCount == 0 && s.unackedBytes == 0)
    }

    @Test func ltrTokensReleaseOnlyWhenEveryEarlierFrameIsAcked() {
        var s = BrowserMediaSender()
        _ = s.admit(rec(key: true, ltr: 1), generation: 0, now: ms(0))   // seq 0
        _ = s.admit(rec(ltr: 2), generation: 0, now: ms(1))              // seq 1
        _ = s.admit(rec(ltr: 3), generation: 0, now: ms(2))              // seq 2
        #expect(s.ack(seq: 1, now: ms(5)).isEmpty)                       // 0 still unacked
        #expect(s.ack(seq: 0, now: ms(6)) == [.ltr([1, 2])])
        #expect(s.ack(seq: 2, now: ms(7)) == [.ltr([3])])
    }

    @Test func abandonForgetsLtrAfterTheGapAndKeyframeClearsAll() {
        var s = BrowserMediaSender()
        _ = s.admit(rec(key: true), generation: 0, now: ms(0))
        _ = s.ack(seq: 0, now: ms(1))
        _ = s.admit(rec(ltr: 4), generation: 0, now: ms(10))  // seq 1, never acked
        _ = s.admit(rec(ltr: 5), generation: 0, now: ms(20))  // seq 2
        _ = s.pace(now: ms(411))
        #expect(s.ack(seq: 2, now: ms(412)).isEmpty)           // forgotten: never released
        _ = s.admit(rec(refresh: true, ltr: 6), generation: 0, now: ms(420))  // seq 3
        _ = s.admit(rec(key: true, ltr: 7), generation: 0, now: ms(430))      // seq 4: keyframe clears 6
        #expect(s.ack(seq: 3, now: ms(440)).isEmpty)
        #expect(s.ack(seq: 4, now: ms(441)) == [.ltr([7])])
    }

    @Test func viewerKeyframeRequestClearsLtrsAndCoalesces() {
        var s = BrowserMediaSender()
        _ = s.admit(rec(key: true, ltr: 1), generation: 0, now: ms(0))
        #expect(s.keyframeRequested(now: ms(10)) == [.keyframe])
        #expect(s.keyframeRequested(now: ms(100)).isEmpty)        // within recoveryRetry: coalesced
        #expect(s.ack(seq: 0, now: ms(110)).isEmpty)              // token of before the request forgotten
        #expect(s.need == .keyframe)
        #expect(s.keyframeRequested(now: ms(311)) == [.keyframe])
    }

    @Test func viewerKeyframeRequestEscalatesAPendingRefreshAtOnce() {
        var s = BrowserMediaSender()
        _ = s.admit(rec(key: true), generation: 0, now: ms(0))
        _ = s.ack(seq: 0, now: ms(5))
        _ = s.admit(rec(), generation: 0, now: ms(10))
        #expect(s.pace(now: ms(411)).contains(.refresh))
        #expect(s.keyframeRequested(now: ms(420)) == [.keyframe])  // need was refresh: not coalesced
        #expect(s.need == .keyframe)
        #expect(s.admit(rec(refresh: true), generation: 0, now: ms(430)).send == nil)
        #expect(s.pace(now: ms(700)).isEmpty)                      // retry clock restarted at 420
        #expect(s.pace(now: ms(720)) == [.keyframe])
    }

    @Test func encoderRestartForgetsEverything() {
        var s = BrowserMediaSender()
        _ = s.admit(rec(key: true, ltr: 1, bytes: 60_000), generation: 0, now: ms(0))
        _ = s.admit(rec(bytes: 60_000), generation: 0, now: ms(1))
        #expect(s.held)
        s.encoderRestarted()
        #expect(!s.held && s.unackedCount == 0 && s.need == .keyframe && s.generation == 1)
        #expect(s.ack(seq: 0, now: ms(5)).isEmpty)
    }

    @Test func staleAcksNeverReachTheNewEncoder() {
        var s = BrowserMediaSender()
        _ = s.admit(rec(key: true, ltr: 1), generation: 0, now: ms(0))   // seq 0
        _ = s.admit(rec(ltr: 2), generation: 0, now: ms(1))              // seq 1
        s.encoderRestarted()
        #expect(s.pace(now: ms(1000)).isEmpty)                           // nothing unacked; arms the first-keyframe retry
        #expect(s.pace(now: ms(1300)) == [.keyframe])                    // the missing first keyframe is asked for
        let fresh = s.admit(rec(key: true, ltr: 1), generation: 1, now: ms(1310))
        #expect(fresh.send?.seq == 2)                                    // seqs keep counting: old ones never match
        #expect(s.ack(seq: 0, now: ms(1311)).isEmpty)
        #expect(s.ack(seq: 1, now: ms(1312)).isEmpty)
        #expect(s.unackedCount == 1)
        #expect(s.ack(seq: 2, now: ms(1313)) == [.ltr([1])])
        s.encoderRestarted()
        #expect(s.generation == 2)
        #expect(s.admit(rec(key: true), generation: 1, now: ms(1320)).send == nil)
    }

    @Test func seqWrapsWithoutBreakingOrdering() {
        var s = BrowserMediaSender()
        s.setNextSequenceForTesting(UInt64(UInt32.max))
        let a = s.admit(rec(key: true, ltr: 1), generation: 0, now: ms(0)).send
        let b = s.admit(rec(ltr: 2), generation: 0, now: ms(1)).send
        #expect(a?.seq == UInt32.max && b?.seq == 0)
        #expect(s.ack(seq: UInt32.max, now: ms(2)) == [.ltr([1])])
        #expect(s.ack(seq: 0, now: ms(3)) == [.ltr([2])])
    }

    @Test func seqWrapKeepsTheLtrBoundaryOnTheFrameBeforeTheWrap() {
        var s = BrowserMediaSender()
        s.setNextSequenceForTesting(UInt64(UInt32.max))
        _ = s.admit(rec(key: true, ltr: 1), generation: 0, now: ms(0))   // seq max
        _ = s.admit(rec(ltr: 2), generation: 0, now: ms(1))              // seq 0
        #expect(s.ack(seq: 0, now: ms(2)).isEmpty)                       // max (earlier) still unacked
        #expect(s.ack(seq: UInt32.max, now: ms(3)) == [.ltr([1, 2])])
    }

    @Test func ackingAnOlderKeyframeDoesNotLetAbandonPickRefreshOverANewerUnackedOne() {
        var s = BrowserMediaSender()
        _ = s.admit(rec(key: true), generation: 0, now: ms(0))    // K1
        _ = s.admit(rec(key: true), generation: 0, now: ms(10))   // K2
        _ = s.ack(seq: 0, now: ms(20))                            // K1 acked, K2 still pending
        let actions = s.pace(now: ms(411))
        #expect(actions.contains(.keyframe) && !actions.contains(.refresh))
        #expect(s.need == .keyframe)
    }

    @Test func aMissingFirstKeyframeIsRequestedAfter300msThenEvery300ms() {
        var s = BrowserMediaSender()
        #expect(s.pace(now: ms(0)).isEmpty)                       // arms silently
        #expect(s.pace(now: ms(299)).isEmpty)
        #expect(s.pace(now: ms(300)) == [.keyframe])
        #expect(s.pace(now: ms(599)).isEmpty)
        #expect(s.pace(now: ms(600)) == [.keyframe])
    }

    @Test func aMissingKeyframeAfterEncoderRestartIsRequestedToo() {
        var s = BrowserMediaSender()
        _ = s.admit(rec(key: true), generation: 0, now: ms(0))
        _ = s.ack(seq: 0, now: ms(5))
        s.encoderRestarted()
        #expect(s.pace(now: ms(1000)).isEmpty)
        #expect(s.pace(now: ms(1299)).isEmpty)
        #expect(s.pace(now: ms(1300)) == [.keyframe])
        #expect(s.pace(now: ms(1600)) == [.keyframe])
    }

    @Test func anAdmittedKeyframeCancelsTheFirstKeyframeRetry() {
        var s = BrowserMediaSender()
        #expect(s.pace(now: ms(0)).isEmpty)
        #expect(s.pace(now: ms(300)) == [.keyframe])
        _ = s.admit(rec(key: true), generation: 0, now: ms(310))
        _ = s.ack(seq: 0, now: ms(320))
        #expect(s.pace(now: ms(900)).isEmpty)
    }

    @Test func abandonCutRoundsLikeRateTick() {
        var s = BrowserMediaSender(limits: .init(startBitrate: 1_000_003))
        _ = s.admit(rec(key: true), generation: 0, now: ms(0))
        #expect(s.pace(now: ms(401)).contains(.rate(bitrate: 600_002)))   // 600001.8 rounds, not truncates
    }

    @Test func rateDropPastTheHoldBudgetHoldsAtOnce() {
        var s = BrowserMediaSender()                              // 4 Mbps: 50_000 bytes budget
        _ = s.admit(rec(key: true, bytes: 100), generation: 0, now: ms(0))
        _ = s.ack(seq: 0, now: ms(10))                            // floor 10 ms
        _ = s.admit(rec(bytes: 100), generation: 0, now: ms(100))
        _ = s.ack(seq: 1, now: ms(230))                           // 120 ms queueing: x0.8 -> 3.2 Mbps, 40_000 bytes
        #expect(s.admit(rec(bytes: 45_000), generation: 0, now: ms(240)).actions.isEmpty)
        #expect(!s.held)
        #expect(s.rateTick(now: ms(300)) == [.rate(bitrate: 3_200_000), .hold(true)])
        #expect(s.held)
    }

    @Test func rateRisePastTheHeldBytesReleasesAtOnce() {
        var s = BrowserMediaSender(limits: .init(startBitrate: 2_000_000))   // 25_000 bytes budget
        _ = s.admit(rec(key: true, bytes: 100), generation: 0, now: ms(0))
        _ = s.ack(seq: 0, now: ms(10))
        _ = s.admit(rec(bytes: 100), generation: 0, now: ms(20))
        _ = s.ack(seq: 1, now: ms(30))                            // no queueing: x1.08 -> 2.16 Mbps, 27_000 bytes
        #expect(s.admit(rec(bytes: 26_000), generation: 0, now: ms(40)).actions == [.hold(true)])
        #expect(s.rateTick(now: ms(200)) == [.rate(bitrate: 2_160_000), .hold(false)])
        #expect(!s.held)
    }
}
