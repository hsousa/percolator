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
    /// The call the daemon matched the job to (#1101, `SlotJob.toolUseID`); nil: the newest running command call.
    public var toolUseID: String?
    /// The daemon found no agent in the job's process chain (#1110, `SlotJob.outsideAgents`: a terminal's job): no call
    /// takes it, the fallback included.
    public var outsideAgents: Bool

    public init(line: String, status: String?, isWaiting: Bool, toolUseID: String? = nil, outsideAgents: Bool = false) {
        self.line = line
        self.status = status
        self.isWaiting = isWaiting
        self.toolUseID = toolUseID
        self.outsideAgents = outsideAgents
    }

    public init(_ slot: SlotStatus, now: Date) {
        self.init(
            line: slot.jobLineText(now: now), status: slot.callStatusText, isWaiting: slot.isWaiting, toolUseID: slot.job.toolUseID,
            outsideAgents: slot.job.outsideAgents == true
        )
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

    /// The call the job rides on, as its top-level row's index and the call's id. A job matched to its call (#1101,
    /// `ToolJob.toolUseID`) goes on that call wherever it sits in the window (a group's member, running or not, any turn;
    /// a subagent's nested call: on the subagent's row, outside its fold); nil when the window doesn't hold it (another agent's call, an older one): never the
    /// fallback's. Without a match: the newest running command call of the turn in flight (#1100).
    static func target(in rows: some RandomAccessCollection<TranscriptRow>, toolUseID: String?) -> (index: Int, toolID: String)? {
        guard let toolUseID else { return target(in: rows) }
        var index = rows.endIndex
        let floor = rows.index(rows.endIndex, offsetBy: -window, limitedBy: rows.startIndex) ?? rows.startIndex
        while index > floor {
            index = rows.index(before: index)
            // A subagent's nested call: its subagent row carries the line, shown with the fold closed.
            if let tool = rows[index].toolRows.first(where: { holds(toolUseID, $0) }) {
                return (rows.distance(from: rows.startIndex, to: index), tool.id)
            }
        }
        return nil
    }

    /// `tool` is the call `id` or holds it among its subagent's rows.
    private static func holds(_ id: String, _ tool: ToolRow) -> Bool {
        tool.id == id || tool.children.contains { $0.toolRows.contains { holds(id, $0) } }
    }

    /// The fallback when the daemon matched none (#1100): the newest running command call of the turn in flight (top-level
    /// rows after the latest prompt or turn end; a group's member counts). nil when none runs.
    static func target(in rows: some RandomAccessCollection<TranscriptRow>) -> (index: Int, toolID: String)? {
        var index = rows.endIndex
        let floor = rows.index(rows.endIndex, offsetBy: -window, limitedBy: rows.startIndex) ?? rows.startIndex
        while index > floor {
            index = rows.index(before: index)
            let row = rows[index]
            switch row {
            case .prompt where row.startsTurn: return nil
            case .turn, .exit: return nil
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
            .toolGroup(group.mappingTools { $0.id == toolID ? $0.withJob(job) : $0 })
        default: row
        }
    }

    /// What takes the call's status place, tinted: the waiting job's status, unless the call's own permission check runs.
    static func status(of tool: ToolRow) -> String? {
        tool.activity?.checkingPermission == true ? nil : tool.job?.status
    }

    /// A group's live member: the running one whose job waits (#1140: a running job never hides a waiting one), else the
    /// running one carrying a job, else the newest running, else (#1101) an ended one the daemon matched a job to.
    static func liveMember(of group: ToolGroup) -> ToolRow? {
        group.tools.last { $0.isRunning && $0.job?.isWaiting == true } ?? group.tools.last { $0.job != nil && $0.isRunning }
            ?? group.runningTool ?? group.tools.last { $0.job != nil }
    }

    /// The line as it reads: the arrow, then the reason.
    static func text(_ job: ToolJob) -> String { ToolJobMetrics.arrow + job.line }
}
