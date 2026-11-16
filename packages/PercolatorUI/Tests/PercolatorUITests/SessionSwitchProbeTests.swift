import AppKit
import PercolatorClient
import PercolatorProtocol
import SwiftUI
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

    /// #743: the phases split a switch into the surface build, the transcript host and the first fill; each counts once.
    @Test func phasesOfTheOpenSwitchAreMarkedOnceInOrder() {
        let probe = SessionSwitchProbe()
        probe.begin()
        let token = probe.generation
        #expect(probe.mark(.surfaceBody, since: token))
        #expect(!probe.mark(.surfaceBody, since: token), "a second body run is not the surface being built")
        #expect(probe.mark(.transcriptMake, since: token))
        #expect(probe.mark(.transcriptFill, since: token))
        #expect(probe.marked == [.surfaceBody, .transcriptMake, .transcriptFill])
        #expect(Self.phaseNames == ["surface.body", "transcript.make", "transcript.fill"])
    }

    @Test func onlyTheOpenSwitchsOwnViewsMarkPhases() {
        let probe = SessionSwitchProbe()
        #expect(!probe.mark(.surfaceBody, since: probe.generation), "nothing open")
        let before = probe.generation
        probe.begin()
        #expect(!probe.mark(.surfaceBody, since: before), "the old session's surface re-running its body")
        #expect(probe.marked.isEmpty)
        #expect(probe.mark(.surfaceBody, since: probe.generation))
        #expect(probe.shown(since: probe.generation))
        #expect(!probe.mark(.transcriptFill, since: probe.generation), "the switch has ended")
        #expect(probe.marked == [.surfaceBody], "kept until the next switch")
        probe.begin()
        #expect(probe.marked.isEmpty, "a new switch starts with none")
    }

    /// The marker takes the generation of its first mark: a view made for the open switch marks, one made earlier doesn't.
    @Test func aMarkerBelongsToTheSwitchItFirstMarkedIn() {
        let probe = SessionSwitchProbe()
        let old = SessionSwitchMarker()
        old.mark(.surfaceBody, on: probe)
        probe.begin()
        old.mark(.surfaceBody, on: probe)
        #expect(probe.marked.isEmpty)
        let new = SessionSwitchMarker()
        new.mark(.surfaceBody, on: probe)
        #expect(probe.marked == [.surfaceBody])
    }

    @Test func theTableMarksItsMakeAndFirstFill() async {
        let probe = SessionSwitchProbe()
        probe.begin()
        let coordinator = TranscriptTableCoordinator(switchProbe: probe)
        _ = coordinator.makeScrollView()
        #expect(probe.marked == [.transcriptMake])
        coordinator.update(Self.input([]))
        #expect(probe.marked == [.transcriptMake], "an empty transcript fills nothing")
        coordinator.update(Self.input([.text(id: "a", text: "hello", isStreaming: false)]))
        #expect(probe.marked == [.transcriptMake, .transcriptFill])
        await runMainLoop(for: 0.05)
        coordinator.dismantle()
    }

    /// The representable's environment probe replaces the coordinator's default (the surface and its table mark the same one).
    @Test func theTableTakesTheEnvironmentsProbe() {
        let probe = SessionSwitchProbe()
        probe.begin()
        let coordinator = TranscriptTableCoordinator(switchProbe: SessionSwitchProbe())
        _ = coordinator.makeScrollView(switchProbe: probe)
        #expect(probe.marked == [.transcriptMake])
        coordinator.dismantle()
    }

    /// An agent surface built after the click marks `surface.body`, then its table (through `makeNSView`'s environment
    /// probe) `transcript.make` and `transcript.fill`, on the probe in its environment.
    @Test func anAgentSurfaceMadeForTheSwitchMarksEveryPhaseInOrder() async {
        let source = IncrementalTranscriptTests.Source([.user(UserMessage(id: "u", text: "go", parentToolUseID: nil))])
        let session = AgentSession(agent: IncrementalTranscriptTests.Source.agent, source: { source }, flushInterval: .zero)
        session.start()
        #expect(await waitUntil { session.phase == .live && !session.conversation.items.isEmpty })
        let probe = SessionSwitchProbe()
        probe.begin()
        let view = AgentSurfaceView(session: session, activity: AgentActivity()).environment(\.sessionSwitchProbe, probe)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view)
        window.contentView?.layoutSubtreeIfNeeded()
        #expect(await waitUntil { probe.marked.count == 3 })
        #expect(probe.marked == [.surfaceBody, .transcriptMake, .transcriptFill])
        window.close()
        await session.stop()
    }

    static let phaseNames = SessionSwitchProbe.Phase.allCases.map(\.rawValue)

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
