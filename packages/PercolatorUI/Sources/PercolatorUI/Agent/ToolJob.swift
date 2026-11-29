import Foundation
import PercolatorClient

/// The session's build/test slot job as its running call shows it (#1100): the job line under the call and, while the job
/// waits, the call's own status in the waiting tint. Worded as of the rows' `now` (`SlotStatus.jobLineText`).
public struct ToolJob: Equatable, Hashable, Sendable {
    /// `SlotStatus.jobLineText`: never truncated, it wraps.
    public var line: String
    /// `SlotStatus.callStatusText`: takes the call's `Running… 6m` place while set (the job waits).
    public var status: String?
    /// Not admitted yet: the status and the line take the waiting tint.
    public var isWaiting: Bool

    public init(line: String, status: String?, isWaiting: Bool) {
        self.line = line
        self.status = status
        self.isWaiting = isWaiting
    }

    public init(_ slot: SlotStatus, now: Date) {
        self.init(line: slot.jobLineText(now: now), status: slot.callStatusText, isWaiting: slot.isWaiting)
    }
}

/// Sizes of the job line shared by the drawn tool rows (`ToolLayout`) and their SwiftUI twin (`ToolLine`).
enum ToolJobMetrics {
    /// Under the header, before the body.
    static let gap = Double(Spacing.xs)
    /// What the line starts with.
    static let arrow = "\u{21B3} "
}

enum ToolJobRules {
    /// Rows looked at from the end (the call runs in the turn in flight; older history is never rescanned per publish).
    static let window = 300

    /// The call the job rides on: the newest running command call of the turn in flight (top-level rows after the latest
    /// prompt or turn end; a group's member counts), as its row's index and the call's id. nil when none runs. First
    /// cut: the session's job goes to that call; exact job ↔ call matching is a follow-up.
    static func target(in rows: some RandomAccessCollection<TranscriptRow>) -> (index: Int, toolID: String)? {
        var index = rows.endIndex
        let floor = rows.index(rows.endIndex, offsetBy: -window, limitedBy: rows.startIndex) ?? rows.startIndex
        while index > floor {
            index = rows.index(before: index)
            let row = rows[index]
            switch row {
            case .prompt, .turn, .exit: return nil
            default: break
            }
            if let tool = row.toolRows.last(where: { $0.isRunning && $0.kind == .command }) {
                return (rows.distance(from: rows.startIndex, to: index), tool.id)
            }
        }
        return nil
    }

    /// The row with `job` on call `toolID` (a group's member too).
    static func apply(_ job: ToolJob?, toolID: String, to row: TranscriptRow) -> TranscriptRow {
        switch row {
        case .tool(let tool) where tool.id == toolID: .tool(tool.withJob(job))
        case .toolGroup(let group) where group.tools.contains(where: { $0.id == toolID }):
            .toolGroup(ToolGroup(tools: group.tools.map { $0.id == toolID ? $0.withJob(job) : $0 }))
        default: row
        }
    }

    /// What takes the call's status place, tinted: the waiting job's status, unless the call's own permission check runs.
    static func status(of tool: ToolRow) -> String? {
        tool.activity?.checkingPermission == true ? nil : tool.job?.status
    }

    /// A group's live member: the one carrying the job, else the newest running.
    static func liveMember(of group: ToolGroup) -> ToolRow? {
        group.tools.last { $0.isRunning && $0.job != nil } ?? group.runningTool
    }

    /// The line as it reads: the arrow, then the reason.
    static func text(_ job: ToolJob) -> String { ToolJobMetrics.arrow + job.line }
}
