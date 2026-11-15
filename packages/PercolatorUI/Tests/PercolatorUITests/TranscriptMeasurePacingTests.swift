import Foundation
import Testing
@testable import PercolatorUI

/// The measuring budget of scroll ticks and the idle pass after them (#629).
@MainActor @Suite(.timeLimit(.minutes(1))) struct TranscriptMeasurePacingTests {
    @Test func aBudgetExpiresAfterTheTickBudget() {
        let clock = ManualClock()
        let pacing = TranscriptMeasurePacing(clock: clock)
        let expired = pacing.budget()
        #expect(!expired())
        clock.advance(by: TranscriptMeasurePacing.tickBudget - .microseconds(1))
        #expect(!expired())
        clock.advance(by: .microseconds(1))
        #expect(expired())
        // A new budget starts from now.
        #expect(!pacing.budget()())
    }

    @Test func idleWorkRunsOnceTicksStopAndKeepsGoingUntilDone() async {
        let clock = ManualClock()
        let pacing = TranscriptMeasurePacing(clock: clock)
        var chunks = 0
        pacing.scrolled { expired in
            #expect(!expired())
            chunks += 1
            return chunks < 3
        }
        #expect(pacing.isScrolling)
        await clock.waitForSleepers(1)
        #expect(chunks == 0)
        clock.advance(by: TranscriptMeasurePacing.idleDelay)
        #expect(await HostFixtures.eventually { !pacing.isScrolling })
        #expect(chunks == 3)
        #expect(pacing.idlePasses == 1)
    }

    @Test func aTickWhileWaitingStartsTheWaitOver() async {
        let clock = ManualClock()
        let pacing = TranscriptMeasurePacing(clock: clock)
        var ran = 0
        pacing.scrolled { _ in ran += 1; return false }
        await clock.waitForSleepers(1)
        clock.advance(by: .milliseconds(60))
        pacing.scrolled { _ in ran += 10; return false }
        await clock.waitForSleepers(1)
        clock.advance(by: .milliseconds(60))
        await runMainLoop(for: 0.05)
        #expect(ran == 0, "the first wait was not cancelled")
        #expect(pacing.isScrolling)
        clock.advance(by: .milliseconds(40))
        #expect(await HostFixtures.eventually { !pacing.isScrolling })
        #expect(ran == 10)
        #expect(pacing.idlePasses == 1)
    }

    @Test func aTickDuringIdleWorkStopsIt() async {
        let clock = ManualClock()
        let pacing = TranscriptMeasurePacing(clock: clock)
        var chunks = 0
        pacing.scrolled { _ in
            chunks += 1
            if chunks == 2 { pacing.scrolled { _ in false } }  // A tick arrives between chunks.
            return true
        }
        await clock.waitForSleepers(1)
        clock.advance(by: TranscriptMeasurePacing.idleDelay)
        #expect(await HostFixtures.eventually { chunks >= 2 })
        await runMainLoop(for: 0.05)
        #expect(chunks == 2)
        #expect(pacing.isScrolling, "the new tick's wait is pending")
        // Quiet again: the newest tick's work runs.
        await clock.waitForSleepers(1)
        clock.advance(by: TranscriptMeasurePacing.idleDelay)
        #expect(await HostFixtures.eventually { !pacing.isScrolling })
        #expect(pacing.idlePasses == 2)
        #expect(chunks == 2)
    }

    @Test func ticksWhileWaitingShareOneWait() async {
        let clock = ManualClock()
        let pacing = TranscriptMeasurePacing(clock: clock)
        for _ in 0 ..< 5 { pacing.scrolled { _ in false } }
        await clock.waitForSleepers(1)
        await runMainLoop(for: 0.02)
        #expect(clock.sleeperCount == 1)
        pacing.cancel()
    }

    @Test func cancellingStopsTheWait() async {
        let clock = ManualClock()
        let pacing = TranscriptMeasurePacing(clock: clock)
        var ran = false
        pacing.scrolled { _ in ran = true; return false }
        await clock.waitForSleepers(1)
        pacing.cancel()
        #expect(!pacing.isScrolling)
        clock.advance(by: TranscriptMeasurePacing.idleDelay)
        await runMainLoop(for: 0.05)
        #expect(!ran)
        #expect(pacing.idlePasses == 0)
    }
}

