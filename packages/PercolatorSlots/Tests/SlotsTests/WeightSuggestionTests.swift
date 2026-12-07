import Foundation
@testable import Slots
import Testing

@Suite(.timeLimit(.minutes(1)))
struct WeightSuggestionTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let key = WeightSuggestion.Key(pool: "xcode", project: "percolator", label: "test PercolatorCore")

    /// A run of `key` lasting `run` seconds that used `coresUsed` cores on average.
    func record(
        _ coresUsed: Double, run: TimeInterval = 60, seq: UInt64 = 1, exit: Int32 = 0, label: String? = nil, project: String = "percolator",
        pool: String = "xcode", cpu: Bool = true
    ) -> RunRecord {
        let end = now.addingTimeInterval(Double(seq))
        return RunRecord(
            pool: pool, seq: seq, pid: 1, label: label ?? key.label, command: "c", project: project, worktree: "/w", weight: 1, budget: 3,
            usedAtAdmission: 0, jobs: 18, cores: 18, enqueuedAt: end.addingTimeInterval(-run), admittedAt: end.addingTimeInterval(-run),
            endedAt: end, exit: exit, cpuSeconds: cpu ? coresUsed * run : nil, peakMemoryBytes: nil
        )
    }

    func runs(_ cores: [Double]) -> [RunRecord] { cores.enumerated().map { record($1, seq: UInt64($0)) } }

    func suggest(_ records: [RunRecord], cores: Int = 18, budget: Int = 3) -> Int? {
        WeightSuggestion.suggest(records, for: key, cores: cores, budget: budget)
    }

    @Test func fewerThanMinimumSamplesSuggestNothing() {
        #expect(suggest([]) == nil)
        #expect(suggest(runs(Array(repeating: 12, count: WeightSuggestion.minSamples - 1))) == nil)
        #expect(suggest(runs(Array(repeating: 12, count: WeightSuggestion.minSamples))) == 2)
    }

    /// One share = cores / budget = 6 cores here; round half up.
    @Test(arguments: [(1.0, 1), (8.4, 1), (8.99, 1), (9.0, 2), (14.9, 2), (15.0, 3)])
    func sharesRoundHalfUp(_ cores: Double, _ weight: Int) {
        #expect(suggest(runs(Array(repeating: cores, count: 5))) == weight)
    }

    /// A run held under every core (cores per build, #1299) shows what it was given, not what it wants: it can raise
    /// its weight, never lower it.
    @Test func aCappedRunNeverLowersItsWeight() {
        func capped(_ used: Double, jobs: Int) -> [RunRecord] {
            runs(Array(repeating: used, count: 5)).map {
                var record = $0
                record.weight = 2
                record.jobs = jobs
                return record
            }
        }
        #expect(suggest(capped(4, jobs: 6)) == 2)
        #expect(suggest(capped(17, jobs: 17)) == 3)
        #expect(suggest(capped(4, jobs: 18)) == 1)
    }

    @Test func clampsToOneAndTheBudget() {
        #expect(suggest(runs(Array(repeating: 0, count: 5))) == 1)
        #expect(suggest(runs(Array(repeating: 64, count: 5))) == 3)
        #expect(suggest(runs(Array(repeating: 18, count: 5)), budget: 1) == 1)
        // A budget above the core count: a share under one core.
        #expect(suggest(runs(Array(repeating: 1, count: 5)), budget: 64) == 4)
        #expect(suggest(runs(Array(repeating: 1, count: 5)), cores: 0) == nil)
        #expect(suggest(runs(Array(repeating: 1, count: 5)), budget: 0) == nil)
    }

    @Test func outliersDoNotMoveTheMedian() {
        #expect(suggest(runs([2, 2, 2, 60, 60])) == 1)
        #expect(suggest(runs([13, 13, 13, 0, 0])) == 2)
        // Even count: mean of the middle two (6 and 12 -> 9 cores = 1.5 -> 2).
        #expect(suggest(runs([0, 6, 12, 60, 0, 60])) == 2)
    }

    @Test func onlyTheNewestWindowCounts() {
        let old = (0..<20).map { record(18, seq: UInt64($0)) }
        let recent = (20..<(20 + WeightSuggestion.window)).map { record(1, seq: UInt64($0)) }
        #expect(suggest(old + recent) == 1)
        #expect(suggest(recent + old) == 3)
    }

    @Test func otherKeysAndUnusableRunsAreIgnored() {
        let unusable = [
            record(18, label: "build"), record(18, project: "other"), record(18, pool: "vm"),
            record(18, run: WeightSuggestion.minRunSeconds - 1), record(18, exit: 124), record(18, exit: 130), record(18, cpu: false),
        ]
        let counted = Array(repeating: record(1), count: 4)
        #expect(suggest(counted + Array(repeating: unusable, count: 5).flatMap(\.self)) == nil)
        // A failing (exit 1) run still used its CPU.
        #expect(suggest(counted + [record(1, exit: 1)]) == 1)
    }

    /// `XCSLOT_JOBS` scales with the share at admission, so only a run admitted into an empty pool measured its demand
    /// (else a weight-1 run beside others gets fewer jobs, measures less and stays 1).
    @Test func onlyRunsAdmittedAloneCount() {
        var beside = record(18)
        beside.usedAtAdmission = 2
        var older = record(18)
        older.usedAtAdmission = nil
        #expect(suggest(Array(repeating: beside, count: 10)) == nil)
        #expect(suggest(Array(repeating: older, count: 5)) == 3, "older writers' records without the field count")
    }

    @Test func aRecordWithoutAdmissionIsNoSample() {
        var unadmitted = record(18)
        unadmitted.admittedAt = nil
        #expect(suggest(Array(repeating: unadmitted, count: 10)) == nil)
    }

    @Test func suggestionsCoverEveryKeyOnce() {
        let records = runs(Array(repeating: 12, count: 5)) + (0..<5).map { record(1, seq: UInt64($0), label: "build") } + [record(1, label: "rare")]
        let all = WeightSuggestion.suggestions(records, cores: 18, budget: { _ in 3 })
        #expect(all == [key: 2, WeightSuggestion.Key(pool: "xcode", project: "percolator", label: "build"): 1])
    }
}
