import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct TaskPresentationTests {
    static let now = Date(timeIntervalSince1970: 1_000)

    static func task(
        kind: AgentTask.Kind = .command, status: AgentTask.Status = .running, start: TimeInterval = 940, end: TimeInterval? = nil
    ) -> AgentTask {
        AgentTask(
            id: "t", runID: "r", kind: kind, title: "Run the build", status: status, startedAt: Date(timeIntervalSince1970: start),
            endedAt: end.map { Date(timeIntervalSince1970: $0) }
        )
    }

    @Test func aRunningCommandShowsItsTitleStatusAndLiveDuration() {
        let row = TaskRowPresentation(task: Self.task(), now: Self.now)
        #expect(row.symbol == "terminal" && row.title == "Run the build" && row.status == "Running" && row.duration == "1m 00s")
        #expect(row.detail == nil && row.usage == nil)
    }

    @Test func aSubagentShowsItsTypeLastToolAndUsage() {
        var task = Self.task(kind: .subagent)
        task.subagentType = "code-reviewer"
        task.lastTool = "Read"
        task.usage = .init(tokens: 21_354, toolUses: 2)
        let row = TaskRowPresentation(task: task, now: Self.now)
        #expect(row.symbol == "diamond")
        #expect(row.detail == "code-reviewer · Read")
        #expect(row.usage == "21.4k tokens · 2 tools")
        task.subagentType = nil
        #expect(TaskRowPresentation(task: task, now: Self.now).detail == "Read")
        task.lastTool = nil
        task.usage = .init(tokens: 999, toolUses: 1)
        let bare = TaskRowPresentation(task: task, now: Self.now)
        #expect(bare.detail == nil && bare.usage == "999 tokens · 1 tool")
    }

    @Test func finishedTasksNameTheirEndAndKeepTheirDuration() {
        let done = TaskRowPresentation(task: Self.task(status: .completed, end: 950), now: Self.now)
        #expect(done.status == "Completed" && done.duration == "10s")
        #expect(TaskRowPresentation(task: Self.task(status: .stopped, end: 945), now: Self.now).status == "Stopped")
        var failed = Self.task(status: .failed, end: 990)
        #expect(TaskRowPresentation(task: failed, now: Self.now).status == "Failed")
        failed.rawStatus = "exploded"
        #expect(TaskRowPresentation(task: failed, now: Self.now).status == "Failed (exploded)")
    }

    @Test func partialUsageAndAnEmptyUsageValue() {
        var task = Self.task(kind: .subagent)
        task.usage = .init(tokens: nil, toolUses: 3)
        #expect(TaskRowPresentation(task: task, now: Self.now).usage == "3 tools")
        task.usage = .init(tokens: 1_000, toolUses: nil)
        #expect(TaskRowPresentation(task: task, now: Self.now).usage == "1.0k tokens")
        task.usage = .init(durationMs: 5)
        #expect(TaskRowPresentation(task: task, now: Self.now).usage == nil)
    }

    @Test func aCommandIgnoresSubagentFieldsAndHostileTitlesPassThroughUntouched() {
        var task = Self.task()
        task.subagentType = "x"
        task.lastTool = "y"
        task.title = "rm -rf \"$HOME\" \u{202E}%@ \(String(repeating: "a", count: 600))"
        let row = TaskRowPresentation(task: task, now: Self.now)
        #expect(row.detail == nil)
        #expect(row.title == task.title)
    }

    @Test func aClockBehindTheStartNeverShowsANegativeDuration() {
        #expect(TaskRowPresentation(task: Self.task(start: 2_000), now: Self.now).duration == "0s")
    }

    @Test func retryShowsForAnyErrorOnceTheTaskEnded() {
        #expect(TaskOutputPresentation.showsRetry(error: "boom", isRunning: false))
        #expect(!TaskOutputPresentation.showsRetry(error: "boom", isRunning: true))
        #expect(!TaskOutputPresentation.showsRetry(error: nil, isRunning: false))
    }

    static func output(_ text: String = "", loaded: Bool = true, error: String? = nil) -> TasksModel.Output {
        var output = TasksModel.Output()
        output.text = text
        output.isLoaded = loaded
        output.error = error
        return output
    }

    static func result(_ content: String) -> ToolResult { ToolResult(toolUseID: "toolu_1", content: content, isError: false, truncated: false) }

    @Test func theOutputFileWinsOverTheTranscriptResult() {
        let body = TaskOutputPresentation.body(isRunning: false, output: Self.output("built\n"), result: Self.result("other"))
        #expect(body == .output("built\n"))
        #expect(TaskOutputPresentation.body(isRunning: true, output: Self.output("tick"), result: nil) == .output("tick"))
    }

    @Test func aFinishedCommandWithoutFileOutputShowsItsToolResult() {
        // A foreground Bash call: the daemon knows no output file and answers empty text (#1108).
        let body = TaskOutputPresentation.body(isRunning: false, output: Self.output(), result: Self.result("total 8\nREADME.md\n"))
        #expect(body == .result("total 8\nREADME.md\n"))
        // A background task whose /tmp file is gone after a reboot falls back the same way; so does a failed read.
        #expect(TaskOutputPresentation.body(isRunning: false, output: Self.output(error: "gone"), result: Self.result("x")) == .result("x"))
    }

    @Test func nothingToShowSaysSoInsteadOfABlankPane() {
        #expect(TaskOutputPresentation.body(isRunning: false, output: Self.output(), result: nil) == .empty)
        #expect(TaskOutputPresentation.body(isRunning: false, output: Self.output(), result: Self.result(" \n")) == .empty)
        #expect(TaskOutputPresentation.body(isRunning: false, output: Self.output(error: "boom"), result: nil) == .empty)
    }

    @Test func aRunningCommandWithNothingWrittenYetWaits() {
        // Running foreground call: no file, no result yet. A running background call's result only says it went to the background.
        #expect(TaskOutputPresentation.body(isRunning: true, output: Self.output(), result: nil) == .waiting)
        #expect(TaskOutputPresentation.body(isRunning: true, output: Self.output(), result: Self.result("Command running in background")) == .waiting)
    }

    @Test func theFirstAnswerIsAwaitedBeforeFallingBack() {
        // The file wins, so the transcript's result isn't flashed before the daemon's first answer.
        #expect(TaskOutputPresentation.body(isRunning: false, output: Self.output(loaded: false), result: Self.result("x")) == .loading)
        #expect(TaskOutputPresentation.body(isRunning: true, output: Self.output(loaded: false), result: nil) == .loading)
    }
}