/// The table's record of finished replies waiting on their parse (#629).
@MainActor @Suite(.timeLimit(.minutes(1))) struct TranscriptMarkdownWaitsTests {
    static func waits() -> TranscriptMarkdownWaits {
        TranscriptMarkdownWaits(parses: MarkdownParses(cache: MarkdownBlockCache(countLimit: 50)))
    }

    static let reply = TranscriptItem.row(.text(id: "a", text: "Some *text*", isStreaming: false))

    @Test func onlyAnUnparsedFinishedReplyWaits() {
        let waits = Self.waits()
        #expect(waits.pendingTexts(Self.reply) == ["Some *text*"])
        #expect(waits.pendingTexts(.row(.text(id: "s", text: "streaming", isStreaming: true))).isEmpty)
        #expect(waits.pendingTexts(.row(.thinking(id: "t", text: "hmm", isStreaming: false))).isEmpty)
        #expect(waits.pendingTexts(.bottom).isEmpty)
        _ = waits.parses.cache.parse("Some *text*", linkingFiles: false)
        #expect(waits.pendingTexts(Self.reply).isEmpty)
    }

    @Test func aSubagentsNestedRepliesWait() {
        let waits = Self.waits()
        let child = TranscriptRow.text(id: "c", text: "Child *reply*", isStreaming: false)
        let streaming = TranscriptRow.text(id: "d", text: "still going", isStreaming: true)
        let tool = TranscriptItem.row(.tool(ToolRow(id: "t", name: "Task", input: .object([:]), result: nil, children: [child, streaming])))
        #expect(waits.pendingTexts(tool) == ["Child *reply*"])
        _ = waits.parses.cache.parse("Child *reply*", linkingFiles: false)
        #expect(waits.pendingTexts(tool).isEmpty)
    }

    @Test func linkingFilesIsPartOfWhatIsParsed() {
        let waits = Self.waits()
        _ = waits.parses.cache.parse("Some *text*", linkingFiles: false)
        #expect(waits.pendingTexts(Self.reply).isEmpty)
        waits.linkingFiles = true
        #expect(waits.pendingTexts(Self.reply) == ["Some *text*"])
    }

    @Test func anEvictedTextWaitsAgain() {
        let waits = Self.waits()
        _ = waits.parses.cache.parse("Some *text*", linkingFiles: false)
        #expect(waits.pendingTexts(Self.reply).isEmpty)
        waits.parses.cache.removeAll()
        #expect(waits.pendingTexts(Self.reply) == ["Some *text*"])
    }

    @Test func aRowWithSeveralTextsHearsTheLandingOnceAllAreParsed() async {
        let waits = Self.waits()
        waits.parses.holdsParses = true
        var landed: [String] = []
        waits.request(["one", "two"], for: "a") { landed.append($0) }
        waits.parses.holdsParses = false
        #expect(await HostFixtures.eventually { !landed.isEmpty })
        #expect(waits.parses.cache.cached("one", linkingFiles: false) != nil)
        #expect(waits.parses.cache.cached("two", linkingFiles: false) != nil)
        #expect(landed == ["a"])
    }

    @Test func aRowAsksOnceAndHearsTheLandingOnce() async {
        let waits = Self.waits()
        waits.parses.holdsParses = true
        var landed: [String] = []
        waits.request(["Some *text*"], for: "a") { landed.append($0) }
        waits.request(["Some *text*"], for: "a") { landed.append($0) }
        #expect(waits.awaiting == ["a"])
        #expect(waits.parses.inFlight == 1)
        waits.parses.holdsParses = false
        #expect(await HostFixtures.eventually { !landed.isEmpty })
        await runMainLoop(for: 0.02)
        #expect(landed == ["a"])
        #expect(waits.awaiting.isEmpty)
    }

    @Test func aRowGoneBeforeItsParseLandsHearsNothing() async {
        let waits = Self.waits()
        waits.parses.holdsParses = true
        var landed: [String] = []
        waits.request(["Some *text*"], for: "a") { landed.append($0) }
        waits.prune(keeping: ["b"])
        #expect(waits.awaiting.isEmpty)
        waits.parses.holdsParses = false
        #expect(await HostFixtures.eventually { waits.parses.inFlight == 0 })
        await runMainLoop(for: 0.02)
        #expect(landed.isEmpty)
    }

    @Test func parsingNowLeavesNothingPending() {
        let waits = Self.waits()
        waits.parseNow("Some *text*")
        #expect(waits.pendingTexts(Self.reply).isEmpty)
        #expect(waits.parses.cache.mainThreadParses == 1)
    }
}
