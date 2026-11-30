import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct TaskBookTests {
    static let agent = AgentID(host: HostID(rawValue: "t"), local: "a1")
    static let t0 = Date(timeIntervalSince1970: 1_792_000_000)

    func started(
        _ id: String = "b1", run: String? = "r1", type: String = "local_bash", title: String = "Sleep", tool: String = "toolu_1"
    ) -> TaskSignal {
        TaskSignal(kind: .started, taskID: id, runID: run, toolUseID: tool, title: title, taskType: type, isBackgrounded: type == "local_bash")
    }

    func ended(_ status: String, id: String = "b1", run: String? = "r1", kind: TaskSignal.Kind = .updated, endedAt: Date? = nil) -> TaskSignal {
        TaskSignal(kind: kind, taskID: id, runID: run, status: status, endedAt: endedAt)
    }

    func later(_ seconds: TimeInterval) -> Date { Self.t0.addingTimeInterval(seconds) }

    @Test func theRecordingFoldsIntoFourTasks() throws {
        let book = TaskBook(agent: Self.agent, log: nil, now: Self.t0)
        var clock = Self.t0
        for output in try ClaudeFixtures.decode("background-tasks") {
            clock = clock.addingTimeInterval(1)
            switch output {
            case .task(let signal): _ = book.apply(signal, at: clock)
            case .liveTasks(let live): _ = book.reconcile(live: live, at: clock)
            default: break
            }
        }
        let tasks = book.tasks
        #expect(tasks.map(\.id) == ["a7d717aa447d6a18b", "by3trpjd1", "bdntr7z3a", "b0wtu1uem"])
        #expect(tasks.map(\.status) == [.completed, .completed, .stopped, .completed])
        #expect(tasks.map(\.kind) == [.subagent, .command, .command, .command])
        let subagent = tasks[0]
        #expect(subagent.title == "List current directory files")
        #expect(subagent.subagentType == "general-purpose")
        #expect(subagent.toolUseID == "toolu_01CfrREK9kTRjnfwg27Rs7Kq")
        #expect(subagent.usage == AgentTask.Usage(tokens: 21341, toolUses: 2, durationMs: 5443))
        #expect(subagent.lastTool == "SubagentHandback")
        #expect(subagent.endedAt == Date(timeIntervalSince1970: 1_792_937_553))
        #expect(subagent.summary?.hasPrefix("This agent's report") == true)
        #expect(tasks[2].endedAt == Date(timeIntervalSince1970: 1_792_937_558))
        #expect(book.entry(taskID: "by3trpjd1")?.outputFile?.hasSuffix("/tasks/by3trpjd1.output") == true)
        #expect(book.entry(taskID: "bdntr7z3a")?.outputFile?.hasSuffix("/tasks/bdntr7z3a.output") == true)
        #expect(book.entry(taskID: "bdntr7z3a")?.isBackground == true)
        #expect(book.entry(taskID: "a7d717aa447d6a18b")?.isBackground == false)
        // A foreground command's notification carries no output file.
        #expect(book.entry(taskID: "b0wtu1uem")?.isBackground == false)
    }

    /// #1108: a foreground Bash task has no output file, so `task.output` is empty; its output is the Bash call's tool result,
    /// which the client finds in the conversation by the task's `toolUseID`.
    @Test func aForegroundCommandsOutputIsItsToolResultInTheConversation() throws {
        let book = TaskBook(agent: Self.agent, log: nil, now: Self.t0)
        var conversation = Conversation()
        for output in try ClaudeFixtures.decode("background-tasks") {
            switch output {
            case .task(let signal): _ = book.apply(signal, at: Self.t0)
            case .event(let event): conversation.apply(event)
            default: break
            }
        }
        let entry = try #require(book.entry(taskID: "b0wtu1uem"))
        #expect(entry.task.kind == .command && !entry.isBackground && entry.outputFile == nil)
        let read = TaskOutputReader.read(path: entry.outputFile, taskID: entry.task.id, offset: nil, running: false)
        #expect(read.text.isEmpty)
        let toolUseID = try #require(entry.task.toolUseID)
        #expect(conversation.toolResults[toolUseID]?.content == "(Bash completed with no output)")
        // A background task's result is in the conversation too, for when its output file is gone.
        let background = try #require(book.entry(taskID: "by3trpjd1")?.task.toolUseID)
        #expect(conversation.toolResults[background]?.content.isEmpty == false)
    }

    @Test func anEmptyOutputFileNeverReplacesAKnownPath() {
        let book = TaskBook(agent: Self.agent, log: nil, now: Self.t0)
        _ = book.apply(started(), at: Self.t0)
        _ = book.apply(TaskSignal(kind: .output, taskID: "b1", runID: "r1", outputFile: "/tmp/x/tasks/b1.output"), at: later(1))
        _ = book.apply(TaskSignal(kind: .notification, taskID: "b1", runID: "r1", status: "completed", outputFile: ""), at: later(2))
        #expect(book.entry(taskID: "b1")?.outputFile == "/tmp/x/tasks/b1.output")
        #expect(book.tasks[0].status == .completed)
    }

    @Test func aStartIsRoundedToWholeSecondsAndReportsTheChange() {
        let book = TaskBook(agent: Self.agent, log: nil, now: Self.t0)
        let changed = book.apply(started(), at: Self.t0.addingTimeInterval(0.9))
        #expect(changed.map(\.startedAt) == [Self.t0])
        #expect(changed.first?.status == .running)
        // The same signal again changes nothing.
        #expect(book.apply(started(), at: later(5)).isEmpty)
    }

    @Test func missingFieldsKeepTheEarlierValues() {
        let book = TaskBook(agent: Self.agent, log: nil, now: Self.t0)
        _ = book.apply(started(type: "local_agent", title: "Review"), at: Self.t0)
        _ = book.apply(TaskSignal(kind: .progress, taskID: "b1", runID: "r1", tokens: 10, toolUses: 1, lastTool: "Read"), at: later(1))
        _ = book.apply(TaskSignal(kind: .progress, taskID: "b1", runID: "r1", toolUses: 2), at: later(2))
        let task = book.tasks[0]
        #expect(task.title == "Review")
        #expect(task.usage == AgentTask.Usage(tokens: 10, toolUses: 2, durationMs: nil))
        #expect(task.lastTool == "Read")
        // A progress line never renames the task (its description is an activity line).
        _ = book.apply(TaskSignal(kind: .progress, taskID: "b1", runID: "r1", title: "Running ls"), at: later(3))
        #expect(book.tasks[0].title == "Review")
    }

    @Test func statusesMapAndAnUnknownOneIsFailedWithTheRawWord() {
        let cases: [(String, AgentTask.Status, String?)] = [
            ("completed", .completed, nil), ("killed", .stopped, nil), ("stopped", .stopped, nil), ("error", .failed, nil),
            ("exploded", .failed, "exploded"),
        ]
        for (index, (raw, status, word)) in cases.enumerated() {
            let book = TaskBook(agent: Self.agent, log: nil, now: Self.t0)
            _ = book.apply(started("t\(index)"), at: Self.t0)
            _ = book.apply(ended(raw, id: "t\(index)"), at: later(1))
            #expect(book.tasks[0].status == status)
            #expect(book.tasks[0].rawStatus == word)
            #expect(book.tasks[0].endedAt == later(1))
        }
    }

    @Test func aFinishedTaskIsNeverRevivedByALateRunningPatch() {
        let book = TaskBook(agent: Self.agent, log: nil, now: Self.t0)
        _ = book.apply(started(), at: Self.t0)
        _ = book.apply(ended("completed", endedAt: later(3)), at: later(3))
        #expect(book.apply(ended("running"), at: later(4)).isEmpty)
        // A second terminal word (the notification after the update) changes nothing either.
        #expect(book.apply(ended("stopped", kind: .notification), at: later(5)).isEmpty)
        #expect(book.tasks[0].status == .completed)
        #expect(book.tasks[0].endedAt == later(3))
    }

    @Test func reconcileStopsABackgroundTaskMissingFromTheListButNeverAForegroundSubagent() {
        let book = TaskBook(agent: Self.agent, log: nil, now: Self.t0)
        _ = book.apply(started("cmd"), at: Self.t0)
        _ = book.apply(started("sub", type: "local_agent"), at: Self.t0)
        _ = book.apply(started("other"), at: Self.t0)
        let changed = book.reconcile(live: [LiveTask(taskID: "other", runID: nil)], at: later(10))
        #expect(changed.map(\.id) == ["cmd"])
        #expect(book.tasks.map(\.status) == [.stopped, .running, .running])
        #expect(book.tasks[0].endedAt == later(10))
        // A list that names the task keeps it; a list for another run of the id does not.
        _ = book.apply(started("again", run: "r1"), at: later(11))
        let other = LiveTask(taskID: "other", runID: nil)
        #expect(book.reconcile(live: [LiveTask(taskID: "again", runID: "r1"), other], at: later(12)).isEmpty)
        #expect(book.reconcile(live: [LiveTask(taskID: "again", runID: "r2"), other], at: later(13)).map(\.id) == ["again"])
    }

    /// #616: a foreground Bash call past its timeout moves to the background (recorded: `task_started` with
    /// `is_backgrounded:false`, then the live list naming it, `task_updated` patch `is_backgrounded:true`, the tool result's
    /// `backgroundTaskId`). It outlives the turn's end and ends with its own event, not `stopped` by the turn.
    @Test func aCommandMovedToTheBackgroundOnItsTimeoutOutlivesTheTurn() throws {
        let book = TaskBook(agent: Self.agent, log: nil, now: Self.t0)
        var clock = Self.t0
        var runningAtFirstResult: Bool?
        for output in try ClaudeFixtures.decode("background-timeout") {
            clock = clock.addingTimeInterval(1)
            switch output {
            case .task(let signal): _ = book.apply(signal, at: clock)
            case .liveTasks(let live): _ = book.reconcile(live: live, at: clock)
            case .event(.turnCompleted):
                _ = book.endTurn(at: clock)
                if runningAtFirstResult == nil { runningAtFirstResult = book.hasRunning }
            default: break
            }
        }
        #expect(runningAtFirstResult == true)
        #expect(book.tasks.map(\.status) == [.completed])
        let entry = try #require(book.entry(taskID: book.tasks[0].id))
        #expect(entry.isBackground)
        #expect(entry.outputFile?.hasSuffix("/tasks/\(book.tasks[0].id).output") == true)
    }

    @Test func aLaterSignalSayingTheTaskIsBackgroundedMakesItABackgroundOne() {
        let book = TaskBook(agent: Self.agent, log: nil, now: Self.t0)
        _ = book.apply(TaskSignal(kind: .started, taskID: "b1", runID: "r1", taskType: "local_bash", isBackgrounded: false), at: Self.t0)
        #expect(book.entry(taskID: "b1")?.isBackground == false)
        _ = book.apply(TaskSignal(kind: .updated, taskID: "b1", runID: "r1", isBackgrounded: true), at: later(1))
        #expect(book.entry(taskID: "b1")?.isBackground == true)
        #expect(book.endTurn(at: later(2)).isEmpty)
        #expect(book.tasks[0].status == .running)
    }

    @Test func aLiveListNamingARunningForegroundTaskMakesItABackgroundOne() {
        let book = TaskBook(agent: Self.agent, log: nil, now: Self.t0)
        _ = book.apply(TaskSignal(kind: .started, taskID: "b1", runID: "r1", taskType: "local_bash", isBackgrounded: false), at: Self.t0)
        _ = book.apply(TaskSignal(kind: .started, taskID: "s1", runID: "r2", taskType: "local_agent", isBackgrounded: false), at: Self.t0)
        #expect(book.reconcile(live: [LiveTask(taskID: "b1", runID: "r1")], at: later(1)).isEmpty)
        #expect(book.entry(taskID: "b1")?.isBackground == true)
        // The unlisted foreground subagent stays a foreground one, and the turn's end stops it alone.
        #expect(book.entry(taskID: "s1")?.isBackground == false)
        #expect(book.endTurn(at: later(2)).map(\.id) == ["s1"])
        // A list for another run of the id doesn't touch it.
        _ = book.apply(TaskSignal(kind: .started, taskID: "c1", runID: "r3", taskType: "local_bash", isBackgrounded: false), at: later(3))
        _ = book.reconcile(live: [LiveTask(taskID: "b1", runID: "r1"), LiveTask(taskID: "c1", runID: "other")], at: later(4))
        #expect(book.entry(taskID: "c1")?.isBackground == false)
    }

    @Test func aBackgroundCommandsOutputPathMakesItABackgroundOneAlsoWhenItCameFirst() {
        let book = TaskBook(agent: Self.agent, log: nil, now: Self.t0)
        _ = book.apply(TaskSignal(kind: .started, taskID: "b1", runID: "r1", taskType: "local_bash", isBackgrounded: false), at: Self.t0)
        _ = book.apply(TaskSignal(kind: .output, taskID: "b1", isBackgrounded: true, outputFile: "/tmp/x/tasks/b1.output"), at: later(1))
        #expect(book.entry(taskID: "b1")?.isBackground == true)
        // The path before the task's start: the start's `is_backgrounded:false` doesn't undo what the result said.
        _ = book.apply(TaskSignal(kind: .output, taskID: "b2", isBackgrounded: true, outputFile: "/tmp/x/tasks/b2.output"), at: later(2))
        _ = book.apply(TaskSignal(kind: .started, taskID: "b2", runID: "r2", taskType: "local_bash", isBackgrounded: false), at: later(3))
        #expect(book.entry(taskID: "b2")?.isBackground == true)
        #expect(book.entry(taskID: "b2")?.outputFile == "/tmp/x/tasks/b2.output")
    }

    @Test func aTasksOwnTerminalEventOverridesAListBasedStop() {
        let book = TaskBook(agent: Self.agent, log: nil, now: Self.t0)
        _ = book.apply(started(), at: Self.t0)
        _ = book.reconcile(live: [], at: later(5))
        #expect(book.tasks[0].status == .stopped)
        _ = book.apply(ended("completed", endedAt: later(4)), at: later(6))
        #expect(book.tasks[0].status == .completed)
        #expect(book.tasks[0].endedAt == later(4))
    }

    @Test func aReusedTaskIDInAnotherRunIsANewTask() {
        let book = TaskBook(agent: Self.agent, log: nil, now: Self.t0)
        _ = book.apply(started(run: "r1"), at: Self.t0)
        _ = book.apply(ended("completed", run: "r1"), at: later(1))
        _ = book.apply(started(run: "r2"), at: later(2))
        #expect(book.tasks.map(\.key) == ["b1#r1", "b1#r2"])
        #expect(book.tasks.map(\.status) == [.completed, .running])
        #expect(book.entry(taskID: "b1")?.task.runID == "r2")
        // An event without a run id lands on the newest run.
        _ = book.apply(TaskSignal(kind: .updated, taskID: "b1", status: "completed"), at: later(3))
        #expect(book.tasks.map(\.status) == [.completed, .completed])
    }

    @Test func aSignalForAnUnseenTaskCreatesItFromWhatItCarries() {
        let book = TaskBook(agent: Self.agent, log: nil, now: Self.t0)
        _ = book.apply(TaskSignal(kind: .notification, taskID: "x", runID: "r", status: "completed", summary: "All done"), at: Self.t0)
        #expect(book.tasks.map(\.title) == ["All done"])
        #expect(book.tasks.map(\.status) == [.completed])
        _ = book.apply(TaskSignal(kind: .progress, taskID: "y"), at: Self.t0)
        #expect(book.tasks.last?.title == "Background task")
        #expect(book.tasks.last?.kind == .command)
    }

    /// #616: a foreground Bash that runs past its timeout is moved to the background; only its tool result says so.
    @Test func aForegroundCommandMovedToTheBackgroundOutlivesItsTurnAndThatIsPersisted() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let log = log(temp)
        let book = TaskBook(agent: Self.agent, log: log, now: Self.t0)
        _ = book.apply(TaskSignal(kind: .started, taskID: "b1", runID: "r1", toolUseID: "toolu_1", title: "Test", taskType: "local_bash", isBackgrounded: false), at: Self.t0)
        #expect(book.runningBackgroundKeys.isEmpty)
        let moved = TaskSignal(kind: .output, taskID: "b1", toolUseID: "toolu_1", isBackgrounded: true, outputFile: "/tmp/x/tasks/b1.output")
        #expect(book.apply(moved, at: later(600)).isEmpty)
        #expect(book.runningBackgroundKeys == [book.tasks[0].key])
        #expect(book.endTurn(at: later(601)).isEmpty)
        #expect(book.tasks[0].status == .running)
        #expect(book.entry(taskID: "b1")?.outputFile == "/tmp/x/tasks/b1.output")
        #expect(TaskBook(agent: Self.agent, log: log, now: later(700)).entry(taskID: "b1")?.isBackground == true)
    }

    @Test func aMoveWithoutAUsablePathStillMarksTheTaskBackgroundAndAnUnseenTaskWaitsForItsStart() {
        let book = TaskBook(agent: Self.agent, log: nil, now: Self.t0)
        _ = book.apply(TaskSignal(kind: .started, taskID: "b1", runID: "r1", title: "Test", taskType: "local_bash", isBackgrounded: false), at: Self.t0)
        _ = book.apply(TaskSignal(kind: .output, taskID: "b1", isBackgrounded: true), at: later(1))
        #expect(book.entry(taskID: "b1")?.isBackground == true)
        _ = book.apply(TaskSignal(kind: .started, taskID: "b2", runID: "r2", title: "Test", taskType: "local_bash", isBackgrounded: false), at: Self.t0)
        _ = book.apply(TaskSignal(kind: .output, taskID: "b2", isBackgrounded: true, outputFile: String(repeating: "/", count: 5_000)), at: later(1))
        #expect(book.entry(taskID: "b2")?.isBackground == true)
        #expect(book.entry(taskID: "b2")?.outputFile == nil)
        // A result for a task Claude never started creates nothing.
        _ = book.apply(TaskSignal(kind: .output, taskID: "b3", isBackgrounded: true), at: later(1))
        #expect(book.entry(taskID: "b3") == nil)
        #expect(book.endTurn(at: later(2)).isEmpty)
    }

    @Test func anOutputPathBeforeTheStartIsRemembered() {
        let book = TaskBook(agent: Self.agent, log: nil, now: Self.t0)
        _ = book.apply(TaskSignal(kind: .output, taskID: "b1", isBackgrounded: true, outputFile: "/tmp/x/tasks/b1.output"), at: Self.t0)
        #expect(book.tasks.isEmpty)
        _ = book.apply(started(), at: Self.t0)
        #expect(book.entry(taskID: "b1")?.outputFile == "/tmp/x/tasks/b1.output")
    }

    @Test func hostileStringsAreCappedAndTheListIsBounded() {
        let book = TaskBook(agent: Self.agent, log: nil, now: Self.t0)
        _ = book.apply(started(title: String(repeating: "t", count: 100_000)), at: Self.t0)
        #expect(book.tasks[0].title.count <= AgentTask.maxTitleLength + 1)
        for index in 0 ..< TaskBook.maxEntries + 5 {
            _ = book.apply(started("n\(index)", run: nil), at: Self.t0)
        }
        #expect(book.tasks.count == TaskBook.maxEntries)
        #expect(book.tasks.first?.id != "b1")
    }

    @Test func aProcessEndStopsEveryRunningTask() {
        let book = TaskBook(agent: Self.agent, log: nil, now: Self.t0)
        _ = book.apply(started("a"), at: Self.t0)
        _ = book.apply(started("b"), at: Self.t0)
        _ = book.apply(ended("completed", id: "b"), at: later(1))
        let changed = book.endProcess(at: later(9))
        #expect(changed.map(\.id) == ["a"])
        #expect(book.tasks.map(\.status) == [.stopped, .completed])
        #expect(!book.hasRunning)
        #expect(book.endProcess(at: later(10)).isEmpty)
    }

    // MARK: Persistence

    private func log(_ temp: TempDir) -> TaskLog { TaskLog(directory: temp.url.appending(path: "tasks", directoryHint: .isDirectory)) }

    @Test func aRestartStopsRunningTasksKeepsTheOutputFileAndPersistsThat() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let log = log(temp)
        let first = TaskBook(agent: Self.agent, log: log, now: Self.t0)
        _ = first.apply(started(), at: Self.t0)
        _ = first.apply(TaskSignal(kind: .output, taskID: "b1", isBackgrounded: true, outputFile: "/tmp/x/tasks/b1.output"), at: Self.t0)
        _ = first.apply(started("b2"), at: Self.t0)
        _ = first.apply(ended("completed", id: "b2"), at: later(5))

        let second = TaskBook(agent: Self.agent, log: log, now: later(100))
        #expect(second.tasks.map(\.status) == [.stopped, .completed])
        #expect(second.tasks[0].endedAt == later(100))
        #expect(second.entry(taskID: "b1")?.outputFile == "/tmp/x/tasks/b1.output")
        // The stop is on disk: a third book sees the same without anything running.
        #expect(TaskBook(agent: Self.agent, log: log, now: later(200)).tasks == second.tasks)
    }

    @Test func progressOnlyChangesAreNotWritten() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let log = log(temp)
        let book = TaskBook(agent: Self.agent, log: log, now: Self.t0)
        _ = book.apply(started(), at: Self.t0)
        let file = try #require(log.url(for: Self.agent))
        let before = try Data(contentsOf: file)
        _ = book.apply(TaskSignal(kind: .progress, taskID: "b1", runID: "r1", tokens: 5, lastTool: "Bash"), at: later(1))
        #expect(try Data(contentsOf: file) == before)
        #expect(book.tasks[0].lastTool == "Bash")
        _ = book.apply(ended("completed"), at: later(2))
        #expect(try Data(contentsOf: file) != before)
    }

    @Test func aCorruptEntryAndOversizedStringsAreHandledOnLoad() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let log = log(temp)
        var long = AgentTask(id: "b1", runID: "r1", kind: .command, title: String(repeating: "t", count: 50_000), status: .completed, startedAt: Self.t0)
        long.prompt = String(repeating: "p", count: 50_000)
        let good = String(decoding: try PercolatorJSON.encoder().encode(TaskBook.Entry(task: long, outputFile: nil, isBackground: true)), as: UTF8.self)
        try FileManager.default.createDirectory(at: log.directory, withIntermediateDirectories: true)
        try Data(#"{"version":1,"entries":[\#(good),{"task":3},"junk"]}"#.utf8).write(to: try #require(log.url(for: Self.agent)))
        let entries = log.read(Self.agent)
        try #require(entries.count == 1)
        #expect(entries[0].task.title.count <= AgentTask.maxTitleLength + 1)
        #expect((entries[0].task.prompt?.count ?? 0) <= AgentTask.maxPromptLength + 1)
    }

    @Test func anUnreadableOrHugeFileLoadsNothingAndAnUnsafeIDWritesNothing() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let log = log(temp)
        try FileManager.default.createDirectory(at: log.directory, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: try #require(log.url(for: Self.agent)))
        #expect(log.read(Self.agent).isEmpty)
        try Data(repeating: 0x20, count: TaskLog.maxReadBytes + 1).write(to: try #require(log.url(for: Self.agent)))
        #expect(log.read(Self.agent).isEmpty)
        let unsafe = AgentID(host: HostID(rawValue: "t"), local: "../escape")
        #expect(log.url(for: unsafe) == nil)
        try log.write([], for: unsafe)
        #expect(!FileManager.default.fileExists(atPath: temp.url.appending(path: "escape.json").path))
    }

    // MARK: Extra edge paths

    @Test func idsAreCappedBeforeTheKeyAndMatchingSoAHugeIDStaysOneTask() throws {
        let book = TaskBook(agent: Self.agent, log: nil, now: Self.t0)
        let huge = String(repeating: "i", count: 100_000)
        _ = book.apply(TaskSignal(kind: .started, taskID: huge, runID: huge, toolUseID: huge, title: "x"), at: Self.t0)
        try #require(book.tasks.count == 1)
        #expect(book.tasks[0].id.count <= AgentTask.maxNameLength + 1)
        #expect(book.tasks[0].key.count <= 2 * AgentTask.maxNameLength + 3)
        // The same huge ids again land on the same task rather than a new one.
        #expect(book.apply(TaskSignal(kind: .updated, taskID: huge, runID: huge, status: "completed"), at: later(1)).count == 1)
        try #require(book.tasks.count == 1)
        #expect(book.tasks[0].status == .completed)
        #expect(book.entry(taskID: huge) != nil)
    }

    @Test func promptSummaryAndNamesAreCapped() {
        let book = TaskBook(agent: Self.agent, log: nil, now: Self.t0)
        let huge = String(repeating: "z", count: 100_000)
        _ = book.apply(TaskSignal(kind: .started, taskID: "b1", title: "t", subagentType: huge, prompt: huge, lastTool: huge, summary: huge), at: Self.t0)
        let task = book.tasks[0]
        #expect((task.prompt?.count ?? 0) <= AgentTask.maxPromptLength + 1)
        #expect((task.summary?.count ?? 0) <= AgentTask.maxSummaryLength + 1)
        #expect((task.subagentType?.count ?? 0) <= AgentTask.maxNameLength + 1)
        #expect((task.lastTool?.count ?? 0) <= AgentTask.maxNameLength + 1)
    }

    @Test func rawStatusIsCappedAndAnOversizedOutputPathIsIgnored() {
        let book = TaskBook(agent: Self.agent, log: nil, now: Self.t0)
        _ = book.apply(started(), at: Self.t0)
        _ = book.apply(ended(String(repeating: "x", count: 10_000)), at: later(1))
        #expect(book.tasks[0].status == .failed)
        #expect((book.tasks[0].rawStatus?.count ?? 0) <= AgentTask.maxRawStatusLength + 1)
        _ = book.apply(TaskSignal(kind: .output, taskID: "b1", outputFile: String(repeating: "/", count: 5_000)), at: later(2))
        #expect(book.entry(taskID: "b1")?.outputFile == nil)
    }

    @Test func pendingOutputsAreBounded() {
        let book = TaskBook(agent: Self.agent, log: nil, now: Self.t0)
        for index in 0 ..< TaskBook.maxPendingOutputs + 10 {
            _ = book.apply(TaskSignal(kind: .output, taskID: "p\(index)", outputFile: "/tmp/p\(index).output"), at: Self.t0)
        }
        _ = book.apply(started("p0", run: nil), at: Self.t0)
        _ = book.apply(started("p\(TaskBook.maxPendingOutputs + 5)", run: nil), at: Self.t0)
        #expect(book.entry(taskID: "p0")?.outputFile == "/tmp/p0.output")
        #expect(book.entry(taskID: "p\(TaskBook.maxPendingOutputs + 5)")?.outputFile == nil)
    }

    @Test func aRunningTaskIsNotDroppedForTheBoundWhileAFinishedOneExists() {
        let book = TaskBook(agent: Self.agent, log: nil, now: Self.t0)
        _ = book.apply(started("keep", run: nil), at: Self.t0)
        _ = book.apply(started("done", run: nil), at: Self.t0)
        _ = book.apply(ended("completed", id: "done", run: nil), at: later(1))
        for index in 0 ..< TaskBook.maxEntries - 1 {
            _ = book.apply(started("n\(index)", run: nil), at: later(2))
        }
        #expect(book.tasks.count == TaskBook.maxEntries)
        #expect(book.entry(taskID: "keep") != nil)
        #expect(book.entry(taskID: "done") == nil)
    }

    @Test func aListStopIsPersistedAndKeepsItsEndTimeAcrossARestart() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let log = log(temp)
        let book = TaskBook(agent: Self.agent, log: log, now: Self.t0)
        _ = book.apply(started(), at: Self.t0)
        _ = book.reconcile(live: [], at: later(5))
        #expect(TaskBook(agent: Self.agent, log: log, now: later(50)).tasks[0].status == .stopped)
        #expect(TaskBook(agent: Self.agent, log: log, now: later(60)).tasks[0].endedAt == later(5))
    }

    @Test func theLogFileIsPrivate() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let log = log(temp)
        let book = TaskBook(agent: Self.agent, log: log, now: Self.t0)
        _ = book.apply(started(), at: Self.t0)
        let file = try #require(log.url(for: Self.agent))
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
    }

    @Test func olderAndMinimalFilesDecodeAndOnlyTheNewestEntriesAreKept() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let log = log(temp)
        try FileManager.default.createDirectory(at: log.directory, withIntermediateDirectories: true)
        let file = try #require(log.url(for: Self.agent))
        // No `version`, no optional entry fields: still loads.
        let minimal = #"{"entries":[{"task":{"id":"a","kind":"command","title":"T","startedAt":"2026-10-25T00:00:00Z"},"isBackground":true}]}"#
        try Data(minimal.utf8).write(to: file)
        #expect(log.read(Self.agent).map(\.task.id) == ["a"])
        // Other shapes load nothing and never throw.
        for junk in ["[]", "{}", #"{"entries":3}"#, #"{"entries":null}"#, ""] {
            try Data(junk.utf8).write(to: file)
            #expect(log.read(Self.agent).isEmpty)
        }
        let entries = (0 ..< TaskBook.maxEntries + 3).map {
            TaskBook.Entry(task: AgentTask(id: "e\($0)", kind: .command, title: "t", status: .completed, startedAt: Self.t0), outputFile: nil, isBackground: true)
        }
        try log.write(entries, for: Self.agent)
        let loaded = log.read(Self.agent)
        #expect(loaded.count == TaskBook.maxEntries)
        #expect(loaded.last?.task.id == "e\(TaskBook.maxEntries + 2)")
    }

    // MARK: Fix pass

    @Test func aNotificationThatOnlyAddsTheSummaryOrFinalUsageIsPersisted() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let log = log(temp)
        let book = TaskBook(agent: Self.agent, log: log, now: Self.t0)
        _ = book.apply(started(), at: Self.t0)
        _ = book.apply(ended("completed"), at: later(1))
        _ = book.apply(TaskSignal(kind: .notification, taskID: "b1", runID: "r1", tokens: 9, toolUses: 2, durationMs: 40, summary: "All done"), at: later(2))
        let reloaded = log.read(Self.agent)
        #expect(reloaded.first?.task.summary == "All done")
        #expect(reloaded.first?.task.usage == AgentTask.Usage(tokens: 9, toolUses: 2, durationMs: 40))
    }

    @Test func aFailedWriteIsRetriedOnTheNextCall() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let log = log(temp)
        // A regular file where the directory belongs makes the write fail.
        try Data().write(to: log.directory)
        let book = TaskBook(agent: Self.agent, log: log, now: Self.t0)
        _ = book.apply(started(), at: Self.t0)
        try FileManager.default.removeItem(at: log.directory)
        // Nothing changed since, yet the unwritten snapshot goes out now.
        _ = book.apply(TaskSignal(kind: .progress, taskID: "b1", runID: "r1", tokens: 1), at: later(1))
        #expect(log.read(Self.agent).map(\.task.id) == ["b1"])
    }

    @Test func concurrentWritesNeverLeaveAnOlderSnapshotOnDisk() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let log = log(temp)
        let book = TaskBook(agent: Self.agent, log: log, now: Self.t0)
        await withTaskGroup(of: Void.self) { group in
            for index in 0 ..< 40 {
                group.addTask { _ = book.apply(self.started("t\(index)", run: "r\(index)"), at: Self.t0) }
            }
        }
        #expect(log.read(Self.agent).map(\.task.id).sorted() == book.tasks.map(\.id).sorted())
    }

    @Test func theTasksDirectoryIsPrivate() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let log = log(temp)
        try log.write([], for: Self.agent)
        let attributes = try FileManager.default.attributesOfItem(atPath: log.directory.path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o700)
    }

    @Test func readKeepsTheLastEntryOfAKeyThatAppearsTwice() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let log = log(temp)
        func entry(_ title: String) -> TaskBook.Entry {
            TaskBook.Entry(task: AgentTask(id: "b1", runID: "r1", kind: .command, title: title, status: .completed, startedAt: Self.t0), outputFile: nil, isBackground: true)
        }
        try log.write([entry("old"), entry("other"), entry("new")], for: Self.agent)
        #expect(log.read(Self.agent).map(\.task.title) == ["new"])
    }

    @Test func clearEmptiesTheBookAndRemovesItsLogAndLaterSignalsStartOver() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "taskbook-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let log = TaskLog(directory: root)
        let book = TaskBook(agent: Self.agent, log: log, now: Self.t0)
        _ = book.apply(started(), at: Self.t0)
        let url = try #require(log.url(for: Self.agent))
        #expect(FileManager.default.fileExists(atPath: url.path))

        book.clear()
        #expect(book.tasks.isEmpty)
        #expect(book.entry(taskID: "b1") == nil)
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(log.read(Self.agent).isEmpty)

        // The book is usable again and persists afresh.
        _ = book.apply(started("b2"), at: later(1))
        #expect(book.tasks.map(\.id) == ["b2"])
        #expect(log.read(Self.agent).map(\.task.id) == ["b2"])
    }
}
