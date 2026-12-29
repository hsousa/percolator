import CoreGraphics
import Foundation
import Observation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// A `SimulatorNotesSource` showing a scripted screen; it records what it was asked.
@MainActor @Observable
final class FakeSimulatorNotesSource: SimulatorNotesSource {
    var sessions: [SessionID: Session] = [:]
    var linkGeneration = 0
    @ObservationIgnored var tree = SimulatorNotesModelTests.tree()
    @ObservationIgnored var treeError: (any Error)?
    @ObservationIgnored var stored: [PromptNote] = []
    @ObservationIgnored private(set) var reads: [String] = []
    /// How often the notes were listed.
    @ObservationIgnored private(set) var lists = 0
    @ObservationIgnored private(set) var adds: [SimulatorNoteAddParams] = []
    @ObservationIgnored private(set) var calls: [String] = []
    @ObservationIgnored private var streams: [AsyncStream<SimulatorNotes>.Continuation] = []

    func session(_ id: SessionID) -> Session? { sessions[id] }

    func simulatorUITree(_ device: SimulatorDeviceParams) async throws -> SimulatorUITree {
        reads.append(device.udid)
        if let treeError { throw treeError }
        return tree
    }

    func simulatorNotesEvents(for tab: SimulatorTabID) -> AsyncStream<SimulatorNotes> {
        let (stream, continuation) = AsyncStream.makeStream(of: SimulatorNotes.self, bufferingPolicy: .bufferingNewest(1))
        streams.append(continuation)
        return stream
    }

    func publish() {
        for stream in streams {
            stream.yield(SimulatorNotes(sessionID: sessions.keys.first!, tabID: SimulatorNotesModelTests.tab, notes: stored))
        }
    }

    func simulatorNotes(of target: SimulatorNotesTarget) async throws -> SimulatorNotes {
        lists += 1
        return SimulatorNotes(sessionID: target.sessionID, tabID: target.tabID, notes: stored)
    }

    func addSimulatorNote(_ params: SimulatorNoteAddParams) async throws -> PromptNote {
        adds.append(params)
        let control = params.control.flatMap { tree.follow($0) } ?? tree.control(atX: params.x, y: params.y) ?? tree.spot(atX: params.x, y: params.y)
        let note = SimulatorNotesModelTests.note("n\(adds.count)", control, on: params.udid, mark: tree.mark(of: control))
        stored.append(note)
        publish()
        return note
    }

    func editSimulatorNote(_ params: SimulatorNoteEditParams) async throws { calls.append("edit \(params.id)=\(params.text)") }
    func removeSimulatorNote(_ target: SimulatorNoteTarget) async throws { calls.append("remove \(target.id)") }
    func setSimulatorNotesAgent(_ params: SimulatorNoteAgentParams) async throws { calls.append("agent \(params.agentID?.local ?? "none")") }
    func sendSimulatorNotes(_ params: SimulatorNoteSendParams) async throws { calls.append("send \(params.message ?? "")") }

    func show(_ udid: String?) {
        for id in Array(sessions.keys) { sessions[id]?.simulatorTabs?[0].udid = udid }
    }
}

