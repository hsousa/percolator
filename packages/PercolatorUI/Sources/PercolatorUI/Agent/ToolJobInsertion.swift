import Foundation

/// Puts the session's build/test job on the call the daemon matched it to (#1101), else on the newest running command call
/// (#1100) while a turn runs (`ToolJobRules.target`); a job outside every agent (#1110) on none.
/// Keeps the output's change hint true (#628): only the call's row (and the one it left) changes. One per surface, after
/// `DecisionMarkInsertion`.
@MainActor
final class ToolJobInsertion {
    private var baseGeneration = 0
    private var outputGeneration = 0
    /// The row the last output put the job on.
    private var placed: Int?
    private var lastJob: ToolJob?
    private var output = TranscriptRows()

    /// The reference.
    static func rows(_ rows: [TranscriptRow], job: ToolJob?, isTurnActive: Bool) -> [TranscriptRow] {
        guard let job, let target = target(in: rows, job: job, isTurnActive: isTurnActive) else { return rows }
        var out = rows
        out[target.index] = ToolJobRules.apply(job, toolID: target.toolID, to: rows[target.index])
        return out
    }

    func rows(_ base: TranscriptRows, job: ToolJob?, isTurnActive: Bool) -> TranscriptRows {
        defer { baseGeneration = base.generation }
        let target = job.flatMap { Self.target(in: base, job: $0, isTurnActive: isTurnActive) }
        if base.generation == baseGeneration, outputGeneration != 0, job == lastJob, target?.index == placed { return output }
        guard let job, let target else {
            if placed == nil || outputGeneration == 0 {
                // Nothing placed before or now: the base as is, its hint already about what was handed out.
                (outputGeneration, output, placed, lastJob) = (base.generation, base, nil, job)
                return base
            }
            var rows = base
            rows.changes = hint(base, touching: [])
            rows.generation = IncrementalTranscript.nextGeneration()
            (outputGeneration, output, placed, lastJob) = (rows.generation, rows, nil, job)
            return rows
        }
        var rows = base
        rows[target.index] = ToolJobRules.apply(job, toolID: target.toolID, to: base[target.index])
        rows.changes = hint(base, touching: [target.index])
        rows.generation = IncrementalTranscript.nextGeneration()
        (outputGeneration, output, placed, lastJob) = (rows.generation, rows, target.index, job)
        return rows
    }

    /// A matched job is placed in any turn (a backgrounded call outlives it); the fallback only while one runs; a job
    /// outside every agent (#1110, a terminal's) nowhere.
    private static func target(in rows: some RandomAccessCollection<TranscriptRow>, job: ToolJob, isTurnActive: Bool)
        -> (index: Int, toolID: String)? {
        guard !job.outsideAgents, isTurnActive || job.toolUseID != nil else { return nil }
        return ToolJobRules.target(in: rows, toolUseID: job.toolUseID)
    }

    /// The base's hint as one about the new output against the last: the rows this output and the last one put a job
    /// on changed too. nil when the base's isn't about the base wrapped last.
    private func hint(_ base: TranscriptRows, touching new: IndexSet) -> TranscriptRowChanges? {
        guard outputGeneration != 0 else { return nil }
        var touched = new
        if let placed { touched.insert(placed) }
        if base.generation == baseGeneration {
            return TranscriptRowChanges(previous: outputGeneration, stablePrefix: base.count,
                                        changed: touched.filteredIndexSet { $0 < base.count })
        }
        guard let changes = base.changes, changes.previous == baseGeneration else { return nil }
        let stable = changes.stablePrefix
        return TranscriptRowChanges(previous: outputGeneration, stablePrefix: stable,
                                    changed: changes.changed.union(touched).filteredIndexSet { $0 < stable })
    }
}
