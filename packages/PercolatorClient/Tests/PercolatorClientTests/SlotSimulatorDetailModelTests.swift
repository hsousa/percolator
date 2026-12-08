import Foundation
import PercolatorProtocol
import Synchronization
import Testing
@testable import PercolatorClient

private final class FakeDetailSource: SlotSimulatorDetailSource, Sendable {
    struct Failed: Error {}
    struct State {
        var samples: [SlotTimelineSample] = []
        var screenshot: SlotSimulatorScreenshot? = SlotSimulatorScreenshot(jpeg: Data([1]), foregroundBundleID: "a.b")
        var sampleAsks: [String] = []
        var screenshotAsks: [String] = []
        /// What the clock reads once a still was answered.
        var answeredAt: Date?
        var time = Date(timeIntervalSince1970: 100)
    }

    let state = Mutex(State())

    var asks: Int { state.withLock { $0.sampleAsks.count + $0.screenshotAsks.count } }

    func slotSimulatorSamples(udid: String) async throws -> [SlotTimelineSample] {
        state.withLock {
            $0.sampleAsks.append(udid)
            return $0.samples
        }
    }

    func slotSimulatorScreenshot(udid: String) async throws -> SlotSimulatorScreenshot {
        let shot = state.withLock {
            $0.screenshotAsks.append(udid)
            if let answeredAt = $0.answeredAt { $0.time = answeredAt }
            return $0.screenshot
        }
        guard let shot else { throw Failed() }
        return shot
    }
}

/// The simulator detail's refreshes (#1308).
@MainActor @Suite(.timeLimit(.minutes(1))) struct SlotSimulatorDetailModelTests {
    private let source = FakeDetailSource()
    private let clock = ManualClock()
    private let takenAt = Date(timeIntervalSince1970: 100)

    private func make() -> SlotSimulatorDetailModel {
        let source = source, takenAt = takenAt
        return SlotSimulatorDetailModel(udid: "U1", source: { source }, clock: clock, now: { takenAt })
    }

    @Test func asksAtOnceAndEveryFiveSecondsUntilCancelled() async {
        let model = make()
        let sample = SlotTimelineSample(at: takenAt, cpuPercent: 1, footprintBytes: 2, processes: 3)
        source.state.withLock { $0.samples = [sample] }
        let running = Task { await model.run() }
        await clock.waitForSleepers(2)
        #expect(source.state.withLock { $0.sampleAsks } == ["U1"])
        #expect(source.state.withLock { $0.screenshotAsks } == ["U1"])
        #expect(model.samples == [sample])
        #expect(model.picture == SlotSimulatorDetailModel.Picture(jpeg: Data([1]), takenAt: takenAt))
        #expect(model.foregroundBundleID == "a.b")

        clock.advance(by: SlotSimulatorDetailModel.interval)
        #expect(await waitFor { source.asks == 4 })
        await clock.waitForSleepers(2)

        running.cancel()
        await running.value
        clock.advance(by: .seconds(60))
        #expect(await staysFalse(for: .milliseconds(100)) { source.asks != 4 }, "asked after the detail closed")
    }

    /// A slow answer must not read as a fresh picture.
    @Test func thePicturesAgeCountsFromWhenItWasAsked() async {
        let source = source
        source.state.withLock { $0.answeredAt = Date(timeIntervalSince1970: 130) }
        let model = SlotSimulatorDetailModel(udid: "U1", source: { source }, clock: clock, now: { source.state.withLock { $0.time } })
        let running = Task { await model.run() }
        await clock.waitForSleepers(2)
        #expect(model.picture?.takenAt == Date(timeIntervalSince1970: 100))
        running.cancel()
        await running.value
    }

    @Test func aFailedStillDropsThePictureAndTheApp() async {
        let model = make()
        let running = Task { await model.run() }
        await clock.waitForSleepers(2)
        source.state.withLock { $0.screenshot = nil }
        clock.advance(by: SlotSimulatorDetailModel.interval)
        #expect(await waitFor { model.picture == nil })
        #expect(model.foregroundBundleID == nil)
        running.cancel()
        await running.value
    }

    @Test func withoutAConnectionThereIsNoPicture() async {
        let model = SlotSimulatorDetailModel(udid: "U1", source: { nil }, clock: clock)
        let running = Task { await model.run() }
        await clock.waitForSleepers(2)
        #expect(model.picture == nil && model.samples.isEmpty)
        running.cancel()
        await running.value
    }
}
