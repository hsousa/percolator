import Foundation
import Testing

@testable import PercolatorUI

@MainActor
private final class FakeSynthesizer: SpeechSynthesizing {
    var onFinish: (@MainActor () -> Void)?
    private(set) var spoken: [String] = []
    private(set) var stopCount = 0
    /// Every call in order: `speak:<text>` and `stop`.
    private(set) var calls: [String] = []

    func speak(_ text: String) {
        spoken.append(text)
        calls.append("speak:\(text)")
    }

    func stop() {
        stopCount += 1
        calls.append("stop")
    }
}

@MainActor
@Suite("MessageReader", .timeLimit(.minutes(1)))
struct MessageReaderTests {
    private func make() -> (MessageReader, FakeSynthesizer) {
        let fake = FakeSynthesizer()
        return (MessageReader(synthesizer: fake), fake)
    }

    @Test func readSpeaksTheProseNotTheMarkdown() {
        let (reader, fake) = make()
        reader.read(rowID: "a#0", markdown: "run `ls` now\n\n```\nx\n```")
        #expect(reader.speakingRowID == "a#0")
        #expect(fake.spoken == ["run ls now"])
    }

    @Test func readingAnotherRowSwitches() {
        let (reader, fake) = make()
        reader.read(rowID: "a", markdown: "one")
        reader.read(rowID: "b", markdown: "two")
        #expect(reader.speakingRowID == "b")
        #expect(fake.spoken == ["one", "two"])
        #expect(fake.calls == ["speak:one", "stop", "speak:two"])
    }

    @Test func readingTheSameRowAgainRestartsIt() {
        let (reader, fake) = make()
        reader.read(rowID: "a", markdown: "one")
        reader.read(rowID: "a", markdown: "one")
        #expect(reader.speakingRowID == "a")
        #expect(fake.calls == ["speak:one", "stop", "speak:one"])
    }

    @Test func stopClearsImmediately() {
        let (reader, fake) = make()
        reader.read(rowID: "a", markdown: "one")
        reader.stop()
        #expect(reader.speakingRowID == nil)
        #expect(fake.stopCount == 1)
    }

    @Test func stopWhenIdleDoesNothing() {
        let (reader, fake) = make()
        reader.stop()
        #expect(fake.stopCount == 0)
        #expect(reader.speakingRowID == nil)
    }

    @Test func doubleStopStopsOnce() {
        let (reader, fake) = make()
        reader.read(rowID: "a", markdown: "one")
        reader.stop()
        reader.stop()
        #expect(fake.stopCount == 1)
    }

    @Test func finishClears() {
        let (reader, fake) = make()
        reader.read(rowID: "a", markdown: "one")
        fake.onFinish?()
        #expect(reader.speakingRowID == nil)
    }

    @Test func finishAfterStopLeavesANewReadAlone() {
        let (reader, fake) = make()
        reader.read(rowID: "a", markdown: "one")
        let stale = fake.onFinish
        reader.stop()
        reader.read(rowID: "b", markdown: "two")
        stale?()  // the stopped utterance's late callback
        #expect(reader.speakingRowID == "b")
    }

    @Test func staleFinishFromAReplacedReadDoesNotClearTheNewRow() {
        let (reader, fake) = make()
        reader.read(rowID: "a", markdown: "one")
        let stale = fake.onFinish
        reader.read(rowID: "b", markdown: "two")
        stale?()
        #expect(reader.speakingRowID == "b")
        fake.onFinish?()
        #expect(reader.speakingRowID == nil)
    }

    @Test func emptyProseIsANoOpAndKeepsAPlayingRow() {
        let (reader, fake) = make()
        reader.read(rowID: "a", markdown: "one")
        reader.read(rowID: "b", markdown: "```\ncode\n```")
        #expect(reader.speakingRowID == "a")
        #expect(fake.spoken == ["one"])
        #expect(fake.stopCount == 0)
    }

    @Test func stopIfReadingStopsOnlyForTheSpeakingRow() {
        let (reader, _) = make()
        reader.read(rowID: "a", markdown: "one")
        reader.stopIfReading(any: ["x", "y"])
        #expect(reader.speakingRowID == "a")
        reader.stopIfReading(any: ["x", "a"])
        #expect(reader.speakingRowID == nil)
    }

    @Test func rowsChangedStopsOnlyWhenTheRowLeft() {
        let (reader, _) = make()
        reader.read(rowID: "a", markdown: "one")
        reader.rowsChanged(from: ["b"], to: [])
        #expect(reader.speakingRowID == "a")
        reader.rowsChanged(from: ["a", "b"], to: ["a"])
        #expect(reader.speakingRowID == "a")
        reader.rowsChanged(from: ["a", "b"], to: ["b"])
        #expect(reader.speakingRowID == nil)
    }
}

