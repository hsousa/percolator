import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

private typealias F = LandingFixtures

/// #1607: a landing's details: which steps it lists, what each says and which shows first.
@Suite(.timeLimit(.minutes(1))) struct LandingStepsTests {
    private static let now = F.at.addingTimeInterval(660)

    private func steps(_ summary: LandingSummary?, parts: Set<String> = [], runsLanded: Bool = false) -> LandingSteps {
        LandingSteps(summary, parts: parts, runsLanded: runsLanded, now: Self.now)
    }

    @Test func aRunningLandingListsWhatIsStillToCome() {
        let running = F.summary(.verifying, steps: [F.step(.rebase), F.step(.checks, .running)])
        let shown = steps(running, runsLanded: true)
        #expect(shown.rows.map(\.kind) == [.rebase, .checks, .push, .landed])
        #expect(shown.rows.map(\.state) == [.passed, .running, .pending, .pending] && shown.rows.map(\.time) == ["2 s", "11 min", nil, nil])
        #expect(shown.first == .checks && shown.rows[1].accessibilityLabel == "Checks, Running, 11 min" && LandingSteps.ticks(running))
        #expect(steps(running).rows.map(\.kind) == [.rebase, .checks, .push])
        #expect(LandingSteps.headline(running, now: Self.now) == "Landing on main · 11 min")
    }

    @Test func theStepThatNeedsALookShowsFirst() {
        #expect(steps(F.summary(.returned, steps: [F.step(.rebase), F.step(.setup, .failed), F.step(.checks, .stopped)])).first == .setup)
        #expect(steps(F.landed).first == .checks)
        #expect(steps(F.summary(.landed, steps: [F.step(.rebase), F.step(.push)])).first == .push)
        #expect(steps(F.summary(.rebasing)).first == .checks && steps(nil).first == nil && !LandingSteps.ticks(nil))
    }

    /// An older daemon sends logs only.
    @Test func logsAloneListTheirSteps() {
        let shown = steps(nil, parts: ["verify", "setup", "landed", "other"])
        #expect(shown.rows.map(\.kind) == [.setup, .checks, .landed] && shown.rows.allSatisfy { $0.state == .unknown && $0.time == nil })
        #expect(steps(F.landed, parts: ["setup"]).rows.map(\.kind) == [.rebase, .checks, .push], "the summary knows better")
    }

    @Test func buildsSayTheirPlaceOrTime() {
        typealias Build = LandingSummary.Build
        let summary = F.summary(.verifying, builds: [
            Build(id: "1", step: .checks, label: "a", state: .waiting, position: 2), Build(id: "2", step: .checks, label: "b", state: .waiting),
            Build(id: "3", step: .checks, label: "c", state: .running, startedAt: F.at), Build(id: "4", step: .checks, label: "d", state: .failed, seconds: 61),
            Build(id: "5", step: .setup, label: "e", state: .passed), Build(id: "6", step: .checks, label: "f", state: .ended),
        ])
        let builds = LandingSteps.builds(of: .checks, in: summary, now: Self.now)
        #expect(builds.map(\.time) == ["2nd in line", "Waiting", "11 min", "1 min", nil])
        #expect(builds.map(\.accessibilityLabel) == ["a, 2nd in line", "b, Waiting", "c, Running, 11 min", "d, Failed, 1 min", "f, Ended"])
        #expect(LandingSteps.builds(of: .setup, in: summary, now: Self.now).map(\.accessibilityLabel) == ["e, Passed"])
        #expect(LandingSteps.builds(of: .push, in: nil, now: Self.now).isEmpty)
    }

    /// #1615: a failure whose tests run again, or passed then, says so in words.
    @Test func aFailedBuildSaysWhatItsSecondRunDid() {
        typealias Build = LandingSummary.Build
        func build(_ id: String, _ state: Build.State, rerun: SlotRerun? = nil, of first: String? = nil) -> Build {
            Build(id: id, step: .checks, label: id, state: state, startedAt: F.at, seconds: state == .running ? nil : 61, rerun: rerun, rerunOf: first)
        }
        let summary = F.summary(.verifying, builds: [
            build("a", .failed), build("b", .failed, rerun: .running), build("c", .failed, rerun: .passed), build("d", .running, of: "b"),
            build("e", .passed, of: "c"), build("f", .failed, of: "a"),
        ])
        #expect(LandingSteps.builds(of: .checks, in: summary, now: Self.now).map(\.accessibilityLabel) == [
            "a, Failed, 1 min", "b, Failed, running again, 1 min", "c, Passed on second run, 1 min", "d, Second run, Running, 11 min",
            "e, Second run, Passed, 1 min", "f, Second run, Failed, 1 min",
        ])
        let builds = LandingSteps.builds(of: .checks, in: summary, now: Self.now)
        #expect(builds.map(\.isFailure) == [true, false, false, false, false, true])
        #expect(builds.map(\.note) == [nil, "Failed, running again", "Passed on second run", "Second run", "Second run", "Second run"])
        #expect(Set(builds.prefix(3).map(\.symbol)).count == 3)
    }

    @Test func theHeadlineSaysWhereItStands() {
        func headline(_ state: QueuedLanding.State?, entry: String? = "a", branch: String? = "main") -> String? {
            LandingSteps.headline(F.summary(state, entry: entry, branch: branch), now: Self.now)
        }
        #expect([.waiting, .pushing, .landed, .returned, .removed].map { headline($0) }
            == ["Will land on main", "Landing on main", "Landed on main", "Came back from the merge queue", "Removed from the merge queue"])
        // A push without an answer in a paused queue: nothing runs.
        #expect(LandingSteps.headline(F.summary(.pushing, steps: [F.step(.push, .stopped)]), now: Self.now) == "Landing on main")
        #expect([.waiting, .pushing, .landed].map { headline($0, branch: nil) } == ["Will land", "Landing", "Landed"])
        #expect(headline(nil) == nil && headline(nil, entry: nil) == "The checks on their own, without new work")
    }

    @Test func aStepWithoutOutputSaysWhy() {
        func words(_ step: LandingSummary.Step?, gone: Bool = false, log: Bool = false) -> String {
            LandingWords.noOutput(step, isGone: gone, hasLog: log, now: Self.now)
        }
        let kept = "The log is no longer kept.", silent = "This step printed nothing."
        #expect(words(nil) == "No Output" && words(nil, gone: true) == kept)
        #expect(words(F.step(.rebase)) == silent && words(F.step(.checks, command: "make")) == kept)
        #expect(words(F.step(.checks, command: "make"), log: true) == silent && words(F.step(.push), gone: true) == kept)
        #expect(words(F.step(.checks, .running)) == "Nothing printed so far.")
        var passed = F.step(.checks, .skipped, skip: .passedBefore)
        #expect(words(passed) == "This work already passed the same checks.")
        passed.passedAt = Self.now.addingTimeInterval(-2_400)
        #expect(words(passed) == "This work already passed the same checks 40 min ago.")
        #expect(words(F.step(.checks, .skipped, skip: .verifiedByAgent)) == "The agent said it had already run the checks on exactly this work.")
        #expect(words(F.step(.checks, .skipped, skip: .noChecks)) == "This project has no checks to run before landing.")
        #expect(words(F.step(.checks, .skipped)) == "This step was skipped.")
        #expect(LandingWords.lastOutput(F.at.addingTimeInterval(240), now: Self.now) == "Last output 7 min ago")
        #expect([1, 2].map { LandingWords.newCommits($0, branch: "main") } == ["1 new commit on main", "2 new commits on main"])
        #expect([1, 2].map { LandingWords.newCommits($0, branch: nil) } == ["1 new commit", "2 new commits"])
    }
}

