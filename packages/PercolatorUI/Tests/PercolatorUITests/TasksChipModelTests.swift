import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct TasksChipModelTests {
    static func task(_ id: String, _ status: AgentTask.Status) -> AgentTask {
        AgentTask(id: id, kind: .command, title: id, status: status, startedAt: Date(timeIntervalSince1970: 1))
    }

    @Test func theNarrowChipShowsOnlyTheCount() {
        let running = TasksChipModel(tasks: [Self.task("a", .running), Self.task("b", .running), Self.task("c", .completed)])
        #expect(running?.shortLabel == "2 ›")
        #expect(TasksChipModel(tasks: [Self.task("a", .completed)])?.shortLabel == "View tasks ›")
    }

    @Test func noTaskEverMeansNoChip() {
        #expect(TasksChipModel(tasks: []) == nil)
    }

    @Test func runningTasksAreCountedAndFinishedOnesOfferTheList() {
        let running = TasksChipModel(tasks: [Self.task("a", .running), Self.task("b", .running), Self.task("c", .completed)])
        #expect(running?.running == 2 && running?.label == "2 running ›")
        let finished = TasksChipModel(tasks: [Self.task("a", .completed), Self.task("b", .stopped)])
        #expect(finished?.running == 0 && finished?.label == "View tasks ›")
    }

    @Test func aFailedTaskDoesNotCountAsRunning() {
        #expect(TasksChipModel(tasks: [Self.task("a", .failed)])?.label == "View tasks ›")
    }
}
