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
        #expect(await waitUntil { !probe.isOpen })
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

    /// ADR 0016, #794: a kept surface shown another agent marks the switch that shows it, as a new surface would; the
    /// same agent's later bodies don't take a newer switch.
    @Test func aKeptMarkerShownAnotherAgentBelongsToTheSwitchThatShowsIt() {
        let probe = SessionSwitchProbe()
        let (one, other) = (AgentID(host: HostID(rawValue: "h"), local: "a"), AgentID(host: HostID(rawValue: "h"), local: "b"))
        let marker = SessionSwitchMarker()
        marker.mark(.surfaceBody, on: probe, shown: one)
        probe.begin()
        marker.mark(.surfaceBody, on: probe, shown: one)
        #expect(probe.marked.isEmpty, "the same agent: still the earlier switch's")
        marker.mark(.surfaceBody, on: probe, shown: other)
        #expect(probe.marked == [.surfaceBody])
        probe.begin()
        marker.mark(.surfaceBody, on: probe, shown: one)
        #expect(probe.marked == [.surfaceBody], "back to the first agent: a new switch again")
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

    // MARK: The commit that carries the rows (#785)

    /// The table in a window whose content view runs `onLayout` in its layout, like the hosting view's `updateNSView`.
    final class CommitHost: NSView {
        var onLayout: (() -> Void)?

        override func layout() {
            super.layout()
            let work = onLayout
            onLayout = nil
            work?()
        }
    }

    /// Whether the switch was still open at a run-loop block queued after the update's own (the chrome refresh among them).
    @MainActor final class Sample {
        var openAfterUpdatesBlocks: Bool?

        func take(_ probe: SessionSwitchProbe) {
            RunLoop.main.perform(inModes: [.common]) { [self] in
                MainActor.assumeIsolated { openAfterUpdatesBlocks = probe.isOpen }
            }
        }
    }

    /// The probe's next-pass block, held for the test to run, and whether the update had queued none of its own yet.
    @MainActor final class HeldPass {
        var work: (@MainActor () -> Void)?
        var queuedAhead: Bool?

        func run() {
            work?()
            work = nil
        }
    }

    @MainActor struct Hosted {
        let probe = SessionSwitchProbe()
        let coordinator: TranscriptTableCoordinator
        let host = CommitHost(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        let sample = Sample()

        init() {
            probe.begin()
            coordinator = TranscriptTableCoordinator(switchProbe: probe)
            let scrollView = coordinator.makeScrollView()
            scrollView.frame = host.bounds
            host.addSubview(scrollView)
            window.isReleasedWhenClosed = false
            window.contentView = host
            CATransaction.flush()
        }

        func fill() {
            coordinator.update(SessionSwitchProbeTests.input([.text(id: "a", text: "hello", isStreaming: false)]))
            sample.take(probe)
        }

        func holdNextPass() -> HeldPass {
            let held = HeldPass()
            let before = coordinator.counters.nextTurnBlocks
            probe.onNextPass = { [coordinator] work in
                held.work = work
                held.queuedAhead = coordinator.counters.nextTurnBlocks == before
            }
            return held
        }

        func close() {
            coordinator.dismantle()
            window.close()
        }
    }

    /// The hosting view's order: the update runs in the layout of the commit that carries its frame. The switch ends
    /// with that commit, before the run-loop blocks the update queued (the chrome refresh), not a turn later.
    @Test func anUpdateInsideTheCommitEndsTheSwitchBeforeItsChromeRefresh() async {
        let hosted = Hosted()
        var ranInCommit = false
        hosted.host.onLayout = {
            hosted.fill()
            ranInCommit = true
        }
        hosted.host.needsLayout = true
        CATransaction.flush()
        #expect(ranInCommit, "the flush lays the window out")
        #expect(await waitUntil { hosted.sample.openAfterUpdatesBlocks != nil })
        #expect(hosted.sample.openAfterUpdatesBlocks == false)
        hosted.close()
    }

    /// The other order: an update before the commit ends nothing until the commit that draws its rows. The next pass's
    /// block is run by hand: suspended, another test's flush could commit this window first.
    @Test func anUpdateBeforeTheCommitEndsTheSwitchWithIt() async {
        let hosted = Hosted()
        let nextPass = hosted.holdNextPass()
        hosted.fill()
        #expect(nextPass.queuedAhead == true, "queued before the update's own run-loop blocks (the chrome refresh)")
        nextPass.run()
        #expect(hosted.probe.isOpen, "nothing is committed yet")
        CATransaction.flush()
        #expect(await waitUntil { !hosted.probe.isOpen })
        hosted.close()
    }

    /// A layout forced ahead of the commit (`layoutSubtreeIfNeeded`) has drawn nothing: the switch stays open until the commit.
    @Test func aLayoutForcedBeforeTheCommitDoesNotEndTheSwitch() async {
        let hosted = Hosted()
        let nextPass = hosted.holdNextPass()
        hosted.fill()
        hosted.window.contentView?.layoutSubtreeIfNeeded()
        nextPass.run()
        #expect(hosted.probe.isOpen, "laid out, not drawn")
        CATransaction.flush()
        #expect(await waitUntil { !hosted.probe.isOpen })
        hosted.close()
    }

    /// With the block held, the commit ends nothing inside itself; the block, run right after it, does.
    @Test func theNextPassAfterTheCommitEndsTheSwitch() {
        let hosted = Hosted()
        let nextPass = hosted.holdNextPass()
        hosted.host.onLayout = { hosted.fill() }
        hosted.host.needsLayout = true
        CATransaction.flush()
        #expect(hosted.probe.isOpen)
        nextPass.run()
        #expect(!hosted.probe.isOpen)
        hosted.close()
    }

    // MARK: A kept table shown another agent (#793)

    /// One table, two agents' layout sources.
    @MainActor struct Retargeted {
        let probe = SessionSwitchProbe()
        let coordinator: TranscriptTableCoordinator
        let stores = TranscriptLayoutStores()
        static let rows: [TranscriptRow] = [.text(id: "a", text: "hello", isStreaming: false)]

        /// Made, and showing agent `a`, before any click.
        init() {
            coordinator = TranscriptTableCoordinator(switchProbe: probe)
            _ = coordinator.makeScrollView()
            show("a", Self.rows)
        }

        func show(_ agent: String, _ rows: [TranscriptRow]) {
            let source = TranscriptLayoutSource(stores: stores, agent: AgentID(host: HostID(rawValue: "h"), local: agent))
            coordinator.update(SessionSwitchProbeTests.input(rows, layouts: source))
        }
    }

    @Test func aTableRetargetedSinceTheClickMarksItsPhasesAndEndsTheSwitch() async {
        let table = Retargeted()
        table.probe.begin()
        table.show("b", Retargeted.rows)
        #expect(table.probe.marked == [.transcriptMake, .transcriptFill])
        #expect(table.probe.isOpen, "ends once the frame is committed, not inside the update")
        #expect(await waitUntil { !table.probe.isOpen })
        // Once: the next click's switch is not this table's until it is retargeted again.
        table.probe.begin()
        table.show("b", Retargeted.rows + [.text(id: "c", text: "more", isStreaming: false)])
        #expect(await staysFalse(for: .milliseconds(50)) { !table.probe.isOpen || !table.probe.marked.isEmpty })
        table.coordinator.dismantle()
    }

    @Test func anUpdateOfTheSameAgentNeverEndsTheSwitch() async {
        let table = Retargeted()
        table.probe.begin()
        table.show("a", Retargeted.rows + [.text(id: "c", text: "more", isStreaming: false)])
        #expect(await staysFalse(for: .milliseconds(50)) { !table.probe.isOpen || !table.probe.marked.isEmpty })
        table.coordinator.dismantle()
    }

    @Test func aRetargetToAnAgentWithoutRowsEndsTheSwitchOnceRowsArrive() async {
        let table = Retargeted()
        table.probe.begin()
        table.show("b", [])
        #expect(table.probe.marked == [.transcriptMake], "an empty transcript fills nothing")
        #expect(await staysFalse(for: .milliseconds(50)) { !table.probe.isOpen })
        table.show("b", Retargeted.rows)
        #expect(table.probe.marked == [.transcriptMake, .transcriptFill])
        #expect(await waitUntil { !table.probe.isOpen })
        table.coordinator.dismantle()
    }

    static func input(_ rows: [TranscriptRow], layouts: TranscriptLayoutSource? = nil) -> TranscriptTableCoordinator.Input {
        TranscriptTableCoordinator.Input(
            rows: TranscriptRows(rows), isTurnActive: false, retry: nil, showsLoadEarlier: false, isLoadingOlder: false, loadOlder: nil,
            followRequest: 0, jumpRequest: 0, openTask: nil, taskKeys: [:], messageActionContext: MessageActionContext(),
            providerInfo: nil, linkPreviewer: nil, transcriptAttachments: nil, transcriptFiles: nil, transcriptLayouts: layouts
        )
    }
}
