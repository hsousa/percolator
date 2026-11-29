import Foundation
import PercolatorProtocol

/// Pure readers of Claude's live activity lines: tool progress, permission checks, usage windows.
extension ClaudeAdapter {
    /// A `tool_progress` line (#586) as the running tool's elapsed time. A heartbeat's own `tool_use_id` is synthetic
    /// (`<tool>-heartbeat-<n>`): the running tool is `parent_tool_use_id`, else a non-heartbeat id. Nil (dropped, never a
    /// row) without a tool or a usable elapsed time.
    static func toolProgress(_ json: JSONValue) -> ToolActivity? {
        let own = json["tool_use_id"]?.stringValue.flatMap { $0.contains("-heartbeat-") ? nil : $0 }
        guard let tool = json["parent_tool_use_id"]?.stringValue ?? own, !tool.isEmpty,
              let seconds = json["elapsed_time_seconds"]?.doubleValue, seconds.isFinite, seconds >= 0 else { return nil }
        return ToolActivity(toolUseID: tool, elapsedSeconds: Int(min(seconds, Double(maxElapsedSeconds))))
    }

    /// A `system`/`permission_check_status` line (#586): auto mode checking whether a tool call may run (`checking`) or
    /// done checking (`done`). Nil (dropped) without a tool or for another status.
    static func permissionCheck(_ json: JSONValue) -> ToolActivity? {
        guard let tool = json["tool_use_id"]?.stringValue, !tool.isEmpty else { return nil }
        switch json["status"]?.stringValue {
        case "checking": return ToolActivity(toolUseID: tool, checkingPermission: true)
        case "done": return ToolActivity(toolUseID: tool, checkingPermission: false)
        default: return nil
        }
    }

    /// Claude's fixed window lengths, in minutes (`UsageWindow.durationMinutes`).
    static let fiveHourMinutes = 300
    static let sevenDayMinutes = 10_080

    /// A subscription window of `minutes`, utilization clamped to 0...1; nil without a numeric utilization.
    static func usageWindow(_ window: JSONValue?, minutes: Int) -> UsageWindow? {
        guard let utilization = window?["utilization"]?.doubleValue else { return nil }
        return UsageWindow(
            utilization: min(max(utilization, 0), 1),
            resetsAt: window?["resetsAt"]?.doubleValue.map { Date(timeIntervalSince1970: $0) },
            durationMinutes: minutes
        )
    }
}
