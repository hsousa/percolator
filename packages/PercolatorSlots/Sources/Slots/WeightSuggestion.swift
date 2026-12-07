import Foundation

/// A ticket weight derived from run history (#687): how many budget shares (`cores / budget` cores each) the newest
/// `window` usable runs of one pool + project + label used, by the median of CPU-seconds per wall-second, rounded half
/// up and clamped to 1…budget. Nil below `minSamples`. Pure.
public enum WeightSuggestion {
    public static let window = 20
    public static let minSamples = 5
    /// Shorter runs (lcov exports, no-op builds) measure startup, not load.
    public static let minRunSeconds: TimeInterval = 5

    public struct Key: Hashable, Sendable {
        public var pool: String
        public var project: String
        public var label: String
        /// #751: a cold run (`BuildState`) costs several times a warm one. Unknown (nil) counts as warm.
        public var cold: Bool

        public init(pool: String, project: String, label: String, cold: Bool = false) {
            self.pool = pool
            self.project = project
            self.label = label
            self.cold = cold
        }

        public init(_ record: RunRecord) {
            self.init(pool: record.pool, project: record.project, label: record.label, cold: record.cold ?? false)
        }
    }

    /// Cores `record` kept busy on average; nil when it can't say: no CPU figure or admission time, too short, killed
    /// (124 = watchdog, ≥ 128 = signal: cut short), or admitted beside other holders (`XCSLOT_JOBS` gave it only its
    /// share, so it measured the weight it had, not its demand; nil `usedAtAdmission` = an older writer, counted).
    /// A failing run (exit 1) still counts. `suggestions` floors a run capped under every core at its own weight.
    static func coresUsed(_ record: RunRecord) -> Double? {
        guard let cpu = record.cpuSeconds, record.admittedAt != nil, (record.usedAtAdmission ?? 0) == 0,
              record.runSeconds >= minRunSeconds, record.exit != 124, record.exit < 128 else { return nil }
        return cpu / record.runSeconds
    }

    /// The suggestion for `key` from `records` (oldest first), on a machine with `cores` cores and a pool budget `budget`.
    public static func suggest(_ records: [RunRecord], for key: Key, cores: Int, budget: Int) -> Int? {
        suggestions(records.filter { Key($0) == key }, cores: cores) { _ in budget }[key]
    }

    /// Every key of `records` (oldest first) with enough samples, each with its pool's `budget`.
    public static func suggestions(_ records: [RunRecord], cores: Int, budget: (String) -> Int) -> [Key: Int] {
        var samples: [Key: [Double]] = [:]
        for record in records {
            guard var used = coresUsed(record) else { continue }
            // Held under every core (cores per build, #1299): it measured its limit, so it never lowers its weight.
            let budget = budget(record.pool)
            if let jobs = record.jobs, let ran = record.cores, jobs < ran, budget > 0 {
                used = max(used, Double(record.weight) * Double(cores) / Double(budget))
            }
            samples[Key(record), default: []].append(used)
        }
        return Dictionary(uniqueKeysWithValues: samples.compactMap { key, values in
            weight(values.suffix(window), cores: cores, budget: budget(key.pool)).map { (key, $0) }
        })
    }

    private static func weight(_ samples: ArraySlice<Double>, cores: Int, budget: Int) -> Int? {
        guard cores > 0, budget > 0, samples.count >= minSamples, let median = Median.of(samples) else { return nil }
        let shares = median / (Double(cores) / Double(budget))
        return min(budget, max(1, Int(shares.rounded(.toNearestOrAwayFromZero))))
    }
}
