import Foundation

/// What the daemon sends an agent whose turn a restart cut short (#494), naming what was lost; each provider wraps it
/// (`AgentProvider.continuationPrompt`). Pure.
enum TurnContinuation {
    /// The notice the continuation's prompt row shows, live and rebuilt.
    static let noticeText = "Continuing a turn the daemon's restart cut short"
    /// First thing inside the element: how a rebuilt transcript tells a continuation from other injected context.
    static let marker = "[percolator-continuation]"
    /// Background tasks named at most; longer titles are cut.
    static let maxTasks = 8
    static let maxTaskTitleLength = 120

    static func body(pendingRequest: Bool, killedTasks: [String]) -> String {
        var lines = [
            "\(marker) Your previous turn was cut short because Percolator's daemon restarted.",
            "- The tool call that was running when it stopped may have been cut off partway: check what it did before running it again, especially if it isn't safe to repeat.",
        ]
        if pendingRequest {
            lines.append("- A permission request or question was waiting for an answer and was dropped: ask again if you still need it.")
        }
        let titles = killedTasks.prefix(maxTasks).map(Self.title)
        if !titles.isEmpty {
            var named = titles.joined(separator: "; ")
            if killedTasks.count > maxTasks { named += "; and \(killedTasks.count - maxTasks) more" }
            lines.append("- These background tasks were stopped: \(named). Start one again only if you still need it.")
        }
        lines.append("Continue the task from where you left off.")
        return lines.joined(separator: "\n")
    }

    /// Whether `injected` (a provider's unwrapped history text) is a continuation's.
    static func isContinuation(_ injected: String) -> Bool {
        injected.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix(marker)
    }

    /// One line, no markup that could end the element early, cut to `maxTaskTitleLength`.
    private static func title(_ raw: String) -> String {
        let flat = raw.components(separatedBy: .newlines).joined(separator: " ")
            .replacingOccurrences(of: "<", with: "‹").replacingOccurrences(of: ">", with: "›")
            .trimmingCharacters(in: .whitespaces)
        return flat.count > maxTaskTitleLength ? String(flat.prefix(maxTaskTitleLength - 1)) + "…" : flat
    }
}
