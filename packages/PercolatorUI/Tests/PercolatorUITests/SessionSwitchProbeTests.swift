import AppKit
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// The session switch interval (#626): ended only by a transcript made for the open switch, once.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct SessionSwitchProbeTests {
    @Test func aTranscriptMadeForTheSwitchEndsIt() {
        let probe = SessionSwitchProbe()
        probe.begin()
        let token = probe.generation
        #expect(probe.isOpen)
        #expect(probe.shown(since: token))
        #expect(!probe.isOpen)
        #expect(!probe.shown(since: token), "a second draw ends nothing")
    }

    @Test func nothingOpenEndsNothing() {
        let probe = SessionSwitchProbe()
        #expect(!probe.shown(since: probe.generation))
        #expect(!probe.isOpen)
    }

    @Test func aTranscriptMadeBeforeTheClickDoesNotEndIt() {
        let probe = SessionSwitchProbe()
        let before = probe.generation
        probe.begin()
        #expect(!probe.shown(since: before), "the old session's transcript streaming on")
        #expect(probe.isOpen)
    }

    @Test func aNewerClickSupersedesTheOpenSwitch() {
        let probe = SessionSwitchProbe()
        probe.begin()
        let first = probe.generation
        probe.begin()
        #expect(!probe.shown(since: first), "the first switch's transcript came too late")
        #expect(probe.isOpen)
        #expect(probe.shown(since: probe.generation))
    }

    /// A session showing no transcript at first (a terminal tab, the empty state) whose transcript appears only after a tab
    /// click or the first prompt: dropped, not counted with the person's time in it.
    @Test func aSwitchShownPastTheLimitIsDropped() {
        let start = ContinuousClock.now
        var elapsed = Duration.zero
        let probe = SessionSwitchProbe(now: { start + elapsed })
        probe.begin()
        elapsed = SessionSwitchProbe.maxDuration + .milliseconds(1)
        #expect(!probe.shown(since: probe.generation))
        #expect(!probe.isOpen)
        probe.begin()
        elapsed += SessionSwitchProbe.maxDuration
        #expect(probe.shown(since: probe.generation), "exactly the limit still counts")
    }

    @Test func theTableEndsTheSwitchAfterItsFirstUpdateWithRows() async {
        let probe = SessionSwitchProbe()
        probe.begin()
        let coordinator = TranscriptTableCoordinator(switchProbe: probe)
        _ = coordinator.makeScrollView()
        coordinator.update(Self.input([]))
        await runMainLoop(for: 0.05)
        #expect(probe.isOpen, "an empty transcript has drawn nothing of the session")
        coordinator.update(Self.input([.text(id: "a", text: "hello", isStreaming: false)]))
        #expect(probe.isOpen, "ends once the frame is committed, not inside the update")
        await runMainLoop(for: 0.05)
        #expect(!probe.isOpen)
        coordinator.dismantle()
    }

    @Test func aTableMadeBeforeTheClickLeavesTheSwitchOpen() async {
        let probe = SessionSwitchProbe()
        let coordinator = TranscriptTableCoordinator(switchProbe: probe)
        _ = coordinator.makeScrollView()
        probe.begin()
        coordinator.update(Self.input([.text(id: "a", text: "hello", isStreaming: false)]))
        await runMainLoop(for: 0.05)
        #expect(probe.isOpen)
        coordinator.dismantle()
    }

    static func input(_ rows: [TranscriptRow]) -> TranscriptTableCoordinator.Input {
        TranscriptTableCoordinator.Input(
            rows: TranscriptRows(rows), isTurnActive: false, retry: nil, showsLoadEarlier: false, isLoadingOlder: false, loadOlder: nil,
            followRequest: 0, jumpRequest: 0, openTask: nil, taskKeys: [:], messageActionContext: MessageActionContext(),
            providerInfo: nil, linkPreviewer: nil, transcriptAttachments: nil, transcriptFiles: nil
        )
    }
}