/// A clock the test releases by hand: a timer's sleep waits here until `release()`.
@MainActor
private final class TimerGate {
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func sleep(_ duration: Duration) async {
        await withCheckedContinuation { waiters.append($0) }
    }

    func release() {
        let pending = waiters
        waiters = []
        for waiter in pending { waiter.resume() }
    }

    /// Lets the main actor run the tasks `release()` resumed.
    func settle() async { for _ in 0..<20 { await Task.yield() } }
}

@MainActor
@Suite("SilentSpeechSynthesizer", .timeLimit(.minutes(1)))
struct SilentSpeechSynthesizerTests {
    private func make(_ gate: TimerGate) -> SilentSpeechSynthesizer {
        SilentSpeechSynthesizer(finishAfter: .seconds(1)) { await gate.sleep($0) }
    }

    @Test func stopFinishesTheCurrentUtterance() {
        let silent = SilentSpeechSynthesizer()
        var finishes = 0
        silent.onFinish = { finishes += 1 }
        silent.speak("hi")
        silent.stop()
        #expect(finishes == 1)
        silent.stop()
        #expect(finishes == 1)
    }

    @Test func finishesByItselfWhenTheTimerElapses() async {
        let gate = TimerGate()
        let silent = make(gate)
        var finishes = 0
        silent.onFinish = { finishes += 1 }
        silent.speak("hi")
        await gate.settle()
        #expect(finishes == 0)
        gate.release()
        await gate.settle()
        #expect(finishes == 1)
    }

    @Test func stopBeforeTheTimerElapsesCancelsIt() async {
        let gate = TimerGate()
        let silent = make(gate)
        var finishes = 0
        silent.onFinish = { finishes += 1 }
        silent.speak("hi")
        await gate.settle()
        silent.stop()
        gate.release()
        await gate.settle()
        #expect(finishes == 1)
    }

    @Test func replacingAnUtteranceDoesNotFinishTheOldOne() async {
        let gate = TimerGate()
        let silent = make(gate)
        var finishes = 0
        silent.onFinish = { finishes += 1 }
        silent.speak("one")
        await gate.settle()
        silent.speak("two")
        await gate.settle()
        gate.release()  // both timers elapse; the replaced one was cancelled
        await gate.settle()
        #expect(finishes == 1)
    }

    @Test func theDefaultInitializerStillTimesOutOnTheRealClock() async {
        let silent = SilentSpeechSynthesizer(finishAfter: .milliseconds(20))
        var finishes = 0
        silent.onFinish = { finishes += 1 }
        silent.speak("hi")
        for _ in 0..<500 where finishes == 0 { do { try await Task.sleep(for: .milliseconds(20)) } catch { break } }
        #expect(finishes == 1)
    }
}

@MainActor
@Suite("SystemSpeechSynthesizer", .timeLimit(.minutes(1)))
struct SystemSpeechSynthesizerTests {
    @Test func tracksOnlyTheCurrentUtterance() {
        var current = CurrentUtterance()
        let firstObject = NSObject()
        let secondObject = NSObject()
        let first = ObjectIdentifier(firstObject)
        let second = ObjectIdentifier(secondObject)
        current.begin(firstObject)
        current.begin(secondObject)
        let firstEnded = current.end(first)
        let secondEnded = current.end(second)
        let secondAgain = current.end(second)
        #expect(!firstEnded)
        #expect(secondEnded)
        #expect(!secondAgain)
        #expect(current.unendedCount == 0)
    }

    /// A replaced utterance stays alive until its own end is handled, so the next one can't take its identity and be
    /// ended by its late cancel.
    @Test func keepsAReplacedUtteranceUntilItsEndIsHandled() {
        var current = CurrentUtterance()
        weak var replaced: NSObject?
        let firstID: ObjectIdentifier
        do {
            let first = NSObject()
            replaced = first
            firstID = ObjectIdentifier(first)
            current.begin(first)
        }
        let second = NSObject()
        current.begin(second)
        #expect(replaced != nil)
        #expect(ObjectIdentifier(second) != firstID)
        let firstEnded = current.end(firstID)
        #expect(!firstEnded)
        #expect(replaced == nil)
        let secondEnded = current.end(ObjectIdentifier(second))
        #expect(secondEnded)
        #expect(current.unendedCount == 0)
    }
}
