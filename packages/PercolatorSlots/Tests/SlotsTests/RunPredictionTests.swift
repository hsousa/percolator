import Foundation
@testable import Slots
import Testing

@Suite(.timeLimit(.minutes(1)))
struct RunPredictionTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    /// A run of `label` lasting `run` seconds, ending `seq` seconds after `now` (higher seq = newer).
    func record(
        _ run: TimeInterval, seq: UInt64 = 1, label: String = "test", project: String = "p", pool: String = "xcode", exit: Int32 = 0,
        cold: Bool? = nil, admitted: Bool = true
    ) -> RunRecord {
        let end = now.addingTimeInterval(Double(seq))
        return RunRecord(
            pool: pool, seq: seq, pid: 1, label: label, command: "c", project: project, worktree: "/w", weight: 1, budget: 3,
            usedAtAdmission: 2, jobs: 6, cores: 18, enqueuedAt: end.addingTimeInterval(-run - 30),
            admittedAt: admitted ? end.addingTimeInterval(-run) : nil, endedAt: end, exit: exit, cpuSeconds: nil, peakMemoryBytes: nil,
            cold: cold
        )
    }

    func ticket(label: String = "test", project: String = "p", pool: String = "xcode", cold: Bool? = nil) -> Ticket {
        Ticket(seq: 1, pid: 1, pool: pool, weight: 1, project: project, worktree: "/w", label: label, command: "c", enqueuedAt: now, cold: cold)
    }

    @Test func emptyHistoryPredictsNothing() {
        #expect(RunPrediction([]).seconds(for: ticket()) == nil)
        #expect(RunPrediction.none.seconds(for: ticket()) == nil)
    }

    /// One sample is enough, and short runs count (no `WeightSuggestion` minimums: they are what we want to find).
    @Test func oneShortRunPredicts() {
        #expect(RunPrediction([record(2)]).seconds(for: ticket()) == 2)
    }

    @Test func medianOfTheNewestWindow() {
        // 20 newest are 100 s; the older 600 s runs fall out of the window.
        let old = (0..<10).map { record(600, seq: UInt64($0)) }
        let new = (10..<30).map { record(100, seq: UInt64($0)) }
        #expect(RunPrediction(old + new).seconds(for: ticket()) == 100)
        // Median, not mean: one outlier doesn't move it; even counts average the middle two.
        #expect(RunPrediction([record(10, seq: 1), record(20, seq: 2), record(1000, seq: 3)]).seconds(for: ticket()) == 20)
        #expect(RunPrediction([record(10, seq: 1), record(20, seq: 2)]).seconds(for: ticket()) == 15)
    }

    /// Only runs that succeeded: a fast failure (compile error, not found) says nothing about how long the run takes.
    @Test func onlySuccessfulAdmittedRunsCount() {
        let records = [
            record(60, seq: 1), record(5, seq: 2, exit: 124), record(5, seq: 3, exit: 130), record(5, seq: 4, admitted: false),
            record(15, seq: 5, exit: 1), record(3, seq: 6, exit: 65), record(1, seq: 7, exit: 127), record(80, seq: 8)
        ]
        #expect(RunPrediction(records).seconds(for: ticket()) == 70)
    }

    @Test func keyedByPoolProjectLabelAndCold() {
        let records = [
            record(10, seq: 1), record(500, seq: 2, cold: true), record(30, seq: 3, label: "build"), record(40, seq: 4, project: "q"),
            record(50, seq: 5, pool: "tests"),
        ]
        let prediction = RunPrediction(records)
        #expect(prediction.seconds(for: ticket()) == 10)
        #expect(prediction.seconds(for: ticket(cold: false)) == 10)
        #expect(prediction.seconds(for: ticket(cold: true)) == 500)
        #expect(prediction.seconds(for: ticket(label: "build")) == 30)
        #expect(prediction.seconds(for: ticket(project: "q")) == 40)
        #expect(prediction.seconds(for: ticket(pool: "tests")) == 50)
    }

    /// A label with history only for the other cold value uses that before the pool median: a cold build of a label known
    /// warm is at least that long, never the pool's typical short ticket.
    @Test func coldWithoutColdHistoryUsesTheLabelsWarmMedian() {
        let records = [
            record(600, seq: 1, label: "build"), record(20, seq: 2), record(20, seq: 3), record(900, seq: 4, label: "boot", cold: true)
        ]
        let prediction = RunPrediction(records)
        #expect(prediction.seconds(for: ticket(label: "build", cold: true)) == 600)
        #expect(prediction.seconds(for: ticket(label: "boot")) == 900)
        #expect(prediction.seconds(for: ticket(label: "build", project: "q", cold: true)) == 310)
    }

    /// An unknown key gets the median of its pool's usable runs; a pool without any gets nothing.
    @Test func unknownLabelUsesThePoolMedian() {
        let records = [record(10, seq: 1, label: "a"), record(20, seq: 2, label: "b"), record(90, seq: 3, label: "c"),
                       record(5, seq: 4, exit: 124), record(700, seq: 5, pool: "vm")]
        let prediction = RunPrediction(records)
        #expect(prediction.seconds(for: ticket(label: "new")) == 20)
        #expect(prediction.seconds(for: ticket(label: "new", project: "other", cold: true)) == 20)
        #expect(prediction.seconds(for: ticket(pool: "screen")) == nil)
    }

    // MARK: - Cache

    @Test func cacheReloadsWhenTheHistoryChanges() throws {
        let root = TempRoot()
        let history = RunHistory(root: root.url)
        let cache = RunPredictionCache()
        #expect(cache.prediction(history).seconds(for: ticket()) == nil)
        try history.append(record(40, seq: 1), now: now)
        #expect(cache.prediction(history).seconds(for: ticket()) == 40)
        try history.append(record(60, seq: 2), now: now)
        #expect(cache.prediction(history).seconds(for: ticket()) == 50)
        try FileManager.default.removeItem(at: history.file)
        #expect(cache.prediction(history).seconds(for: ticket()) == nil)
    }
}
