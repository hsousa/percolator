import Foundation

/// Puts the session's build/test jobs on their calls (#1140: every one, not one per session): each job the daemon matched
/// to a call (#1101) on that call; of the rest, the first (`SlotStatus.ofAgentJobs` order) on the newest running command
/// call (#1100) while a turn runs (`ToolJobRules.target`), unless a matched job holds it; a job outside every agent
/// (#1110) on none. Keeps the output's change hint true (#628): only the calls' rows (and the ones they left) change. One
/// per surface, after `DecisionMarkInsertion`.
@MainActor
final class ToolJobInsertion {
    /// One job on one call: the top-level row's index and the call's id.
    struct Placement: Equatable {
        var index: Int
        var toolID: String
        var job: ToolJob
    }

    private var baseGeneration = 0
    private var outputGeneration = 0
    /// What the last output placed.
    private var placed: [Placement] = []
    private var output = TranscriptRows()

    /// The reference.
    static func rows(_ rows: [TranscriptRow], jobs: [ToolJob], isTurnActive: Bool) -> [TranscriptRow] {
        var out = rows
        for placement in placements(in: rows, jobs: jobs, isTurnActive: isTurnActive) {
            out[placement.index] = ToolJobRules.apply(placement.job, toolID: placement.toolID, to: out[placement.index])
        }
        return out
    }

    func rows(_ base: TranscriptRows, jobs: [ToolJob], isTurnActive: Bool) -> TranscriptRows {
        defer { baseGeneration = base.generation }
        let placements = Self.placements(in: base, jobs: jobs, isTurnActive: isTurnActive)
        if base.generation == baseGeneration, outputGeneration != 0, placements == placed { return output }
        guard !placements.isEmpty else {
            if placed.isEmpty || outputGeneration == 0 {
                // Nothing placed before or now: the base as is, its hint already about what was handed out.
                (outputGeneration, output, placed) = (base.generation, base, [])
                return base
            }
            var rows = base
            rows.changes = hint(base, touching: [])
            rows.generation = IncrementalTranscript.nextGeneration()
            (outputGeneration, output, placed) = (rows.generation, rows, [])
            return rows
        }
        var rows = base
        for placement in placements {
            rows[placement.index] = ToolJobRules.apply(placement.job, toolID: placement.toolID, to: rows[placement.index])
        }
        rows.changes = hint(base, touching: IndexSet(placements.map(\.index)))
        rows.generation = IncrementalTranscript.nextGeneration()
        (outputGeneration, output, placed) = (rows.generation, rows, placements)
        return rows
    }

    /// Matched jobs on their calls in any turn (a backgrounded call outlives it; a call or subagent row matched by several
    /// takes a waiting one first: a running job never hides a waiting one); then the first unmatched job on the fallback
    /// call, only while a turn runs and no matched job holds that call; jobs outside every agent (#1110, a terminal's)
    /// nowhere.
    static func placements(in rows: some RandomAccessCollection<TranscriptRow>, jobs: [ToolJob], isTurnActive: Bool)
        -> [Placement] {
        var placements: [Placement] = []
        func place(_ job: ToolJob, at target: (index: Int, toolID: String)?) {
            guard let target, !placements.contains(where: { $0.toolID == target.toolID }) else { return }
            placements.append(Placement(index: target.index, toolID: target.toolID, job: job))
        }
        let agents = jobs.filter { !$0.outsideAgents }
        let matched = agents.filter { $0.toolUseID != nil }
        for job in matched.filter(\.isWaiting) + matched.filter({ !$0.isWaiting }) {
            place(job, at: ToolJobRules.target(in: rows, toolUseID: job.toolUseID))
        }
        if isTurnActive, let unmatched = agents.first(where: { $0.toolUseID == nil }) {
            place(unmatched, at: ToolJobRules.target(in: rows))
        }
        return placements
    }

    /// The base's hint as one about the new output against the last: the rows this output and the last one put a job
    /// on changed too. nil when the base's isn't about the base wrapped last.
    private func hint(_ base: TranscriptRows, touching new: IndexSet) -> TranscriptRowChanges? {
        guard outputGeneration != 0 else { return nil }
        var touched = new
        touched.formUnion(IndexSet(placed.map(\.index)))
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
