import Foundation
import PercolatorProtocol

/// What the footer's compact queue card shows (#1378): the counts, then the first running jobs. Pure.
public struct BuildQueueFace: Equatable, Sendable {
    /// One glyph and its number; a zero count is never made.
    public struct Count: Equatable, Sendable, Identifiable {
        public enum Kind: Hashable, Sendable { case running, waiting, failed, simulators, highCPU }

        public let kind: Kind
        public let value: Int

        public var id: Kind { kind }

        /// The glyphs of the sidebar rows (`StatusGlyph`), the queue rows and the simulators.
        public var symbol: String {
            switch kind {
            case .running: "hammer"
            case .waiting: "hourglass"
            case .failed: "xmark.circle"
            case .simulators: "iphone"
            case .highCPU: "exclamationmark.triangle"
            }
        }

        var spoken: String {
            switch kind {
            case .running: String(localized: "\(value) running", bundle: #bundle)
            case .waiting: String(localized: "\(value) waiting", bundle: #bundle)
            case .failed: String(localized: "\(value) failed", bundle: #bundle)
            case .simulators:
                if value == 1 { String(localized: "1 simulator", bundle: #bundle) } else { String(localized: "\(value) simulators", bundle: #bundle) }
            case .highCPU: String(localized: "\(value) with high CPU", bundle: #bundle)
            }
        }
    }

    /// Running jobs drawn at most; the rest are counted (`moreText`).
    static let maxRows = 2

    public let counts: [Count]
    /// The first running jobs, in the daemon's order.
    public let rows: [SlotJob]
    /// `+3 running`; nil while every running job has its row.
    public let moreText: String?
    /// `2 running, 3 waiting, 2 simulators`, else `Idle`: the card's help and accessibility label.
    public let spoken: String

    public var isIdle: Bool { counts.isEmpty }

    /// `entries`: the queue's rows; a just-finished failure among them counts only while nothing is queued (#746).
    public init(snapshot: SlotSnapshot, entries: [SlotQueueEntry] = []) {
        let queue = SlotQueueSummary(snapshot: snapshot)
        let failed = queue.isEmpty ? Self.failures(in: entries) : 0
        let all: [(Count.Kind, Int)] = [
            (.running, queue.running), (.waiting, queue.waiting), (.failed, failed), (.simulators, snapshot.simulators?.count ?? 0),
            (.highCPU, SimulatorHighCPUPresentation.busy(snapshot.simulators).count),
        ]
        counts = all.filter { $0.1 > 0 }.map { Count(kind: $0.0, value: $0.1) }
        rows = Array(snapshot.jobs.lazy.filter { $0.state == .running }.prefix(Self.maxRows))
        let more = queue.running - rows.count
        moreText = more > 0 ? String(localized: "+\(more) running", bundle: #bundle) : nil
        spoken = counts.isEmpty ? String(localized: "Idle", bundle: #bundle) : counts.map(\.spoken).joined(separator: ", ")
    }

    static func failures(in entries: [SlotQueueEntry]) -> Int {
        entries.count { if case .exit(let code?) = $0.finish { code != 0 } else { false } }
    }
}
