import Foundation
import PercolatorClient
@testable import PercolatorCore
import PercolatorProtocol
@testable import PercolatorUIHarnessKit
import Testing

/// `FixtureSpec.queuedSession` (#1593): the session's agent submits its commit to a queue that pushes to a bare folder in the
/// fixture's home; nothing runs before the approval, a new proposal replaces the question, and the finished check lands it.
@Suite(.timeLimit(.minutes(2))) struct FixtureMergeQueueTests {
    @Test func theSessionsWorkWaitsForTheApprovalThenLandsOnTheBareRemote() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let fleet = try FixtureFleetTests.fleet(root: temp.url)
        let info = try await fleet.start(FixtureSpec(project: "app", sessions: ["main", "feature"], fakeClaudeTurn: .text, queuedSession: "feature"))
        // Stopped however the checks end: no daemon outlives the test.
        let checks: Result<Void, any Error>
        do {
            try await Self.check(info, in: fleet)
            checks = .success(())
        } catch {
            checks = .failure(error)
        }
        #expect(await fleet.stop(info.id))
        try checks.get()
    }

    private static func check(_ info: FixtureInfo, in fleet: FixtureFleet) async throws {
        let first = try await state(info, in: fleet) { $0.asked != nil }
        #expect(first.queued == "waiting" && first.approved == nil && !first.isOnRemote)
        #expect(first.asked?.contains("merge-queue-go") == true)
        let command = try #require(first.asked)
        _ = try await fleet.mergeQueue(info.id, FixtureQueueStep(propose: "true"))
        #expect(try await state(info, in: fleet) { $0.asked == "true" }.approved == nil)
        _ = try await fleet.mergeQueue(info.id, FixtureQueueStep(propose: command))
        _ = try await state(info, in: fleet) { $0.asked == command }

        let daemon = try #require(await fleet.daemon(info.id))
        let (client, welcome) = try await DaemonClient.connect(socketPath: await daemon.socket, clientKind: .test)
        // An early exit leaves it open: the fixture's stop ends its daemon, and the link with it.
        let queue = try #require(welcome.snapshot.mergeQueues.first)
        let request = try #require(queue.request)
        let allow = MergeQueueConsentAnswerParams(projectID: queue.projectID, requestID: request.id, allow: true, verify: command)
        let answer = try await client.request(.mergeQueueAnswerConsent(allow))
        await client.close()
        guard case .accepted = answer else {
            Issue.record("the approval was refused: \(answer)")
            return
        }
        _ = try await fleet.mergeQueue(info.id, FixtureQueueStep(finish: true))
        _ = try await state(info, in: fleet) { $0.approved == command }
        let landed = try await state(info, in: fleet) { $0.finished != nil }
        #expect(landed.finished == "landed" && landed.isOnRemote && landed.pause == nil)
        #expect(try await fleet.mergeQueue("nope", FixtureQueueStep()) == nil)
    }

    /// The queue is published a moment after it changed. The suite's limit ends a wait for what never comes.
    private static func state(
        _ info: FixtureInfo, in fleet: FixtureFleet, _ isReached: (FixtureQueueState) -> Bool
    ) async throws -> FixtureQueueState {
        while true {
            if let state = try await fleet.mergeQueue(info.id, FixtureQueueStep()), isReached(state) { return state }
            try await Task.sleep(for: .milliseconds(100))
        }
    }
}

/// The spec's queued session is one whose agent can submit.
@Suite(.timeLimit(.minutes(1))) struct FixtureQueuedSessionSpecTests {
    @Test func aQueuedSessionIsALaterLiveOneWithAnAgentTurn() {
        func problem(_ sessions: [String] = ["main", "a"], archived: [String] = [], turn: FixtureSpec.FakeTurn? = .text, program: String? = nil) -> String? {
            FixtureSpec(sessions: sessions, archived: archived, fakeClaudeTurn: turn, terminalProgram: program, queuedSession: "a").problem
        }
        #expect(problem() == nil)
        #expect(problem(["main"]) != nil && problem(archived: ["a"]) != nil && problem(turn: nil) != nil && problem(program: "vim") != nil)
        #expect(problem(["a"]) != nil, "the root session works on main")
    }
}