/// #1607: the card's own copy stands in for a landing the host no longer has.
@MainActor @Suite(.timeLimit(.minutes(1))) struct LandingDetailsModelTests {
    private final class Host { var answer: Result<MergeQueueLog, any Error> = .failure(ProtocolError(code: .notFound, message: "gone")) }

    private func model(_ host: Host, summary: LandingSummary?) -> MergeQueueLogModel {
        let request = summary.map { MergeQueueLogRequest($0, title: "t") } ?? MergeQueueLogRequest(project: MergeQueueFixtures.project, entry: "a", title: "t")
        return MergeQueueLogModel(request: request, clock: ManualClock(), next: { nil }) { try host.answer.get() }
    }

    @Test func aForgottenLandingShowsWhatItsCardKnows() async {
        let host = Host(), model = model(host, summary: F.landed)
        #expect(model.summary == F.landed && model.request.entry == "a" && !model.isGone)
        await model.follow()
        #expect(model.isGone && model.error == nil && model.summary == F.landed)
        let bare = self.model(host, summary: nil)
        await bare.follow()
        #expect(!bare.isGone && bare.error != nil)
    }

    @Test func theHostsAnswerReplacesTheCardsCopy() async {
        let host = Host(), model = model(host, summary: F.landed)
        let newer = F.summary(.landed, steps: [F.step(.landed, .running)])
        host.answer = .success(MergeQueueLog(parts: [], summary: newer))
        await model.follow()
        #expect(model.summary == newer && model.parts == [] && !model.isGone)
        host.answer = .success(MergeQueueLog(parts: []))
        await model.follow()
        #expect(model.summary == newer, "an older daemon's answer has none")
        host.answer = .failure(ClientError.connectionClosed)
        await model.follow()
        #expect(!model.isGone && model.error == nil)
    }
}
