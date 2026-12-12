import Foundation
import Observation
import PercolatorProtocol
import Synchronization
import Testing
@testable import PercolatorClient

@MainActor @Suite(.timeLimit(.minutes(1))) struct TasksModelTests {
    static func task(
        _ id: String, start: TimeInterval, status: AgentTask.Status = .running, end: TimeInterval? = nil, kind: AgentTask.Kind = .command
    ) -> AgentTask {
        AgentTask(
            id: id, runID: "r", kind: kind, title: id, status: status, startedAt: Date(timeIntervalSince1970: start),
            endedAt: end.map { Date(timeIntervalSince1970: $0) }
        )
    }

    @Test func groupsSplitRunningFromFinishedAndOrderThem() {
        let model = TasksModel()
        let tasks = [
            Self.task("done-early", start: 10, status: .completed, end: 20), Self.task("run-late", start: 50),
            Self.task("run-early", start: 30), Self.task("failed-late", start: 15, status: .failed, end: 40),
        ]
        let groups = model.groups(for: tasks)
        #expect(groups.running.map(\.id) == ["run-early", "run-late"])
        #expect(groups.finished.map(\.id) == ["failed-late", "done-early"])
        #expect(!groups.isEmpty)
        #expect(model.groups(for: []).isEmpty)
    }

    @Test func clearFinishedHidesOnlyWhatHasFinishedNowOnThisClient() {
        let model = TasksModel()
        var tasks = [Self.task("a", start: 1, status: .completed, end: 2), Self.task("b", start: 3)]
        #expect(model.hasClearableFinished(in: tasks))
        model.clearFinished(in: tasks)
        #expect(model.groups(for: tasks).finished.isEmpty)
        #expect(!model.hasClearableFinished(in: tasks))
        // A task that finishes after the clear shows up.
        tasks[1].status = .completed
        tasks[1].endedAt = Date(timeIntervalSince1970: 9)
        #expect(model.groups(for: tasks).finished.map(\.id) == ["b"])
    }

    @Test func selectingAHiddenTaskShowsItAndANewSelectionResetsTheOutput() {
        let model = TasksModel()
        let tasks = [Self.task("a", start: 1, status: .completed, end: 2)]
        model.clearFinished(in: tasks)
        model.select("a#r")
        #expect(model.selectedTask(in: tasks)?.id == "a")
        #expect(model.groups(for: tasks).finished.map(\.id) == ["a"])
        model.select(nil)
        #expect(model.selectedTask(in: tasks) == nil)
    }

    @Test func aSelectionWhoseTaskIsGoneResolvesToNothing() {
        let model = TasksModel()
        model.select("gone#r")
        #expect(model.selectedTask(in: [Self.task("a", start: 1)]) == nil)
    }

    @Test func elapsedTimeRunsToNowWhileRunningAndStopsAtTheEndOtherwise() {
        let now = Date(timeIntervalSince1970: 1_000)
        #expect(TasksModel.elapsed(of: Self.task("a", start: 940), now: now) == 60)
        #expect(TasksModel.elapsed(of: Self.task("a", start: 940, status: .completed, end: 950), now: now) == 10)
        // A finished task without an end time does not keep ticking; a start in the future is zero.
        #expect(TasksModel.elapsed(of: Self.task("a", start: 940, status: .stopped), now: now) == 0)
        #expect(TasksModel.elapsed(of: Self.task("a", start: 2_000), now: now) == 0)
    }

    @Test func durationsAreCompact() {
        #expect(TasksModel.durationText(0) == "0s")
        #expect(TasksModel.durationText(42) == "42s")
        #expect(TasksModel.durationText(59.9) == "59s")
        #expect(TasksModel.durationText(65) == "1m 05s")
        #expect(TasksModel.durationText(3_720) == "1h 02m")
        #expect(TasksModel.durationText(-5) == "0s")
    }

    // MARK: Output polling

    /// A scripted `fetch` and task list, and a `sleep` that counts and can change the tasks.
    @MainActor final class Script {
        var tasks: [AgentTask]
        var answers: [Result<TaskOutput, any Error>]
        private(set) var offsets: [Int?] = []
        private(set) var sleeps = 0
        var onSleep: (@MainActor (Int) -> Void)?

        init(tasks: [AgentTask], answers: [Result<TaskOutput, any Error>]) {
            self.tasks = tasks
            self.answers = answers
        }

        func fetch(_ taskID: String, _ offset: Int?) async throws -> TaskOutput {
            offsets.append(offset)
            guard !answers.isEmpty else { throw CancellationError() }
            return try answers.removeFirst().get()
        }

        func sleep(_ duration: Duration) async throws {
            sleeps += 1
            onSleep?(sleeps)
        }
    }

    static func answer(_ text: String, next: Int, running: Bool = true, truncated: Bool = false) -> Result<TaskOutput, any Error> {
        .success(TaskOutput(text: text, nextOffset: next, running: running, truncated: truncated))
    }

    func poll(_ model: TasksModel, key: String, _ script: Script) async {
        await model.pollOutput(of: key, tasks: { script.tasks }, fetch: { id, offset in try await script.fetch(id, offset) })
    }

    @Test(.timeLimit(.minutes(1)))
    func aRunningCommandIsPolledUntilItEndsThenReadOnceMore() async {
        let script = Script(
            tasks: [Self.task("a", start: 1)],
            answers: [Self.answer("one\n", next: 4), Self.answer("two\n", next: 8), Self.answer("three\n", next: 14, running: false)]
        )
        let model = TasksModel(sleep: { try await script.sleep($0) })
        script.onSleep = { count in
            if count == 2 { script.tasks[0].status = .completed; script.tasks[0].endedAt = Date(timeIntervalSince1970: 9) }
        }
        model.select("a#r")
        await poll(model, key: "a#r", script)
        #expect(script.offsets == [nil, 4, 8])
        #expect(script.sleeps == 2)
        #expect(model.output.text == "one\ntwo\nthree\n")
        #expect(model.output.nextOffset == 14)
        #expect(model.output.isLoaded && model.output.error == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func moreWaitingIsFetchedAtOnceWithoutSleeping() async {
        let script = Script(
            tasks: [Self.task("a", start: 1)],
            answers: [Self.answer("a", next: 1), Self.answer("b", next: 2, truncated: true), Self.answer("c", next: 3), Self.answer("d", next: 4, running: false)]
        )
        let model = TasksModel(sleep: { try await script.sleep($0) })
        script.onSleep = { count in
            if count == 2 { script.tasks[0].status = .completed; script.tasks[0].endedAt = Date(timeIntervalSince1970: 9) }
        }
        model.select("a#r")
        await poll(model, key: "a#r", script)
        #expect(script.offsets == [nil, 1, 2, 3])
        #expect(script.sleeps == 2)
        #expect(model.output.text == "abcd")
    }

    @Test(.timeLimit(.minutes(1)))
    func aCommandThatWroteMoreThanOneChunkBeforeEndingIsDrainedToItsLastLines() async {
        let script = Script(
            tasks: [Self.task("a", start: 1)],
            answers: [
                Self.answer("a", next: 1),
                Self.answer("b", next: 2, running: false, truncated: true),
                Self.answer("c", next: 3, running: false, truncated: true),
                Self.answer("last\n", next: 8, running: false)
            ]
        )
        let model = TasksModel(sleep: { try await script.sleep($0) })
        script.onSleep = { _ in script.tasks[0].status = .completed; script.tasks[0].endedAt = Date(timeIntervalSince1970: 9) }
        model.select("a#r")
        await poll(model, key: "a#r", script)
        #expect(script.offsets == [nil, 1, 2, 3])
        #expect(model.output.text == "abclast\n")
        #expect(model.output.nextOffset == 8)
    }

    @Test(.timeLimit(.minutes(1)))
    func drainingAFinishedCommandIsBoundedWhenTheAnswerNeverEnds() async {
        let script = Script(
            tasks: [Self.task("a", start: 1, status: .completed, end: 2)],
            answers: [Self.answer("x", next: 1, running: false)]
                + Array(repeating: Self.answer("y", next: 2, running: false, truncated: true), count: 500)
        )
        let model = TasksModel(sleep: { try await script.sleep($0) })
        model.select("a#r")
        await poll(model, key: "a#r", script)
        #expect(script.offsets.count <= TasksModel.maxDrainReads + 1)
    }

    @Test(.timeLimit(.minutes(1)))
    func aFinishedCommandIsReadOnceAndASubagentNever() async {
        let finished = Script(tasks: [Self.task("a", start: 1, status: .completed, end: 2)], answers: [Self.answer("done\n", next: 5, running: false)])
        let model = TasksModel(sleep: { try await finished.sleep($0) })
        model.select("a#r")
        await poll(model, key: "a#r", finished)
        #expect(finished.offsets == [nil] && finished.sleeps == 0)
        #expect(model.output.text == "done\n")

        let subagent = Script(tasks: [Self.task("s", start: 1, kind: .subagent)], answers: [Self.answer("x", next: 1)])
        let other = TasksModel(sleep: { try await subagent.sleep($0) })
        other.select("s#r")
        await poll(other, key: "s#r", subagent)
        #expect(subagent.offsets.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func anErrorShowsAndTheNextPollRecovers() async {
        let script = Script(
            tasks: [Self.task("a", start: 1)],
            answers: [.failure(ProtocolError(code: .internalError, message: "disk gone")), Self.answer("back\n", next: 5, running: false)]
        )
        let model = TasksModel(sleep: { try await script.sleep($0) })
        script.onSleep = { _ in script.tasks[0].status = .completed; script.tasks[0].endedAt = Date(timeIntervalSince1970: 9) }
        model.select("a#r")
        await poll(model, key: "a#r", script)
        #expect(model.output.text == "back\n")
        #expect(model.output.error == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func pollingStopsWhenTheSelectionMovesOnOrTheTaskIsGone() async {
        let script = Script(tasks: [Self.task("a", start: 1)], answers: [Self.answer("one\n", next: 4), Self.answer("two\n", next: 8)])
        let model = TasksModel(sleep: { try await script.sleep($0) })
        script.onSleep = { _ in model.select("other#r") }
        model.select("a#r")
        await poll(model, key: "a#r", script)
        #expect(script.offsets == [nil])
        #expect(model.output == TasksModel.Output())

        let gone = Script(tasks: [], answers: [Self.answer("x", next: 1)])
        let second = TasksModel(sleep: { try await gone.sleep($0) })
        second.select("a#r")
        await poll(second, key: "a#r", gone)
        #expect(gone.offsets.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func aTailAnswerMarksTheHeadOmittedAndTheBufferIsCapped() async {
        let big = String(repeating: "x", count: TasksModel.Output.maxCharacters + 10)
        let script = Script(tasks: [Self.task("a", start: 1, status: .completed, end: 2)], answers: [Self.answer(big, next: 99, running: false, truncated: true)])
        let model = TasksModel(sleep: { try await script.sleep($0) })
        model.select("a#r")
        await poll(model, key: "a#r", script)
        #expect(model.output.headOmitted)
        #expect(model.output.text.count == TasksModel.Output.maxCharacters)
    }

    /// The cap counts characters, not bytes: multi-byte text over the cap in bytes but under it in characters stays whole.
    @Test(.timeLimit(.minutes(1)))
    func theCapCountsCharactersNotBytes() async {
        let under = String(repeating: "🙂", count: TasksModel.Output.maxCharacters - 10)
        let over = String(repeating: "é", count: TasksModel.Output.maxCharacters + 10)
        for (text, trimmed) in [(under, false), (over, true)] {
            let script = Script(tasks: [Self.task("a", start: 1, status: .completed, end: 2)], answers: [Self.answer(text, next: 99, running: false)])
            let model = TasksModel(sleep: { try await script.sleep($0) })
            model.select("a#r")
            await poll(model, key: "a#r", script)
            #expect(model.output.headOmitted == trimmed)
            #expect(model.output.text.count == (trimmed ? TasksModel.Output.maxCharacters : text.count))
        }
    }

    /// #651: a poll that brings nothing new leaves `output` untouched (no redraw of the whole text every interval).
    @Test(.timeLimit(.minutes(1)))
    func aPollWithNothingNewLeavesTheOutputUntouched() async {
        let script = Script(
            tasks: [Self.task("a", start: 1)],
            answers: [Self.answer("one\n", next: 4), Self.answer("", next: 4), Self.answer("", next: 4, running: false)]
        )
        let model = TasksModel(sleep: { try await script.sleep($0) })
        let changed = ChangeFlag()
        script.onSleep = { count in
            if count == 1 { withObservationTracking({ _ = model.output }, onChange: { changed.set() }) }
            if count == 2 { script.tasks[0].status = .completed; script.tasks[0].endedAt = Date(timeIntervalSince1970: 9) }
        }
        model.select("a#r")
        await poll(model, key: "a#r", script)
        #expect(script.offsets == [nil, 4, 4])
        #expect(model.output.text == "one\n")
        #expect(!changed.isSet)
    }

    final class ChangeFlag: Sendable {
        private let flag = Mutex(false)
        var isSet: Bool { flag.withLock { $0 } }
        func set() { flag.withLock { $0 = true } }
    }

    @Test(.timeLimit(.minutes(1)))
    func cancellingThePollingTaskStopsItWithoutAnotherFetch() async {
        let script = Script(tasks: [Self.task("a", start: 1)], answers: [Self.answer("one\n", next: 4), Self.answer("two\n", next: 8)])
        let model = TasksModel(sleep: { _ in try await Task.sleep(for: .seconds(3600)) })
        model.select("a#r")
        let polling = Task { @MainActor in await poll(model, key: "a#r", script) }
        while script.offsets.isEmpty { await Task.yield() }
        polling.cancel()
        await polling.value
        #expect(script.offsets == [nil])
    }

    @Test(.timeLimit(.minutes(1)))
    func aTaskThatVanishesBetweenPollsEndsThePolling() async {
        let script = Script(tasks: [Self.task("a", start: 1)], answers: [Self.answer("one\n", next: 4), Self.answer("two\n", next: 8)])
        let model = TasksModel(sleep: { try await script.sleep($0) })
        script.onSleep = { _ in script.tasks = [] }
        model.select("a#r")
        await poll(model, key: "a#r", script)
        #expect(script.offsets == [nil])
        #expect(model.selectedTask(in: script.tasks) == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func clearingIsPerModelAndElapsedNeverGoesNegativeWhenTheClockMovesBack() {
        let tasks = [Self.task("a", start: 1, status: .completed, end: 2)]
        let one = TasksModel()
        let other = TasksModel()
        one.clearFinished(in: tasks)
        #expect(one.groups(for: tasks).finished.isEmpty)
        #expect(other.groups(for: tasks).finished.map(\.id) == ["a"])
        let running = Self.task("r", start: 500)
        #expect(TasksModel.elapsed(of: running, now: Date(timeIntervalSince1970: 400)) == 0)
        #expect(TasksModel.elapsed(of: running, now: Date(timeIntervalSince1970: 560)) == 60)
    }

    @Test(.timeLimit(.minutes(1)))
    func anAnswerFromBeforeAnAToBToASwitchNeverLandsInTheNewOutput() async {
        let model = TasksModel()
        let tasks = [Self.task("a", start: 1, status: .completed, end: 2)]
        model.select("a#r")
        // The first fetch of A is in flight while the person goes to B and back to A.
        let stale = Task { @MainActor in
            await model.pollOutput(of: "a#r", tasks: { tasks }, fetch: { _, _ in
                model.select("b#r")
                model.select("a#r")
                return TaskOutput(text: "stale", nextOffset: 5, running: false, truncated: false)
            })
        }
        await stale.value
        #expect(model.output == TasksModel.Output())
    }

    @Test func aSelectionWhoseTaskVanishedIsClearedSoItDoesNotReopen() {
        let model = TasksModel()
        model.select("a#r")
        model.dropSelectionIfGone(in: [Self.task("a", start: 1)])
        #expect(model.selectedKey == "a#r")
        model.dropSelectionIfGone(in: [])
        #expect(model.selectedKey == nil)
        model.dropSelectionIfGone(in: [Self.task("a", start: 1)])
        #expect(model.selectedKey == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func reselectingTheSameKeyKeepsTheOutput() async {
        let script = Script(tasks: [Self.task("a", start: 1, status: .completed, end: 2)], answers: [Self.answer("done\n", next: 5, running: false)])
        let model = TasksModel(sleep: { try await script.sleep($0) })
        model.select("a#r")
        await poll(model, key: "a#r", script)
        model.select("a#r")
        #expect(model.output.text == "done\n")
        model.select("b#r")
        #expect(model.output == TasksModel.Output())
    }

    // MARK: A subagent's call above the window (#1279)

    static func call(_ id: String, parent: String? = nil) -> ConversationItem {
        .assistant(AssistantMessage(id: "m-\(id)", parentToolUseID: parent, blocks: [.toolUse(ToolUse(id: id, name: "Agent", input: .object([:])))]))
    }

    @Test func aCallIsFoundAtTopLevelOrNested() {
        let conversation = Conversation(items: [
            .user(UserMessage(id: "u", text: "go", parentToolUseID: nil)), Self.call("outer"), Self.call("inner", parent: "outer"),
        ])
        #expect(TasksModel.holdsCall("outer", in: conversation))
        #expect(TasksModel.holdsCall("inner", in: conversation))
        #expect(!TasksModel.holdsCall("missing", in: conversation))
        #expect(!TasksModel.holdsCall("outer", in: Conversation()))
    }

    /// Older pages load until the call is in; then nothing more loads.
    @Test func olderPagesLoadUntilTheCallIsIn() async {
        let model = TasksModel()
        var loads = 0
        let found = await model.loadCall(isLoaded: { loads >= 3 }, hasMore: { true }, loadOlder: { loads += 1; return true })
        #expect(found && loads == 3)
        loads = 0
        #expect(await model.loadCall(isLoaded: { true }, hasMore: { true }, loadOlder: { loads += 1; return true }))
        #expect(loads == 0)
    }

    /// Nothing older, a page that didn't load (no connection, a replaced window) or the bound ends the search.
    @Test func theSearchEndsWithoutOlderHistoryOrProgress() async {
        let model = TasksModel()
        var loads = 0
        #expect(!(await model.loadCall(isLoaded: { false }, hasMore: { loads < 2 }, loadOlder: { loads += 1; return true })))
        #expect(loads == 2)
        loads = 0
        #expect(!(await model.loadCall(isLoaded: { false }, hasMore: { true }, loadOlder: { loads += 1; return false })))
        #expect(loads == 1)
        loads = 0
        #expect(!(await model.loadCall(isLoaded: { false }, hasMore: { true }, loadOlder: { loads += 1; return true })))
        #expect(loads == TasksModel.maxCallPages)
    }
}
