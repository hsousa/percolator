import Testing
@testable import PercolatorClient

@Suite(.timeLimit(.minutes(1))) struct BackoffTests {
    @Test func delaysDoubleFromTheInitialValueAndStopAtTheMaximum() {
        let backoff = Backoff.standard
        let delays = (1 ... 7).map { backoff.delay(forAttempt: $0) }
        #expect(delays == [.milliseconds(500), .seconds(1), .seconds(2), .seconds(4), .seconds(8), .seconds(10), .seconds(10)])
    }

    @Test func anAttemptBelowOneIsTreatedAsTheFirst() {
        #expect(Backoff.standard.delay(forAttempt: 0) == .milliseconds(500))
    }
}
