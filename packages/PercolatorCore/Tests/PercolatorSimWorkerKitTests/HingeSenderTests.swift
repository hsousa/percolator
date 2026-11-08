import Foundation
import Testing
@testable import PercolatorSimWorkerKit

private final class Recorder: @unchecked Sendable {
    private let lock = NSLock()
    private var angles: [Double] = []
    private var sleeps: [ContinuousClock.Instant] = []
    func sent(_ angle: Double) { lock.withLock { angles.append(angle) } }
    func slept(_ until: ContinuousClock.Instant) { lock.withLock { sleeps.append(until) } }
    var sentAngles: [Double] { lock.withLock { angles } }
    var sleepDeadlines: [ContinuousClock.Instant] { lock.withLock { sleeps } }
}

@Suite(.timeLimit(.minutes(1))) struct HingeSenderTests {
    private func sweeper(_ recorder: Recorder, origin: ContinuousClock.Instant) -> HingeSweeper {
        HingeSweeper(now: { origin }, sleepUntil: { recorder.slept($0) })
    }

    @Test func aSweepSendsSmoothstepStepsEndingExactlyOnTheTarget() async throws {
        let recorder = Recorder()
        try await sweeper(recorder, origin: .now).run(from: 0, to: 180, ms: 600) { recorder.sent($0) }
        let angles = recorder.sentAngles
        #expect(angles.count == 19)  // ceil(600 / 33)
        #expect(angles.last == 180)
        #expect(zip(angles, angles.dropFirst()).allSatisfy { $0 <= $1 })
        #expect(angles.first! < 5)  // smoothstep eases in
    }

    @Test func aSweepDownEndsOnTheTargetToo() async throws {
        let recorder = Recorder()
        try await sweeper(recorder, origin: .now).run(from: 180, to: 20, ms: 300) { recorder.sent($0) }
        #expect(recorder.sentAngles.last == 20)
        #expect(zip(recorder.sentAngles, recorder.sentAngles.dropFirst()).allSatisfy { $0 >= $1 })
    }

    @Test func zeroMillisecondsIsOneEventSentAtOnce() async throws {
        let recorder = Recorder()
        try await sweeper(recorder, origin: .now).run(from: 0, to: 90, ms: 0) { recorder.sent($0) }
        #expect(recorder.sentAngles == [90])
        #expect(recorder.sleepDeadlines.isEmpty)
    }

    @Test func stepsAreSentAtAbsoluteOffsetsFromTheStartEndingAtMs() async throws {
        let recorder = Recorder()
        let origin = ContinuousClock.now
        try await sweeper(recorder, origin: origin).run(from: 0, to: 180, ms: 600) { recorder.sent($0) }
        let offsets = recorder.sleepDeadlines.map { ($0 - origin) / .milliseconds(1) }
        #expect(offsets.last == 600)
        #expect(zip(offsets, offsets.dropFirst()).allSatisfy { $0 < $1 })
        #expect(offsets.count == recorder.sentAngles.count)
    }

    @Test func aFailedSendStopsTheSweep() async {
        let recorder = Recorder()
        await #expect(throws: HingeError.self) {
            try await sweeper(recorder, origin: .now).run(from: 0, to: 180, ms: 600) { angle in
                recorder.sent(angle)
                if recorder.sentAngles.count == 3 { throw HingeError("stalled") }
            }
        }
        #expect(recorder.sentAngles.count == 3)
    }

    @Test func cancellationIsHonouredBetweenSteps() async {
        let recorder = Recorder()
        let task = Task {
            try await sweeper(recorder, origin: .now).run(from: 0, to: 180, ms: 600) { angle in
                recorder.sent(angle)
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(recorder.sentAngles.count == 1)
    }

    @Test func theLiveSenderRefusesAnInvalidUdid() async {
        await #expect(throws: HingeError("invalid udid")) {
            try await GuestHingeSender(developerDir: { "" }).sweep(udid: "nope", from: 0, to: 90, ms: 0)
        }
    }
}
