import Foundation
import Testing
@testable import PercolatorProtocol

@Suite(.timeLimit(.minutes(1))) struct AgentTaskTests {
    static func task(
        _ id: String = "t1", run: String? = "r1", start: TimeInterval = 100, status: AgentTask.Status = .running,
        kind: AgentTask.Kind = .command
    ) -> AgentTask {
        AgentTask(id: id, runID: run, kind: kind, toolUseID: "toolu_\(id)", title: "Sleep", status: status, startedAt: Date(timeIntervalSince1970: start))
    }

    @Test func taskUpdatedRoundTripsWithItsTypeName() throws {
        let task = AgentTask(
            id: "t1", runID: "r1", kind: .subagent, toolUseID: "toolu_1", title: "List files", status: .completed,
            startedAt: Date(timeIntervalSince1970: 100), endedAt: Date(timeIntervalSince1970: 130), subagentType: "general-purpose",
            prompt: "List them", usage: .init(tokens: 21_354, toolUses: 2, durationMs: 4_838), lastTool: "Bash", summary: "done"
        )
        let data = try PercolatorJSON.encoder().encode(AgentEvent.taskUpdated(task))
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["type"] as? String == "taskUpdated")
        #expect(try PercolatorJSON.decoder().decode(AgentEvent.self, from: data) == .taskUpdated(task))
    }

    @Test func aNonStringStatusOrKindDecodesLikeAnUnknownOne() throws {
        let json = #"{"id":"t","kind":7,"title":"x","status":{"a":1},"startedAt":"1970-01-01T00:01:40Z"}"#
        let task = try PercolatorJSON.decoder().decode(AgentTask.self, from: Data(json.utf8))
        #expect(task.status == .failed)
        #expect(task.kind == .command)
        #expect(task.rawStatus == nil)
        let list = #"{"items":[],"tasks":[\#(json)]}"#
        let conversation = try PercolatorJSON.decoder().decode(Conversation.self, from: Data(list.utf8))
        #expect(conversation.tasks.count == 1)
    }

    @Test func aFinishedTaskInsertedPastTheCapWhileAllOthersRunIsTheOneDropped() {
        var conversation = Conversation()
        for index in 0 ..< Conversation.maxTasks {
            conversation.apply(.taskUpdated(Self.task("n\(index)", run: nil, start: TimeInterval(10 + index))))
        }
        conversation.apply(.taskUpdated(Self.task("fresh", run: nil, start: 1000, status: .completed)))
        #expect(conversation.tasks.count == Conversation.maxTasks)
        #expect(!conversation.tasks.contains { $0.id == "fresh" })
        #expect(conversation.tasks.allSatisfy { $0.isRunning })
    }

    @Test func anUnknownStatusIsFailedAndKeepsTheRawString() throws {
        let json = #"{"id":"t","kind":"command","title":"x","status":"exploded","startedAt":"1970-01-01T00:01:40Z"}"#
        let task = try PercolatorJSON.decoder().decode(AgentTask.self, from: Data(json.utf8))
        #expect(task.status == .failed)
        #expect(task.rawStatus == "exploded")
        // The raw word survives a re-encode.
        let again = try PercolatorJSON.decoder().decode(AgentTask.self, from: PercolatorJSON.encoder().encode(task))
        #expect(again == task)
    }

    @Test func anUnknownKindIsACommandAndMissingOptionalsDecode() throws {
        let json = #"{"id":"t","kind":"remote-thing","title":"x","status":"running","startedAt":"1970-01-01T00:01:40Z"}"#
        let task = try PercolatorJSON.decoder().decode(AgentTask.self, from: Data(json.utf8))
        #expect(task.kind == .command)
        #expect(task.runID == nil && task.usage == nil && task.endedAt == nil && task.rawStatus == nil)
        #expect(task.key == "t")
    }

    @Test func aMalformedTaskEventIsUnrecognizedNotAFailure() throws {
        let json = #"{"type":"taskUpdated","value":{"id":5}}"#
        guard case .unrecognized = try PercolatorJSON.decoder().decode(AgentEvent.self, from: Data(json.utf8)) else {
            Issue.record("expected unrecognized"); return
        }
    }

    @Test func keyCombinesIdAndRun() {
        #expect(Self.task("a", run: "r1").key == "a#r1")
        #expect(Self.task("a", run: nil).key == "a")
    }

    @Test func cappedCutsHugeStringsIdempotently() {
        var task = Self.task()
        task.title = String(repeating: "t", count: 10_000)
        task.prompt = String(repeating: "p", count: 100_000)
        task.summary = String(repeating: "s", count: 100_000)
        task.lastTool = String(repeating: "l", count: 1_000)
        task.rawStatus = String(repeating: "r", count: 1_000)
        let capped = task.capped()
        #expect(capped.title.count <= AgentTask.maxTitleLength + 1)
        #expect((capped.prompt?.count ?? 0) <= AgentTask.maxPromptLength + 1)
        #expect((capped.summary?.count ?? 0) <= AgentTask.maxSummaryLength + 1)
        #expect((capped.lastTool?.count ?? 0) <= AgentTask.maxNameLength + 1)
        #expect((capped.rawStatus?.count ?? 0) <= AgentTask.maxRawStatusLength + 1)
        #expect(capped.capped() == capped)
    }

    // MARK: Conversation

    @Test func theReducerReplacesATaskByKeyAndOrdersByStart() {
        var conversation = Conversation()
        conversation.apply(.taskUpdated(Self.task("b", start: 200)))
        conversation.apply(.taskUpdated(Self.task("a", start: 100)))
        #expect(conversation.tasks.map(\.id) == ["a", "b"])
        conversation.apply(.taskUpdated(Self.task("a", start: 100, status: .completed)))
        #expect(conversation.tasks.map(\.status) == [.completed, .running])
    }

    @Test func aReusedTaskIDInAnotherRunIsAnotherTask() {
        var conversation = Conversation()
        conversation.apply(.taskUpdated(Self.task("a", run: "r1", start: 100, status: .completed)))
        conversation.apply(.taskUpdated(Self.task("a", run: "r2", start: 300)))
        #expect(conversation.tasks.map(\.key) == ["a#r1", "a#r2"])
    }

    @Test func pastTheCapTheOldestFinishedTaskGoesFirst() {
        var conversation = Conversation()
        conversation.apply(.taskUpdated(Self.task("old", run: nil, start: 1)))
        conversation.apply(.taskUpdated(Self.task("done", run: nil, start: 2, status: .completed)))
        for index in 0 ..< Conversation.maxTasks - 1 {
            conversation.apply(.taskUpdated(Self.task("n\(index)", run: nil, start: TimeInterval(10 + index))))
        }
        #expect(conversation.tasks.count == Conversation.maxTasks)
        #expect(!conversation.tasks.contains { $0.id == "done" })
        #expect(conversation.tasks.contains { $0.id == "old" })
    }

    @Test func whenAllTasksRunTheOldestGoesPastTheCap() {
        var conversation = Conversation()
        for index in 0 ..< Conversation.maxTasks + 1 {
            conversation.apply(.taskUpdated(Self.task("n\(index)", run: nil, start: TimeInterval(10 + index))))
        }
        #expect(conversation.tasks.count == Conversation.maxTasks)
        #expect(conversation.tasks.first?.id == "n1")
    }

    @Test func tasksSurviveASnapshotRoundTripAndAnOlderSnapshotHasNone() throws {
        let conversation = Conversation(tasks: [Self.task()])
        let data = try PercolatorJSON.encoder().encode(conversation)
        #expect(try PercolatorJSON.decoder().decode(Conversation.self, from: data).tasks == [Self.task()])
        let old = try PercolatorJSON.decoder().decode(Conversation.self, from: Data(#"{"items":[]}"#.utf8))
        #expect(old.tasks.isEmpty)
    }

    @Test func oneBadTaskInASnapshotDoesNotDropTheOthers() throws {
        let good = String(decoding: try PercolatorJSON.encoder().encode(Self.task()), as: UTF8.self)
        let json = #"{"items":[],"tasks":[\#(good),{"id":3},"junk"]}"#
        let conversation = try PercolatorJSON.decoder().decode(Conversation.self, from: Data(json.utf8))
        #expect(conversation.tasks == [Self.task()])
    }

    @Test func aNonArrayTasksFieldDecodesAsNone() throws {
        let conversation = try PercolatorJSON.decoder().decode(Conversation.self, from: Data(#"{"items":[],"tasks":"nope"}"#.utf8))
        #expect(conversation.tasks.isEmpty)
    }
}