/// Notes mode on an app in a simulator (#1648). What it shares with pages is `BrowserNotesModelTests`'.
@MainActor @Suite(.timeLimit(.minutes(1))) struct SimulatorNotesModelTests {
    nonisolated static let tab = SimulatorTabID(host: Fixtures.host, local: "m")
    nonisolated static let agent = AgentID(host: Fixtures.host, local: "a")

    nonisolated static func element(_ role: String, _ label: String, _ x: Double, _ y: Double, _ w: Double, _ h: Double) -> SimulatorUIElement {
        SimulatorUIElement(role: role, label: label, x: x, y: y, w: w, h: h, enabled: true)
    }
    /// A row holding a button; nothing below y 0.5.
    nonisolated static func tree(y: Double = 0) -> SimulatorUITree {
        SimulatorUITree(
            width: 400, height: 800, elements: [element("Group", "Row", 0, y, 1, 0.2), element("Button", "Buy", 0.1, y + 0.05, 0.3, 0.1)], app: "Shop")
    }
    nonisolated static func note(_ id: String, _ control: AppControl, on udid: String = "U", mark: String? = nil) -> PromptNote {
        PromptNote(id: id, text: "", target: .control(control), screen: DeviceScreen(udid: udid, name: "d", width: 400, height: 800, mark: mark))
    }

    struct Rig {
        let model: TabNotesModel
        let source: FakeSimulatorNotesSource
        let clock: ManualClock

        @MainActor var label: String? { if case .control(let control) = model.candidate { control.label } else { nil } }
        @MainActor func pin(_ id: String) -> CGRect? { model.pins[id]?.frame }
    }

    private func rig(stored: [PromptNote] = []) async -> Rig {
        let source = FakeSimulatorNotesSource()
        var session = Fixtures.session("main", in: Fixtures.project())
        session.agents = [Agent(id: Self.agent, conversationID: nil, previousConversationIDs: [])]
        session.simulatorTabs = [SimulatorTab(id: Self.tab, udid: "U")]
        source.sessions = [session.id: session]
        source.stored = stored
        let clock = ManualClock()
        let model = TabNotesModel(key: SimulatorTabKey(session: session.id, tab: Self.tab), source: source, clock: clock)
        model.activate()
        model.setShown(true)
        // The list's answer asks for another look: settled is once it came and the model pauses, not after the first look.
        #expect(await waitFor { source.lists == 1 && clock.sleeperCount == 1 })
        #expect(!source.reads.isEmpty && model.notes.count == stored.count)
        return Rig(model: model, source: source, clock: clock)
    }

    /// Lets the next look at the screen happen.
    private func look(_ rig: Rig) async {
        _ = await waitFor { rig.clock.sleeperCount > 0 }
        let before = rig.source.reads.count
        rig.clock.advance(by: TabNotesModel.idlePause)
        #expect(await waitFor { rig.source.reads.count > before })
    }

    @Test func thePointerHighlightsWithoutAskingAgain() async {
        let rig = await rig()
        let reads = rig.source.reads.count
        rig.model.pointerMoved(to: CGPoint(x: 0.2, y: 0.1))
        #expect(await waitFor { rig.label == "Buy" })
        rig.model.pointerMoved(to: CGPoint(x: 0.9, y: 0.1))
        #expect(await waitFor { rig.label == "Row" })
        // Nothing the app names: a click there still takes a note, but nothing is highlighted.
        rig.model.pointerMoved(to: CGPoint(x: 0.5, y: 0.9))
        #expect(await waitFor { rig.model.candidate == nil })
        #expect(rig.source.reads.count == reads)
        #expect(rig.model.isOnApp)
    }

    @Test func theKeysStepOutAndIn() async {
        let rig = await rig()
        rig.model.pointerMoved(to: CGPoint(x: 0.2, y: 0.1))
        #expect(await waitFor { rig.label == "Buy" })
        rig.model.move(.parent)
        #expect(await waitFor { rig.label == "Row" })
        rig.model.move(.child)
        #expect(await waitFor { rig.label == "Buy" })
        rig.model.move(.parent)
        #expect(await waitFor { rig.label == "Row" })
        rig.model.addCandidate()
        #expect(await waitFor { rig.model.editing?.id == "n1" })
        #expect(rig.source.adds.first?.control?.label == "Row" && rig.source.adds.first?.udid == "U")
    }

    @Test func aClickOnNothingNotesTheSpot() async {
        let rig = await rig()
        rig.model.click(at: CGPoint(x: 0.5, y: 0.9))
        #expect(await waitFor { rig.model.editing?.id == "n1" })
        #expect(rig.source.adds.first?.control == nil)
        #expect(rig.pin("n1") == CGRect(x: 0.5, y: 0.9, width: 0, height: 0))
    }

    /// A finger sees what it takes first, also where there is nothing.
    @Test func aTapTakesASpotAndASecondOneAddsIt() async {
        let rig = await rig()
        rig.model.tap(at: CGPoint(x: 0.5, y: 0.9))
        #expect(await waitFor { rig.model.isTapped })
        #expect(rig.model.candidate == .control(.spot(x: 0.5, y: 0.9, app: "Shop")))
        rig.model.tap(at: CGPoint(x: 0.51, y: 0.9))
        #expect(await waitFor { rig.source.adds.count == 1 })
        #expect(rig.source.adds.first.map { CGPoint(x: $0.x, y: $0.y) } == CGPoint(x: 0.5, y: 0.9))
    }

    /// The tap takes what is on the screen now, not what the last look saw.
    @Test func aTapReadsTheScreenAnew() async {
        let rig = await rig()
        rig.source.tree = Self.tree(y: 0.5)
        rig.model.tap(at: CGPoint(x: 0.2, y: 0.6))
        #expect(await waitFor { rig.label == "Buy" })
    }

    @Test func pinsFollowTheirControlsAndGoWithThem() async throws {
        let screen = Self.tree()
        let buy = try #require(screen.control(atX: 0.2, y: 0.1))
        let elsewhere = Self.note("other", buy, on: "V")
        let rig = await rig(stored: [Self.note("buy", buy), Self.note("spot", screen.spot(atX: 0.5, y: 0.9), mark: screen.mark), elsewhere])
        #expect(await waitFor { rig.pin("buy") != nil && rig.pin("spot") != nil })
        #expect(rig.model.notesHere.map(\.id) == ["buy", "spot"] && rig.pin("other") == nil)
        rig.source.tree = Self.tree(y: 0.5)
        await look(rig)
        #expect(await waitFor { rig.pin("buy")?.minY == 0.55 && rig.pin("spot") == nil })
        rig.source.tree = SimulatorUITree(width: 400, height: 800, elements: [], app: "Shop")
        await look(rig)
        #expect(await waitFor { rig.pin("buy") == nil })
        rig.source.tree = screen
        await look(rig)
        #expect(await waitFor { rig.pin("buy")?.minY == 0.05 && rig.pin("spot") != nil })
    }

    /// The other row's button may lie where this one's was: its pin waits for the screen it was taken on.
    @Test func aPinNeverMovesToALookalike() async throws {
        func rows(_ places: Double...) -> SimulatorUITree {
            SimulatorUITree(width: 400, height: 800, elements: places.map { Self.element("Button", "Follow", 0, $0, 1, 0.1) }, app: "Shop")
        }
        let both = rows(0.1, 0.2), first = try #require(both.control(atX: 0.5, y: 0.15))
        let rig = await rig(stored: [Self.note("n", first, mark: both.mark(of: first)), Self.note("other", first, on: "V")])
        #expect(rig.pin("n") == nil)
        for (screen, isShown) in [(both, true), (rows(0.1), false), (both, true), (rows(0, 0.1), false)] {
            rig.source.tree = screen
            await look(rig)
            #expect(await waitFor { (rig.pin("n") != nil) == isShown })
        }
    }

    /// Each look reads the whole screen and holds up the device's touches: none until the app rests.
    @Test func aScrollIsLookedAtOnceItRests() async {
        let rig = await rig()
        let reads = rig.source.reads.count
        for _ in 0..<5 {
            rig.model.contentMoved()
            await rig.clock.waitForSleeper(dueWithin: TabNotesModel.restPause)
            rig.model.contentMoved()
            rig.clock.advance(by: TabNotesModel.restPause)
        }
        await rig.clock.waitForSleeper(dueWithin: TabNotesModel.restPause)
        #expect(rig.source.reads.count == reads)
        rig.clock.advance(by: TabNotesModel.restPause)
        #expect(await waitFor { rig.source.reads.count == reads + 1 })
    }

    /// Couldn't look: nothing says it is gone.
    @Test func aFailedLookKeepsThePins() async throws {
        let rig = await rig(stored: [Self.note("buy", try #require(Self.tree().control(atX: 0.2, y: 0.1)))])
        #expect(await waitFor { rig.pin("buy") != nil })
        rig.source.treeError = ProtocolError(code: .simulatorUnavailable, message: "busy")
        await look(rig)
        await look(rig)
        #expect(rig.pin("buy") != nil)
    }

    @Test func aPickFollowsItsControlAndGoesWithIt() async {
        let rig = await rig()
        rig.model.tap(at: CGPoint(x: 0.2, y: 0.1))
        #expect(await waitFor { rig.label == "Buy" })
        rig.source.tree = Self.tree(y: 0.5)
        await look(rig)
        #expect(await waitFor { rig.model.candidate?.frame?.minY == 0.55 })
        rig.source.tree = SimulatorUITree(width: 400, height: 800, elements: [], app: "Shop")
        await look(rig)
        #expect(await waitFor { rig.model.candidate == nil && !rig.model.isTapped })
    }

    /// Notes stay with another device in the tab; pins are the shown one's.
    @Test func anotherDeviceHasItsOwnPins() async throws {
        let rig = await rig(stored: [Self.note("buy", try #require(Self.tree().control(atX: 0.2, y: 0.1)))])
        #expect(await waitFor { rig.pin("buy") != nil })
        rig.source.show("V")
        #expect(await waitFor { rig.pin("buy") == nil && rig.source.reads.last == "V" })
        #expect(rig.model.isActive && rig.model.notes.count == 1 && rig.model.notesHere.isEmpty)
        rig.source.show("U")
        #expect(await waitFor { rig.pin("buy") != nil })
        rig.source.sessions = [:]
        #expect(await waitFor { !rig.model.isActive })
    }

    @Test func aTabWithoutADeviceTakesNoNote() async {
        let rig = await rig()
        rig.source.show(nil)
        #expect(await waitFor { rig.model.notesHere.isEmpty })
        rig.model.click(at: CGPoint(x: 0.5, y: 0.5))
        #expect(await waitFor { if case .failed = rig.model.outcome { true } else { false } })
        #expect(rig.source.adds.isEmpty)
    }

    @Test func changesAndTheSendNameTheTab() async throws {
        let rig = await rig(stored: [Self.note("a", try #require(Self.tree().control(atX: 0.2, y: 0.1)))])
        rig.model.edit("a")
        rig.model.setEditingText("bigger", of: "a")
        rig.model.setAgent(Self.agent)
        rig.model.message = "please"
        rig.model.send(lastViewed: nil)
        #expect(await waitFor { if case .sent(let agent) = rig.model.outcome { agent == Self.agent } else { false } })
        #expect(rig.source.calls == ["agent a", "edit a=bigger", "send please"])
        #expect(!rig.model.isActive)
        rig.model.remove("a")
        #expect(await waitFor { rig.source.calls.last == "remove a" })
    }
}
