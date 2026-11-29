import Foundation
import SlotsClient

/// Starts one `xcslot follow <job> --json` stream (ADR 0030, #1059): the daemon's only way to read a timeline; it never
/// opens a file under `live/`.
protocol SlotTimelineStreaming: Sendable {
    /// `after`: a cursor from an earlier line (resume: no snapshot line). Throws when it can't be started.
    func follow(jobID: String, after: String?, environment: [String: String]) throws -> SlotWatchChild
}

/// The bundled `xcslot follow` as a child, in pull mode: a consumer that doesn't ask for a line holds xcslot back on
/// its writes (no buffering in the daemon, nothing dropped); its next delta carries everything since.
struct XcslotTimelineStream: SlotTimelineStreaming {
    let binary: URL?
    /// A snapshot can hold up to 4 reads x 4 MiB per file plus 500 lines (escaping inflates them).
    static let maxLineBytes = 64 << 20

    static func arguments(jobID: String, after: String?) -> [String] {
        ["follow", jobID, "--json", "--api", "\(SlotsAPI.current)"] + (after.map { ["--after", $0] } ?? [])
    }

    func follow(jobID: String, after: String?, environment: [String: String]) throws -> SlotWatchChild {
        guard let binary else { throw XcslotMissing() }
        let child = try XcslotChild(
            binary: binary, arguments: Self.arguments(jobID: jobID, after: after),
            environment: environment, pull: true, maxLineBytes: Self.maxLineBytes
        )
        return SlotWatchChild(lines: child.lines, stop: { child.terminate() }, ended: {
            let exit = child.exit.map { "\($0)" } ?? "running"
            let stderr = child.stderrTail
            return stderr.isEmpty ? exit : "\(exit): \(stderr)"
        })
    }
}
