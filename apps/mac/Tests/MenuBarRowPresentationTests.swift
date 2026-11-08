import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import Percolator_Dev

@Suite(.timeLimit(.minutes(1))) struct MenuBarRowPresentationTests {
    private let now = Date(timeIntervalSince1970: 10_000)

    private func approval(_ tool: String) -> PendingRequestSummary {
        PendingRequestSummary(requestID: "r", kind: .approval, tool: tool)
    }

    private static let host = HostID(rawValue: "mac")
    private static let project = Project(id: ProjectID(host: host, local: "p"), name: "demo", path: "/demo", isGitRepository: true)

    private static func row(
        status: SessionStatus, pending: PendingRequestSummary? = nil, runningTasks: Int? = nil, turnStartedAt: Date? = nil
    ) throws -> SidebarModel.Row {
        var agent = Agent(id: AgentID(host: host, local: "a"), conversationID: "c", previousConversationIDs: [])
        agent.pendingRequest = pending
        agent.runningTasks = runningTasks
        agent.turnStartedAt = turnStartedAt
        let session = Session(
            id: SessionID(host: host, local: "s"), projectID: project.id, name: "s", workspace: .root,
            status: status, agents: [agent], createdAt: Date(timeIntervalSince1970: 0),
            lastActivityAt: Date(timeIntervalSince1970: 0))
        let model = SidebarModel(projects: [project], sessions: [session])
        return try #require(model.sections.flatMap(\.rows).first)
    }

    @Test func aWaitingSidebarRowForwardsItsPendingRequest() throws {
        let row = try Self.row(status: .waiting, pending: approval("Edit"), turnStartedAt: now - 90)
        let presentation = MenuBarRowPresentation(row: row, now: now)
        #expect(presentation.status == .waiting)
        #expect(presentation.meta == "Approve Edit")
    }

    @Test func aRunningSidebarRowForwardsItsTurnStartAndTasks() throws {
        let row = try Self.row(status: .running, runningTasks: 2, turnStartedAt: now - 185)
        let presentation = MenuBarRowPresentation(row: row, now: now)
        #expect(presentation.status == .running)
        #expect(presentation.meta == "3m · 2 tasks")
    }

    @Test func waitingOnAnApprovalNamesTheTool() {
        let row = MenuBarRowPresentation(
            status: .waiting, pending: approval("Bash"), runningTasks: 0, turnStartedAt: now - 60, now: now)
        #expect(row.meta == "Approve Bash")
    }

    @Test func waitingOnAQuestionSaysQuestion() {
        let question = PendingRequestSummary(requestID: "q", kind: .question, tool: "AskUserQuestion")
        let row = MenuBarRowPresentation(
            status: .waiting, pending: question, runningTasks: 0, turnStartedAt: nil, now: now)
        #expect(row.meta == "Question")
    }

    @Test func waitingWithoutAPendingRequestSaysWaitingForYou() {
        let row = MenuBarRowPresentation(
            status: .waiting, pending: nil, runningTasks: 0, turnStartedAt: nil, now: now)
        #expect(row.meta == "Waiting for you")
    }

    @Test func runningShowsElapsedAndTasks() {
        let row = MenuBarRowPresentation(
            status: .running, pending: nil, runningTasks: 2, turnStartedAt: now - 185, now: now)
        #expect(row.meta == "3m · 2 tasks")
    }

    @Test func oneTaskIsSingular() {
        let row = MenuBarRowPresentation(
            status: .running, pending: nil, runningTasks: 1, turnStartedAt: now - 12, now: now)
        #expect(row.meta == "12s · 1 task")
    }

    @Test func runningWithNothingToShowSaysRunning() {
        let row = MenuBarRowPresentation(
            status: .running, pending: nil, runningTasks: 0, turnStartedAt: nil, now: now)
        #expect(row.meta == "Running")
    }

    @Test func runningWithOnlyTasksOmitsElapsed() {
        let row = MenuBarRowPresentation(
            status: .running, pending: nil, runningTasks: 3, turnStartedAt: nil, now: now)
        #expect(row.meta == "3 tasks")
    }

    @Test func elapsedFormats() {
        #expect(MenuBarRowPresentation.elapsed(0) == "0s")
        #expect(MenuBarRowPresentation.elapsed(59) == "59s")
        #expect(MenuBarRowPresentation.elapsed(60) == "1m")
        #expect(MenuBarRowPresentation.elapsed(3599) == "59m")
        #expect(MenuBarRowPresentation.elapsed(3900) == "1h 5m")
        #expect(MenuBarRowPresentation.elapsed(-5) == "0s")
        #expect(MenuBarRowPresentation.elapsed(3600) == "1h 0m")
        #expect(MenuBarRowPresentation.elapsed(7260) == "2h 1m")
    }

    @Test func aWaitingRowIgnoresRunningTasksAndTurnStart() {
        let row = MenuBarRowPresentation(
            status: .waiting, pending: nil, runningTasks: 3, turnStartedAt: now - 90, now: now)
        #expect(row.meta == "Waiting for you")
    }

    @Test func aRunningSidebarRowMapsToRunning() throws {
        let row = try Self.row(status: .running)
        #expect(row.badge == .running)
        #expect(MenuBarRowPresentation(row: row, now: now).status == .running)
    }

    @Test func aTurnStartInTheFutureClampsToZero() {
        let row = MenuBarRowPresentation(
            status: .running, pending: nil, runningTasks: 0, turnStartedAt: now + 30, now: now)
        #expect(row.meta == "0s")
    }

    @Test func theAccessibilityLabelHasNameStateAndMeta() {
        let waiting = MenuBarRowPresentation(
            status: .waiting, pending: approval("Bash"), runningTasks: 0, turnStartedAt: nil, now: now)
        #expect(waiting.accessibilityLabel(name: "demo · fix") == "demo · fix, waiting, Approve Bash")
        let running = MenuBarRowPresentation(
            status: .running, pending: nil, runningTasks: 1, turnStartedAt: now - 12, now: now)
        #expect(running.accessibilityLabel(name: "demo · Home") == "demo · Home, running, 12s · 1 task")
    }
}
