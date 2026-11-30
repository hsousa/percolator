import Foundation
import PercolatorClient
import PercolatorProtocol

/// What one row of the Tasks list says about a task. Pure, so the wording is tested.
public struct TaskRowPresentation: Equatable, Sendable {
    public let symbol: String
    public let title: String
    public let detail: String?
    public let usage: String?
    public let status: String
    public let duration: String

    public init(task: AgentTask, now: Date) {
        symbol = task.kind == .subagent ? "diamond" : "terminal"
        title = task.title
        detail = task.kind == .subagent ? Self.joined([task.subagentType, task.lastTool]) : nil
        usage = Self.usage(task.usage)
        status = switch task.status {
        case .running: String(localized: "Running", bundle: #bundle)
        case .completed: String(localized: "Completed", bundle: #bundle)
        case .stopped: String(localized: "Stopped", bundle: #bundle)
        case .failed:
            task.rawStatus.map { String(localized: "Failed (\($0))", bundle: #bundle) } ?? String(localized: "Failed", bundle: #bundle)
        }
        duration = TasksModel.durationText(TasksModel.elapsed(of: task, now: now))
    }

    private static func joined(_ parts: [String?]) -> String? {
        let kept = parts.compactMap(\.self)
        return kept.isEmpty ? nil : kept.joined(separator: " · ")
    }

    private static func usage(_ usage: AgentTask.Usage?) -> String? {
        guard let usage else { return nil }
        let tokens = usage.tokens.map { count in
            count < 1000
                ? String(localized: "\(count) tokens", bundle: #bundle)
                : String(localized: "\(String(format: "%.1f", Double(count) / 1000))k tokens", bundle: #bundle)
        }
        let tools = usage.toolUses.map { count in
            count == 1 ? String(localized: "1 tool", bundle: #bundle) : String(localized: "\(count) tools", bundle: #bundle)
        }
        return joined([tokens, tools])
    }
}

/// Rules for the command detail output area. Pure, so they are tested.
public enum TaskOutputPresentation {
    /// What a command's detail shows below its error line.
    public enum Body: Equatable, Sendable {
        /// The daemon's first answer isn't in yet.
        case loading
        /// The command's output file (`task.output`).
        case output(String)
        /// The Bash call's tool result from the transcript: a foreground call has no output file, and a background one's
        /// may be gone (macOS clears `/tmp` on reboot; the task log outlives it).
        case result(String)
        /// Running, nothing written yet.
        case waiting
        /// Ended with nothing to show.
        case empty
    }

    /// File output wins; the transcript's result is the fallback only once the daemon answered (or failed to), and only for
    /// an ended command: a running background call's result just says it went to the background.
    public static func body(isRunning: Bool, output: TasksModel.Output, result: ToolResult?) -> Body {
        if !output.text.isEmpty { return .output(output.text) }
        guard output.isLoaded || output.error != nil else { return .loading }
        if isRunning { return .waiting }
        if let result, !result.content.allSatisfy(\.isWhitespace) { return .result(result.content) }
        return .empty
    }

    /// A running command polls again by itself; once it ended, a failed read waits for the person.
    public static func showsRetry(error: String?, isRunning: Bool) -> Bool {
        error != nil && !isRunning
    }
}
