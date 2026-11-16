import Foundation
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import Testing
@testable import Percolator_Dev

@MainActor @Suite(.timeLimit(.minutes(1))) struct FooterQueueModelTests {
    static func job(_ seq: Int, _ state: SlotJobState, session: SessionID? = nil) -> SlotJob {
        SlotJob(
            id: "xcode:\(seq)", pool: "xcode", weight: 1, state: state, project: "p", worktree: "/w", sessionID: session,
            label: "build", command: "xcodebuild", enqueuedAt: Date(timeIntervalSince1970: 0)
        )
    }

    @Test func onlyARunningJobAsksBeforeItIsCancelled() {
        #expect(FooterQueueModel.asksBeforeCancelling(Self.job(1, .running)))
        #expect(!FooterQueueModel.asksBeforeCancelling(Self.job(2, .waiting)))
    }

    @Test func cancellingAWaitingJobCancelsAtOnce() async {
        let source = FakeSlotSource()
        let model = FooterQueueModel(slots: SlotQueue(source: { source }), scene: SceneModel())
        await model.requestCancel(Self.job(2, .waiting))
        #expect(source.cancelled == ["xcode:2"])
        #expect(model.stopping == nil)
    }

    @Test func cancellingARunningJobWaitsForTheConfirmation() async {
        let source = FakeSlotSource()
        let model = FooterQueueModel(slots: SlotQueue(source: { source }), scene: SceneModel())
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

    @Test func aFailedRunNextShowsTheRefusalInTheWindow() async {
        let source = FakeSlotSource()
        let failure = ProtocolError(code: .launchFailed, message: "no")
        source.fail(with: failure)
        let scene = SceneModel()
        let model = FooterQueueModel(slots: SlotQueue(source: { source }), scene: scene)
        await model.runNext(Self.job(2, .waiting, session: SessionID(host: HostID(rawValue: "h"), local: "s")))
        #expect(source.prioritized.count == 1)
        #expect(scene.errorMessage == ErrorMessage.text(for: failure))
    }

    @Test func runNextNeedsASession() async {
        let source = FakeSlotSource()
        let model = FooterQueueModel(slots: SlotQueue(source: { source }), scene: SceneModel())
        await model.runNext(Self.job(2, .waiting))
        #expect(source.prioritized.isEmpty)
    }

    @Test func reconcileKeepsAStopWhileTheJobIsStillQueued() {
        let model = FooterQueueModel(slots: SlotQueue(source: { nil }), scene: SceneModel())
        let running = Self.job(1, .running)
        model.stopping = running
        model.reconcile(snapshot: SlotSnapshot(revision: 2, pools: [], jobs: [running]), isLive: true)
        #expect(model.stopping == running)
    }

    @Test func reconcileClearsAStopWhenTheJobLeavesTheSnapshot() {
        let model = FooterQueueModel(slots: SlotQueue(source: { nil }), scene: SceneModel())
        model.stopping = Self.job(1, .running)
        model.reconcile(snapshot: SlotSnapshot(revision: 2, pools: [], jobs: [Self.job(2, .running)]), isLive: true)
        #expect(model.stopping == nil)
    }

    @Test func reconcileClearsAStopWhenTheQueueIsNotLive() {
        let model = FooterQueueModel(slots: SlotQueue(source: { nil }), scene: SceneModel())
        let running = Self.job(1, .running)
        model.stopping = running
        model.reconcile(snapshot: SlotSnapshot(revision: 2, pools: [], jobs: [running]), isLive: false)
        #expect(model.stopping == nil)
    }

    @Test func showSessionSelectsOnlyAKnownSession() {
        let scene = SceneModel()
        let model = FooterQueueModel(slots: SlotQueue(source: { nil }), scene: scene)
        let session = SessionID(host: HostID(rawValue: "h"), local: "s")
        model.showSession(of: Self.job(1, .running, session: session)) { _ in false }
        #expect(scene.selectedSessionID == nil)
        model.showSession(of: Self.job(1, .running)) { _ in true }
        #expect(scene.selectedSessionID == nil, "a job without a session selects nothing")
        model.showSession(of: Self.job(1, .running, session: session)) { $0 == session }
        #expect(scene.selectedSessionID == session)
    }
}
