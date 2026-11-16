import Darwin
import Foundation
import Synchronization

/// How long a waiting ticket's run will take (#752), from run history: the median run of the newest
/// `WeightSuggestion.window` usable runs of its `WeightSuggestion.Key`, else of the same key with the other cold value
/// (a cold build of a label known warm is at least that long), else the median of every usable run of its pool, else nil
/// (no history: admission stays FIFO). Usable = admitted and exit 0: a kill cuts a run short and a failure (compile
/// error, not found) ends it early. No minimum sample count or run length: short runs are what it is for. Pure.
public struct RunPrediction: Sendable, Equatable {
    public static let none = RunPrediction([])

    var byKey: [WeightSuggestion.Key: TimeInterval]
    var byPool: [String: TimeInterval]

    /// From `records`, oldest first (`RunHistory.records()`).
    public init(_ records: [RunRecord]) {
        var byKey: [WeightSuggestion.Key: [TimeInterval]] = [:], byPool: [String: [TimeInterval]] = [:]
        for record in records where record.admittedAt != nil && record.exit == 0 {
            byKey[WeightSuggestion.Key(record), default: []].append(record.runSeconds)
            byPool[record.pool, default: []].append(record.runSeconds)
        }
        self.byKey = byKey.compactMapValues { Median.of($0.suffix(WeightSuggestion.window)) }
        self.byPool = byPool.compactMapValues { Median.of($0) }
    }

    public func seconds(for ticket: Ticket) -> TimeInterval? {
        var key = WeightSuggestion.Key(pool: ticket.pool, project: ticket.project, label: ticket.label, cold: ticket.cold ?? false)
        if let seconds = byKey[key] { return seconds }
        key.cold.toggle()
        return byKey[key] ?? byPool[ticket.pool]
    }
}

/// The median of `values` (the mean of the middle two for an even count); nil when empty.
enum Median {
    static func of<Values: Collection<Double>>(_ values: Values) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted(), middle = sorted.count / 2
        return sorted.count.isMultiple(of: 2) ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
    }
}

/// `RunPrediction` of a `RunHistory`, decoded again only when the file changes (inode, size or mtime: every append and
/// prune changes one). Read outside the pool `.lock`: decoding up to `RunHistory.maxRecords` lines must never hold it.
public final class RunPredictionCache: Sendable {
    struct Stamp: Equatable {
        var device: dev_t, inode: ino_t, size: off_t, seconds: Int, nanoseconds: Int
    }

    private let cached = Mutex<(path: String, stamp: Stamp, prediction: RunPrediction)?>(nil)

    public init() {}

    /// Missing or unstattable file: `.none`. A file that changes between the stat and the read is caught next call (its
    /// stamp differs from the one stored).
    public func prediction(_ history: RunHistory) -> RunPrediction {
        let path = history.file.path
        var info = stat()
        guard stat(path, &info) == 0 else {
            cached.withLock { $0 = nil }
            return .none
        }
        let stamp = Stamp(
            device: info.st_dev, inode: info.st_ino, size: info.st_size, seconds: info.st_mtimespec.tv_sec,
            nanoseconds: info.st_mtimespec.tv_nsec
        )
        if let hit = cached.withLock({ $0 }), hit.path == path, hit.stamp == stamp { return hit.prediction }
        let prediction = RunPrediction(history.records())
        cached.withLock { $0 = (path, stamp, prediction) }
        return prediction
    }
}
