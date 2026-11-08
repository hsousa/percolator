import Foundation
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
}
