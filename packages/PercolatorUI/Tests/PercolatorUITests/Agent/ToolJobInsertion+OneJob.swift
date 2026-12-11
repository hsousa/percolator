@testable import PercolatorUI

/// The single-job cases (#1100, #1101) as the tests written for them read: `jobs:` with one job or none.
extension ToolJobInsertion {
    static func rows(_ rows: [TranscriptRow], job: ToolJob?, isTurnActive: Bool) -> [TranscriptRow] {
        Self.rows(rows, jobs: job.map { [$0] } ?? [], isTurnActive: isTurnActive)
    }

    func rows(_ base: TranscriptRows, job: ToolJob?, isTurnActive: Bool) -> TranscriptRows {
        rows(base, jobs: job.map { [$0] } ?? [], isTurnActive: isTurnActive)
    }
}
