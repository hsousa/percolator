import Foundation
import PercolatorProtocol

extension DaemonStore {
    /// `disk.lowSpace` (#803, #806): the low-space monitor reclaimed on a volume or it stays low, once per episode.
    /// One-shot, never part of the mirror (`EventFanOut`, newest 8 buffered); the current state is `lowSpaceVolumes`.
    /// Any number of consumers.
    public func lowSpaceReports() -> AsyncStream<DiskLowSpace> { lowSpaceReportFanOut.stream() }

    /// Test seam: live `lowSpaceReports()` streams.
    var lowSpaceReportStreamCount: Int { lowSpaceReportFanOut.count }
}
