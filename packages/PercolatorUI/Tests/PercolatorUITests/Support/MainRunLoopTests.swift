import Foundation
import Testing

@MainActor
@Suite(.timeLimit(.minutes(1))) struct MainRunLoopTests {
    @Test(arguments: [0.03, 0.1]) func itWaitsAtLeastTheTimeAsked(seconds: Double) async {
        let start = ContinuousClock.now
        await runMainLoop(for: seconds)
        #expect(ContinuousClock.now - start >= .seconds(seconds))
    }

    @Test func otherMainActorWorkRunsDuringEvenAnEmptyWait() async {
        var ran = false
        Task { ran = true }
        await runMainLoop(for: 0)
        #expect(ran)
    }

    /// Cancelled while it waits, and before it starts. The waits end by themselves within the suite's time limit, so a
    /// broken cancellation fails here instead of hanging the run (`wait.value` ignores the test's own cancellation).
    @Test func aCancelledWaitEndsAtOnce() async {
        let length = 40.0
        let start = ContinuousClock.now
        let wait = Task { await runMainLoop(for: length) }
        await runMainLoop(for: 0.01)
        wait.cancel()
        await wait.value
        let cancelledFirst = Task { await runMainLoop(for: length) }
        cancelledFirst.cancel()
        await cancelledFirst.value
        // Not `TestTiming.prompt`: a loaded full run can hold the main actor for seconds per turn.
        #expect(ContinuousClock.now - start < .seconds(length))
    }
}
