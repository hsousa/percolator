import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// The queue's Run Next / Cancel / Stop actions both apps share (#708; the Mac footer's since #746).
@MainActor @Suite(.timeLimit(.minutes(1))) struct SlotQueueActionsTests {
    static func job(_ seq: Int, _ state: SlotJobState, session: SessionID? = nil) -> SlotJob {
        SlotJob(
            id: "xcode:\(seq)", pool: "xcode", weight: 1, state: state, project: "p", worktree: "/w", sessionID: session,
            label: "build", command: "xcodebuild", enqueuedAt: Date(timeIntervalSince1970: 0)
        )
    }

    static let session = SessionID(host: HostID(rawValue: "h"), local: "s")

    @Test func onlyARunningJobAsksBeforeItIsCancelled() {
        #expect(SlotQueueActions.asksBeforeCancelling(Self.job(1, .running)))
        #expect(!SlotQueueActions.asksBeforeCancelling(Self.job(2, .waiting)))
    }

    @Test func cancellingAWaitingJobCancelsAtOnce() async {
        let source = FakeSlotSource()
        let model = SlotQueueActions(slots: SlotQueue(source: { source }), onError: { _ in })
        await model.requestCancel(Self.job(2, .waiting))
        #expect(source.cancelled == ["xcode:2"])
        #expect(model.stopping == nil)
    }

    @Test func cancellingARunningJobWaitsForTheConfirmation() async {
        let source = FakeSlotSource()
        let model = SlotQueueActions(slots: SlotQueue(source: { source }), onError: { _ in })
        let running = Self.job(1, .running)
        await model.requestCancel(running)
        #expect(model.stopping == running)
        #expect(source.cancelled.isEmpty)
        // SwiftUI clears the dialog's item when it dismisses, before the button's task runs: the job comes from the dialog.
        model.stopping = nil
        await model.confirmStop(running)
        #expect(source.cancelled == ["xcode:1"])
        #expect(model.stopping == nil)
    }

    @Test func aRefusalGoesToOnError() async {
        let source = FakeSlotSource()
        let failure = ProtocolError(code: .launchFailed, message: "no")
        source.fail(with: failure)
        var errors: [String] = []
        let model = SlotQueueActions(slots: SlotQueue(source: { source }), onError: { errors.append($0) })
        await model.runNext(Self.job(2, .waiting, session: Self.session))
        #expect(source.prioritized == [Self.session])
        await model.requestCancel(Self.job(3, .waiting))
        #expect(errors == [ErrorMessage.text(for: failure), ErrorMessage.text(for: failure)])
    }

    @Test func runNextNeedsASession() async {
        let source = FakeSlotSource()
        let model = SlotQueueActions(slots: SlotQueue(source: { source }), onError: { _ in })
        await model.runNext(Self.job(2, .waiting))
        #expect(source.prioritized.isEmpty)
    }

    @Test func reconcileKeepsAStopWhileTheJobIsStillQueued() {
        let model = SlotQueueActions(slots: SlotQueue(source: { nil }), onError: { _ in })
        let running = Self.job(1, .running)
        model.stopping = running
        model.reconcile(snapshot: SlotSnapshot(revision: 2, pools: [], jobs: [running]), isLive: true)
        #expect(model.stopping == running)
    }

    @Test func reconcileClearsAStopWhenTheJobLeavesTheSnapshot() {
        let model = SlotQueueActions(slots: SlotQueue(source: { nil }), onError: { _ in })
        model.stopping = Self.job(1, .running)
        model.reconcile(snapshot: SlotSnapshot(revision: 2, pools: [], jobs: [Self.job(2, .running)]), isLive: true)
        #expect(model.stopping == nil)
    }

    @Test func reconcileClearsAStopWhenTheQueueIsNotLive() {
        let model = SlotQueueActions(slots: SlotQueue(source: { nil }), onError: { _ in })
        let running = Self.job(1, .running)
        model.stopping = running
        model.reconcile(snapshot: SlotSnapshot(revision: 2, pools: [], jobs: [running]), isLive: false)
        #expect(model.stopping == nil)
    }

    // MARK: A job screen's actions (#708)

    @Test func aRunningJobOffersStopAndItsSession() {
        let actions = SlotJobActions(job: Self.job(1, .running, session: Self.session), isLive: true, sessionKnown: true)
        #expect(actions.cancel == .stop)
        #expect(!actions.runNext)
        #expect(actions.showSession == Self.session)
        #expect(!actions.isEmpty)
    }

    @Test func aWaitingJobOffersRunNextAndRemove() {
        let actions = SlotJobActions(job: Self.job(2, .waiting, session: Self.session), isLive: true, sessionKnown: true)
        #expect(actions.cancel == .remove)
        #expect(actions.runNext)
    }

    @Test func runNextNeedsTheJobsSession() {
        let actions = SlotJobActions(job: Self.job(2, .waiting), isLive: true, sessionKnown: false)
        #expect(!actions.runNext, "Run Next prioritizes a session: a job without one has none to run next")
        #expect(actions.cancel == .remove)
        #expect(actions.showSession == nil)
    }

    @Test func anUnknownSessionIsNotShown() {
        let actions = SlotJobActions(job: Self.job(1, .running, session: Self.session), isLive: true, sessionKnown: false)
        #expect(actions.showSession == nil)
    }

    @Test func showSessionTargetsOnlyAKnownSession() {
        let job = Self.job(1, .running, session: Self.session)
        #expect(SlotQueueActions.shownSession(job) { $0 == Self.session } == Self.session)
        #expect(SlotQueueActions.shownSession(job) { _ in false } == nil, "archived or removed by another client")
        #expect(SlotQueueActions.shownSession(Self.job(2, .running)) { _ in true } == nil, "a CLI run without a session")
    }

    @Test func aJobOutOfTheQueueOrAnOfflineQueueOffersNothing() {
        #expect(SlotJobActions(job: nil, isLive: true, sessionKnown: true).isEmpty, "a finished run or a recent one")
        #expect(SlotJobActions(job: Self.job(1, .running, session: Self.session), isLive: false, sessionKnown: true).isEmpty)
    }

    @Test func cancelTitlesSayWhatHappens() {
        #expect(SlotJobActions.Cancel.stop.title == "Stop")
        #expect(SlotJobActions.Cancel.remove.title == "Remove")
    }

    // MARK: Badge (#708)

    @Test func theBadgeCountsRunningAndWaitingJobs() {
        #expect(SlotQueueSummary(snapshot: .empty).badgeCount == 0)
        let snapshot = SlotSnapshot(revision: 1, pools: [], jobs: [Self.job(1, .running), Self.job(2, .waiting), Self.job(3, .waiting)])
        #expect(SlotQueueSummary(snapshot: snapshot).badgeCount == 3)
    }
}
