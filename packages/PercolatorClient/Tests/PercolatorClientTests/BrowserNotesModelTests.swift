import CoreGraphics
import Foundation
import Observation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// A `BrowserNotesSource` that answers from a scripted page and records what it was asked.
@MainActor @Observable
final class FakeBrowserNotesSource: BrowserNotesSource {
    struct Failure: Error {}

    var sessions: [SessionID: Session] = [:]
    var linkGeneration = 0
    @ObservationIgnored var stored: [PromptNote] = []
    /// What a lookup finds; nil = nothing there.
    @ObservationIgnored var find: (PageElementQuery) -> PageElement? = { _ in nil }
    @ObservationIgnored var view = PageView(url: "https://a.test/", width: 1000, height: 500, scrollX: 0, scrollY: 0)
    @ObservationIgnored var supersedesHover = false
    @ObservationIgnored var lookupError: (any Error)?
    @ObservationIgnored var addError: (any Error)?
    @ObservationIgnored var editError: (any Error)?
    @ObservationIgnored var agentError: (any Error)?
    @ObservationIgnored var listError: (any Error)?
    @ObservationIgnored var sendError: (any Error)?
    /// Requests of these names wait until `release`.
    @ObservationIgnored var holds: Set<String> = []
    @ObservationIgnored private var held: [String: [CheckedContinuation<Void, Never>]] = [:]
    /// Add answers before its event is delivered.
    @ObservationIgnored var addsWithoutEvent = false
    /// Every request but lookups, in order.
    @ObservationIgnored private(set) var calls: [String] = []
    @ObservationIgnored private(set) var lookups: [BrowserNoteLookupParams] = []
    @ObservationIgnored private(set) var adds: [BrowserNoteAddParams] = []
    @ObservationIgnored private(set) var sends: [BrowserNoteSendParams] = []
    @ObservationIgnored private var streams: [AsyncStream<BrowserNotes>.Continuation] = []

    var hovers: [PageElementQuery] { lookups.filter { $0.hover == true }.map(\.query) }
    var streamCount: Int { streams.count }

    func session(_ id: SessionID) -> Session? { sessions[id] }

    func browserNotesEvents(for tab: BrowserTabID) -> AsyncStream<BrowserNotes> {
        let (stream, continuation) = AsyncStream.makeStream(of: BrowserNotes.self, bufferingPolicy: .bufferingNewest(1))
        streams.append(continuation)
        return stream
    }

    func publish() {
        guard let session = sessions.values.first else { return }
        for stream in streams { stream.yield(BrowserNotes(sessionID: session.id, tabID: BrowserNotesModelTests.tab, notes: stored)) }
    }

    func browserNotes(of tab: BrowserTabID) async throws -> BrowserNotes {
        calls.append("list")
        let answer = BrowserNotes(sessionID: sessions.keys.first!, tabID: tab, notes: stored)
        await wait("list")
        if let listError { throw listError }
        return answer
    }

    func lookUpPageElement(_ params: BrowserNoteLookupParams) async throws -> BrowserNoteFound {
        lookups.append(params)
        let answer = supersedesHover && params.hover == true
            ? BrowserNoteFound(view: nil, superseded: true) : BrowserNoteFound(view: view, element: find(params.query))
        await wait(params.hover == true ? "hover" : "lookup")
        if let lookupError { throw lookupError }
        return answer
    }

    func addBrowserNote(_ params: BrowserNoteAddParams) async throws -> PromptNote {
        calls.append("add")
        adds.append(params)
        await wait("add")
        if let addError { throw addError }
        let element = find(params.query) ?? BrowserNotesModelTests.element("added")
        let note = PromptNote(id: "n\(adds.count)", text: params.text, target: .element(element), view: view)
        stored.append(note)
        if !addsWithoutEvent { publish() }
        await wait("added")
        return note
    }

    func editBrowserNote(_ params: BrowserNoteEditParams) async throws {
        calls.append("edit \(params.id)=\(params.text)")
        await wait("edit")
        if let editError { throw editError }
        guard let index = stored.firstIndex(where: { $0.id == params.id }) else { throw ProtocolError(code: .notFound, message: "No such note") }
        stored[index].text = params.text
        publish()
    }

    func removeBrowserNote(_ target: BrowserNoteTarget) async throws {
        calls.append("remove \(target.id)")
        await wait("remove")
        guard stored.contains(where: { $0.id == target.id }) else { throw ProtocolError(code: .notFound, message: "No such note") }
        stored.removeAll { $0.id == target.id }
        publish()
    }

    func setBrowserNotesAgent(_ params: BrowserNoteAgentParams) async throws {
        calls.append("agent \(params.agentID?.local ?? "none")")
        await wait("agent")
        if let agentError { throw agentError }
        updateTab { $0.notesAgent = params.agentID }
    }

    func sendBrowserNotes(_ params: BrowserNoteSendParams) async throws {
        calls.append("send")
        sends.append(params)
        await wait("send")
        if let sendError { throw sendError }
        stored = []
        publish()
    }

    func updateTab(_ change: (inout BrowserTab) -> Void) {
        for (id, session) in sessions {
            var session = session
            guard var tab = session.browserTabs?.first else { continue }
            change(&tab)
            session.browserTabs = [tab]
            sessions[id] = session
        }
    }

    private func wait(_ name: String) async {
        guard holds.contains(name) else { return }
        await withCheckedContinuation { held[name, default: []].append($0) }
    }

    /// Lets the waiting requests of `name` go; later ones still wait while it is in `holds`.
    func release(_ name: String) {
        let waiting = held.removeValue(forKey: name) ?? []
        for continuation in waiting { continuation.resume() }
    }
}

extension TabNotesModel {
    /// `candidate` and `pins` of a page.
    var element: PageElement? { candidate.flatMap(Self.element) }
    var elements: [String: PageElement] { pins.compactMapValues(Self.element) }
    private static func element(_ target: PromptNoteTarget) -> PageElement? { if case .element(let element) = target { element } else { nil } }
}

@MainActor @Suite(.timeLimit(.minutes(1))) struct BrowserNotesModelTests {
    static let tab = BrowserTabID(host: Fixtures.host, local: "b")
    static func agent(_ name: String) -> AgentID { AgentID(host: Fixtures.host, local: name) }

    nonisolated static func element(_ name: String, x: Double = 0.1, y: Double = 0.1, selector: [String]? = nil) -> PageElement {
        PageElement(selector: selector ?? ["#\(name)"], tag: "div", label: name, x: x, y: y, width: 0.2, height: 0.1)
    }

    static func note(_ id: String, _ text: String = "", element: PageElement? = nil, url: String = "https://a.test/") -> PromptNote {
        PromptNote(
            id: id, text: text, target: .element(element ?? Self.element(id)),
            view: PageView(url: url, width: 1000, height: 500, scrollX: 0, scrollY: 0))
    }

    private func fixture(_ notes: [PromptNote] = [], agents: [String] = ["a1"]) -> (FakeBrowserNotesSource, TabNotesModel, ManualClock) {
        let source = FakeBrowserNotesSource()
        var session = Fixtures.session("main", in: Fixtures.project())
        session.agents = agents.map { Agent(id: Self.agent($0), conversationID: nil, previousConversationIDs: []) }
        session.browserTabs = [BrowserTab(id: Self.tab, url: "https://a.test/")]
        source.sessions[session.id] = session
        source.stored = notes
        let clock = ManualClock()
        let model = TabNotesModel(key: BrowserTabKey(session: session.id, tab: Self.tab), source: source, clock: clock)
        return (source, model, clock)
    }

    /// Turned on and shown, with its notes loaded.
    private func open(_ notes: [PromptNote] = [], agents: [String] = ["a1"]) async -> (FakeBrowserNotesSource, TabNotesModel, ManualClock) {
        let made = fixture(notes, agents: agents)
        made.1.setShown(true)
        made.1.activate()
        #expect(made.1.isActive)
        await clockReady(made.2)
        #expect(await waitFor { made.1.notes == notes })
        return made
    }

    /// The first pin pass is over: the model sleeps until the next one.
    private func clockReady(_ clock: ManualClock) async { _ = await waitFor { clock.sleeperCount > 0 } }

    private func drain() async { for _ in 0..<100 { await Task.yield() } }

    // MARK: Notes

    @Test func followsOnlyWhileActiveAndShown() async {
        let (source, model, clock) = fixture([Self.note("a")])
        model.activate()
        await drain()
        #expect(source.calls.isEmpty)
        model.setShown(true)
        #expect(await waitFor { model.notes.map(\.id) == ["a"] })
        source.stored = [Self.note("a"), Self.note("b")]
        source.publish()
        #expect(await waitFor { model.notes.map(\.id) == ["a", "b"] })
        await clockReady(clock)
        model.setShown(false)
        #expect(await waitFor { clock.sleeperCount == 0 })
        #expect(model.isActive)
        #expect(model.element == nil)
    }

    /// Dragged to another region, the tab's new view appears before the old one goes.
    @Test func aMovedTabStaysShown() async {
        let (source, model, _) = await open([Self.note("a")])
        model.setShown(true)
        model.setShown(false)
        source.stored = []
        source.publish()
        #expect(await waitFor { model.notes.isEmpty })
    }

    /// An event that overtook the list's answer is newer than it.
    @Test func aListOvertakenByAnEventIsDropped() async {
        let (source, model, _) = fixture([Self.note("old")])
        source.holds = ["list"]
        model.setShown(true)
        model.activate()
        #expect(await waitFor { source.calls == ["list"] })
        source.stored = [Self.note("new")]
        source.publish()
        #expect(await waitFor { model.notes.map(\.id) == ["new"] })
        source.release("list")
        await drain()
        #expect(model.notes.map(\.id) == ["new"])
    }

    @Test func aNewLinkListsAgain() async {
        let (source, model, _) = await open([Self.note("a")])
        source.stored = [Self.note("b")]
        source.linkGeneration += 1
        #expect(await waitFor { model.notes.map(\.id) == ["b"] })
    }

    @Test func aTabThatGoesEndsTheMode() async {
        let (source, model, _) = await open()
        for id in source.sessions.keys { source.sessions[id]?.browserTabs = [] }
        #expect(await waitFor { !model.isActive })
    }

    // MARK: Pointer

    /// One lookup at a time; the newest pointer position goes next.
    @Test func hoverKeepsOneLookupInFlightAndSendsTheNewestNext() async {
        let (source, model, _) = await open()
        source.find = { Self.element("e", x: $0.x ?? 0) }
        source.holds = ["hover"]
        model.pointerMoved(to: CGPoint(x: 0.1, y: 0.5))
        #expect(await waitFor { source.hovers.count == 1 })
        model.pointerMoved(to: CGPoint(x: 0.2, y: 0.5))
        model.pointerMoved(to: CGPoint(x: 0.3, y: 0.5))
        await drain()
        #expect(source.hovers.count == 1)
        source.holds = []
        source.release("hover")
        #expect(await waitFor { model.element?.x == 0.3 })
        #expect(source.hovers.compactMap(\.x) == [0.1, 0.3])
    }

    /// Another window's hover took its place: not asked again.
    @Test func aSupersededHoverChangesNothing() async {
        let (source, model, _) = await open()
        source.find = { _ in Self.element("e") }
        model.pointerMoved(to: CGPoint(x: 0.1, y: 0.5))
        #expect(await waitFor { model.element != nil })
        source.supersedesHover = true
        model.pointerMoved(to: CGPoint(x: 0.5, y: 0.5))
        #expect(await waitFor { source.hovers.count == 2 })
        await drain()
        #expect(source.hovers.count == 2)
        #expect(model.element == Self.element("e"))
    }

    @Test func aPointerThatLeavesClearsTheHighlightAlsoForAnAnswerOnItsWay() async {
        let (source, model, _) = await open()
        source.find = { _ in Self.element("e") }
        source.holds = ["hover"]
        model.pointerMoved(to: CGPoint(x: 0.1, y: 0.5))
        #expect(await waitFor { source.hovers.count == 1 })
        model.pointerMoved(to: nil)
        source.release("hover")
        await drain()
        #expect(model.element == nil)
    }

    // MARK: Parent and child

    @Test func parentAndChildMoveThePickAndNothingFoundKeepsIt() async {
        let (source, model, _) = await open()
        source.find = { query in
            switch query.move {
            case .parent: query.selector == ["#e"] ? Self.element("parent") : nil
            case .child: Self.element("child")
            case nil: Self.element("e")
            }
        }
        model.pointerMoved(to: CGPoint(x: 0.4, y: 0.6))
        #expect(await waitFor { model.element?.label == "e" })
        model.move(.parent)
        #expect(await waitFor { model.element?.label == "parent" })
        model.move(.parent)
        let asked = source.lookups.count
        #expect(await waitFor { source.lookups.filter { $0.query.move == .parent }.count == 2 && source.lookups.count >= asked })
        await drain()
        #expect(model.element?.label == "parent")
        model.move(.child)
        #expect(await waitFor { model.element?.label == "child" })
        #expect(source.lookups.last { $0.query.move == .child }?.query == PageElementQuery(x: 0.4, y: 0.6, selector: ["#parent"], move: .child))
    }

    /// A shaking hand doesn't lose the element picked with the keys; a real move does.
    @Test func aPickHoldsUntilThePointerReallyMoves() async {
        let (source, model, _) = await open()
        source.find = { $0.move == .parent ? Self.element("parent") : Self.element("e") }
        model.pointerMoved(to: CGPoint(x: 0.4, y: 0.6))
        #expect(await waitFor { model.element?.label == "e" })
        model.move(.parent)
        #expect(await waitFor { model.element?.label == "parent" })
        model.pointerMoved(to: CGPoint(x: 0.41, y: 0.6))
        await drain()
        #expect(model.element?.label == "parent")
        model.pointerMoved(to: CGPoint(x: 0.5, y: 0.6))
        #expect(await waitFor { model.element?.label == "e" })
    }

    @Test func theKeysAloneStartAtTheCentre() async {
        let (source, model, _) = await open()
        source.find = { _ in Self.element("e") }
        model.move(.child)
        #expect(await waitFor { model.element?.label == "e" })
        #expect(source.lookups.last?.query == PageElementQuery(x: 0.5, y: 0.5))
        model.addCandidate()
        #expect(await waitFor { model.editing?.id == "n1" })
        #expect(source.adds.map(\.query) == [PageElementQuery(selector: ["#e"])])
    }

    // MARK: Touch

    @Test func aTapTakesTheElementAndASecondOneOnItAddsTheNote() async {
        let (source, model, _) = await open()
        source.find = { _ in Self.element("e") }
        model.tap(at: CGPoint(x: 0.4, y: 0.6))
        #expect(await waitFor { model.isTapped && model.element?.label == "e" })
        #expect(source.adds.isEmpty)
        model.tap(at: CGPoint(x: 0.42, y: 0.6))
        #expect(await waitFor { model.editing?.id == "n1" })
        #expect(source.adds.map(\.query) == [PageElementQuery(selector: ["#e"])])
        #expect(!model.isTapped && model.element == nil, "no pointer keeps it highlighted")
    }

    @Test func aTapElsewhereTakesThatElementInstead() async {
        let (source, model, _) = await open()
        source.find = { ($0.x ?? 0) < 0.5 ? Self.element("left") : Self.element("right") }
        model.tap(at: CGPoint(x: 0.4, y: 0.6))
        #expect(await waitFor { model.element?.label == "left" })
        model.tap(at: CGPoint(x: 0.6, y: 0.6))
        #expect(await waitFor { model.element?.label == "right" })
        source.find = { _ in nil }
        model.tap(at: CGPoint(x: 0.9, y: 0.9))
        #expect(await waitFor { model.element == nil })
        #expect(source.adds.isEmpty && !model.isTapped)
    }

    /// After Larger, a tap where the finger was still means the picked element; one on something else in it doesn't.
    @Test func aTapInsideALargerPickAddsOnlyWhereItWasTaken() async {
        let (source, model, _) = await open()
        source.find = { query in
            if query.move == .parent { return Self.element("parent") }
            return (query.x ?? 0) < 0.5 ? Self.element("left") : Self.element("right")
        }
        model.tap(at: CGPoint(x: 0.4, y: 0.6))
        #expect(await waitFor { model.isTapped })
        model.move(.parent)
        #expect(await waitFor { model.element?.label == "parent" })
        model.tap(at: CGPoint(x: 0.6, y: 0.6))
        #expect(await waitFor { model.element?.label == "right" })
        #expect(source.adds.isEmpty)
        model.move(.parent)
        #expect(await waitFor { model.element?.label == "parent" })
        model.tap(at: CGPoint(x: 0.6, y: 0.6))
        #expect(await waitFor { source.adds.count == 1 })
        #expect(source.adds.map(\.query) == [PageElementQuery(selector: ["#parent"])])
    }

    @Test func theNewestTapWins() async {
        let (source, model, _) = await open()
        source.find = { ($0.x ?? 0) < 0.5 ? Self.element("left") : Self.element("right") }
        source.holds = ["lookup"]
        model.tap(at: CGPoint(x: 0.4, y: 0.6))
        model.tap(at: CGPoint(x: 0.6, y: 0.6))
        #expect(await waitFor { source.lookups.count == 2 })
        source.holds = []
        source.release("lookup")
        #expect(await waitFor { model.element?.label == "right" })
        await drain()
        #expect(model.element?.label == "right" && source.adds.isEmpty)
    }

    /// A quick double tap over a slow link: the second one comes before the first's answer.
    @Test func aSecondTapBeforeTheAnswerAddsTheNote() async {
        let (source, model, _) = await open()
        source.find = { _ in Self.element("e") }
        source.holds = ["lookup"]
        model.tap(at: CGPoint(x: 0.4, y: 0.6))
        #expect(await waitFor { source.lookups.count == 1 })
        model.tap(at: CGPoint(x: 0.41, y: 0.6))
        await drain()
        source.holds = []
        source.release("lookup")
        #expect(await waitFor { model.editing?.id == "n1" })
        #expect(source.adds.map(\.query) == [PageElementQuery(selector: ["#e"])])
        // Once answered, a tap is a first one again.
        model.tap(at: CGPoint(x: 0.4, y: 0.6))
        #expect(await waitFor { model.isTapped })
        await drain()
        #expect(source.adds.count == 1)
    }

    /// Smaller goes back to what is under the finger's place, which scrolled with the page.
    @Test func theTappedPlaceMovesWithThePage() async {
        let (source, model, _) = await open()
        source.find = { _ in Self.element("e", y: 0.5) }
        model.tap(at: CGPoint(x: 0.2, y: 0.75))
        #expect(await waitFor { model.isTapped })
        source.find = { _ in Self.element("e", y: 0.25) }
        model.contentMoved()
        #expect(await waitFor { model.element?.y == 0.25 })
        model.move(.child)
        #expect(await waitFor { source.lookups.contains { $0.query.move == .child } })
        #expect(source.lookups.last { $0.query.move == .child }?.query == PageElementQuery(x: 0.2, y: 0.5, selector: ["#e"], move: .child))
    }

    @Test func aTappedElementWithoutASelectorIsAddedByItsPlaceAndLostByScrolling() async {
        let (source, model, _) = await open()
        source.find = { _ in Self.element("e", selector: []) }
        model.tap(at: CGPoint(x: 0.2, y: 0.15))
        #expect(await waitFor { model.isTapped })
        model.contentMoved()
        #expect(await waitFor { model.element == nil })
        model.tap(at: CGPoint(x: 0.2, y: 0.15))
        #expect(await waitFor { model.isTapped })
        model.tap(at: CGPoint(x: 0.21, y: 0.15))
        #expect(await waitFor { source.adds.count == 1 })
        #expect(source.adds.map(\.query) == [PageElementQuery(x: 0.2, y: 0.15)])
    }

    @Test func aTapSavesTheOpenNote() async {
        let (source, model, _) = await open([Self.note("a")])
        model.edit("a")
        model.setEditingText("Bigger", of: "a")
        source.find = { _ in Self.element("e") }
        model.tap(at: CGPoint(x: 0.4, y: 0.6))
        #expect(model.editing == nil)
        #expect(await waitFor { source.calls.contains("edit a=Bigger") && model.isTapped })
    }

    /// The app leaves the front: what was typed goes, and the editor stays for when it comes back.
    @Test func savingTheOpenEditorKeepsItOpen() async {
        let (source, model, _) = await open([Self.note("a")])
        model.edit("a")
        model.setEditingText("Bigger", of: "a")
        model.saveEditor()
        #expect(await waitFor { source.calls.contains("edit a=Bigger") })
        #expect(model.editing?.id == "a" && model.isActive)
    }

    @Test func escapeLetsGoOfATapBeforeItClosesTheMode() async {
        let (source, model, _) = await open()
        source.find = { _ in Self.element("e") }
        model.tap(at: CGPoint(x: 0.4, y: 0.6))
        #expect(await waitFor { model.isTapped })
        model.escape()
        #expect(model.element == nil && model.isActive)
        model.escape()
        #expect(!model.isActive)
    }

    @Test func aTapThatCouldNotBeLookedUpSaysSo() async {
        let (source, model, _) = await open()
        source.lookupError = FakeBrowserNotesSource.Failure()
        model.tap(at: CGPoint(x: 0.4, y: 0.6))
        #expect(await waitFor { if case .failed = model.outcome { true } else { false } })
        source.lookupError = ProtocolError(code: .notFound, message: "Nothing")
        model.tap(at: CGPoint(x: 0.4, y: 0.6))
        #expect(model.outcome == nil)
        await drain()
        #expect(model.outcome == nil && model.element == nil)
    }

    /// On an iPad the pointer takes over from a tap as it does from the keys.
    @Test func aPointerThatMovesTakesOverFromATap() async {
        let (source, model, _) = await open()
        source.find = { ($0.x ?? 0) < 0.5 ? Self.element("left") : Self.element("right") }
        model.tap(at: CGPoint(x: 0.4, y: 0.6))
        #expect(await waitFor { model.isTapped })
        model.pointerMoved(to: CGPoint(x: 0.6, y: 0.6))
        #expect(model.isTapped)
        model.pointerMoved(to: CGPoint(x: 0.7, y: 0.6))
        #expect(await waitFor { model.element?.label == "right" })
        #expect(!model.isTapped)
    }

    /// A pointer that comes in on another element clicks that one, not what a finger took before.
    @Test func aClickAfterATapAddsWhatIsUnderThePointer() async {
        let (source, model, _) = await open()
        source.find = { ($0.x ?? 0) < 0.5 ? Self.element("left") : Self.element("right") }
        model.tap(at: CGPoint(x: 0.4, y: 0.6))
        #expect(await waitFor { model.isTapped })
        model.pointerMoved(to: CGPoint(x: 0.6, y: 0.6))
        model.click(at: CGPoint(x: 0.6, y: 0.6))
        #expect(await waitFor { source.adds.count == 1 })
        #expect(source.adds.map(\.query) == [PageElementQuery(x: 0.6, y: 0.6)])
    }

    // MARK: Adding

    @Test(arguments: [false, true])
    func aClickAddsANoteAndOpensItsEditor(answersBeforeItsEvent: Bool) async {
        let (source, model, _) = await open()
        source.addsWithoutEvent = answersBeforeItsEvent
        source.find = { _ in Self.element("added") }
        model.click(at: CGPoint(x: 0.4, y: 0.6))
        #expect(await waitFor { model.editing?.id == "n1" })
        #expect(source.adds.map(\.query) == [PageElementQuery(x: 0.4, y: 0.6)])
        #expect(source.adds.map(\.text) == [""])
        #expect(model.notes.map(\.id) == ["n1"])
        #expect(model.elements["n1"]?.label == "added")
        #expect(!model.isAdding)
        source.publish()
        await drain()
        #expect(model.notes.map(\.id) == ["n1"])
    }

    @Test func aClickOnThePickAddsThePick() async {
        let (source, model, _) = await open()
        source.find = { $0.move == .parent ? Self.element("parent") : Self.element("e") }
        model.pointerMoved(to: CGPoint(x: 0.4, y: 0.6))
        #expect(await waitFor { model.element?.label == "e" })
        model.move(.parent)
        #expect(await waitFor { model.element?.label == "parent" })
        model.click(at: CGPoint(x: 0.405, y: 0.6))
        #expect(await waitFor { source.adds.count == 1 })
        #expect(source.adds.map(\.query) == [PageElementQuery(selector: ["#parent"])])
    }

    @Test func aSecondClickWhileOneIsAddedDoesNothing() async {
        let (source, model, _) = await open()
        source.holds = ["add"]
        model.click(at: CGPoint(x: 0.4, y: 0.6))
        model.click(at: CGPoint(x: 0.4, y: 0.6))
        #expect(model.isAdding)
        #expect(await waitFor { source.adds.count == 1 })
        source.release("add")
        #expect(await waitFor { model.editing != nil })
        #expect(source.adds.count == 1)
    }

    @Test func aFullTabRefusesAndAFailedAddSaysSo() async {
        let (source, model, _) = await open((0..<PromptNotes.maxNotes).map { Self.note("f\($0)") })
        model.click(at: CGPoint(x: 0.4, y: 0.6))
        #expect(source.adds.isEmpty)
        guard case .full = model.outcome else { Issue.record("no outcome"); return }
        source.stored = []
        source.publish()
        #expect(await waitFor { model.notes.isEmpty })
        source.addError = FakeBrowserNotesSource.Failure()
        model.click(at: CGPoint(x: 0.4, y: 0.6))
        #expect(await waitFor { if case .failed = model.outcome { true } else { false } })
        #expect(!model.isAdding)
        model.dismissOutcome()
        #expect(model.outcome == nil)
    }

    /// The daemon's event brought the note before the answer did: its editor opens all the same.
    @Test func anAddAnsweredAfterItsEventOpensTheEditor() async {
        let (source, model, _) = await open()
        source.holds = ["added"]
        model.click(at: CGPoint(x: 0.4, y: 0.6))
        #expect(await waitFor { model.notes.map(\.id) == ["n1"] })
        #expect(model.editing == nil)
        source.release("added")
        #expect(await waitFor { model.editing?.id == "n1" })
        #expect(model.notes.count == 1)
    }

    /// The mode closed while the note was on its way: it is kept, no editor opens.
    @Test func anAddAnsweredAfterClosingOpensNoEditor() async {
        let (source, model, _) = await open()
        source.holds = ["add"]
        model.click(at: CGPoint(x: 0.4, y: 0.6))
        #expect(await waitFor { source.adds.count == 1 })
        model.deactivate()
        source.release("add")
        #expect(await waitFor { !model.isAdding })
        #expect(model.editing == nil)
    }

    // MARK: Editing

    @Test func closingTheEditorSavesOnlyAChange() async {
        let (source, model, _) = await open([Self.note("a", "one"), Self.note("b", "two")])
        model.edit("a")
        #expect(model.editing?.text == "one")
        model.edit("b")
        model.setEditingText("three", of: "b")
        model.closeEditor()
        #expect(model.editing == nil)
        #expect(model.notes.map(\.text) == ["one", "three"])
        #expect(await waitFor { source.stored.map(\.text) == ["one", "three"] })
        #expect(source.calls == ["list", "edit b=three"])
    }

    @Test func aLongTextIsCutAtTheLimit() async {
        let (_, model, _) = await open([Self.note("a")])
        model.edit("a")
        model.setEditingText(String(repeating: "é", count: PromptNote.maxTextBytes), of: "a")
        #expect(model.editing?.text.utf8.count == PromptNote.maxTextBytes)
    }

    /// Notes published while a save is on its way don't bring the old text back.
    @Test func anEventDuringASaveKeepsTheNewText() async {
        let (source, model, _) = await open([Self.note("a", "old")])
        source.holds = ["edit"]
        model.edit("a")
        model.setEditingText("new", of: "a")
        model.closeEditor()
        source.stored.append(Self.note("b"))
        source.publish()
        #expect(await waitFor { model.notes.count == 2 })
        #expect(model.notes.first?.text == "new")
        source.release("edit")
        #expect(await waitFor { source.stored.first?.text == "new" })
    }

    @Test func aFailedSaveBringsTheEditorBackAndSendSavesItFirst() async {
        let (source, model, _) = await open([Self.note("a", "old")])
        source.editError = FakeBrowserNotesSource.Failure()
        model.edit("a")
        model.setEditingText("new", of: "a")
        model.closeEditor()
        #expect(await waitFor { model.editing?.text == "new" })
        guard case .failed = model.outcome else { Issue.record("no outcome"); return }
        source.editError = nil
        model.send(lastViewed: nil)
        #expect(await waitFor { source.sends.count == 1 })
        #expect(source.calls.suffix(2) == ["edit a=new", "send"])
    }

    /// Done on an editor that came back saves again, though nothing was typed since.
    @Test func doneAfterAFailedSaveTriesAgain() async {
        let (source, model, _) = await open([Self.note("a", "old")])
        source.editError = FakeBrowserNotesSource.Failure()
        model.edit("a")
        model.setEditingText("new", of: "a")
        model.closeEditor()
        #expect(await waitFor { model.editing?.text == "new" })
        // Still failing: said again, but the editor doesn't hold the person in the mode.
        model.dismissOutcome()
        model.escape()
        #expect(await waitFor { model.outcome != nil })
        #expect(model.editing == nil && model.notes.first?.text == "new")
        source.editError = nil
        model.edit("a")
        #expect(model.editing?.text == "new")
        model.closeEditor()
        #expect(await waitFor { source.stored.first?.text == "new" })
    }

    @Test func aNewLinkSavesWhatCouldNotBe() async {
        let (source, model, _) = await open([Self.note("a", "old")])
        source.editError = FakeBrowserNotesSource.Failure()
        model.edit("a")
        model.setEditingText("new", of: "a")
        model.closeEditor()
        #expect(await waitFor { model.outcome != nil })
        source.editError = nil
        source.linkGeneration += 1
        #expect(await waitFor { source.stored.first?.text == "new" })
    }

    @Test func openingTheModeSavesWhatCouldNotBe() async {
        let (source, model, _) = await open([Self.note("a", "old")])
        source.editError = FakeBrowserNotesSource.Failure()
        model.edit("a")
        model.setEditingText("new", of: "a")
        model.deactivate()
        #expect(await waitFor { model.outcome != nil })
        source.editError = nil
        model.activate()
        #expect(await waitFor { source.stored.first?.text == "new" })
    }

    /// The field of the editor closing under another one may still push its text.
    @Test func aLateTextOfAnotherNoteIsIgnored() async {
        let (_, model, _) = await open([Self.note("a", "one"), Self.note("b", "two")])
        model.edit("a")
        model.edit("b")
        model.setEditingText("one more", of: "a")
        #expect(model.editing?.text == "two")
    }

    @Test func aNoteRemovedElsewhereClosesItsEditor() async {
        let (source, model, _) = await open([Self.note("a"), Self.note("b")])
        model.edit("a")
        source.stored.removeFirst()
        source.publish()
        #expect(await waitFor { model.editing == nil })
        #expect(model.notes.map(\.id) == ["b"])
        #expect(model.elements["a"] == nil)
    }

    @Test func removingANoteAlreadyGoneIsNoFailure() async {
        let (source, model, _) = await open([Self.note("a")])
        source.stored = []
        model.edit("a")
        model.remove("a")
        #expect(model.editing == nil)
        #expect(await waitFor { source.calls.contains("remove a") })
        await drain()
        #expect(model.outcome == nil)
    }

    /// Another tab in front, then back: the editor is as it was, its text saved.
    @Test func hidingKeepsTheEditorAndSavesItsText() async {
        let (source, model, _) = await open([Self.note("a")])
        model.edit("a")
        model.setEditingText("half", of: "a")
        model.setShown(false)
        #expect(await waitFor { source.stored.first?.text == "half" })
        #expect(model.editing?.text == "half")
        #expect(model.isActive)
    }

    @Test func escapeClosesTheEditorThenTheModeAndKeepsTheNotes() async {
        let (source, model, _) = await open([Self.note("a")])
        model.message = "draft"
        model.edit("a")
        model.setEditingText("text", of: "a")
        model.escape()
        #expect(model.editing == nil)
        #expect(model.isActive)
        model.escape()
        #expect(!model.isActive)
        #expect(model.message == "draft")
        #expect(await waitFor { source.stored.map(\.text) == ["text"] })
    }

    // MARK: Pins

    @Test func pinsFollowTheirElementsAndGoWithThem() async {
        let (source, model, clock) = fixture([Self.note("a"), Self.note("b"), Self.note("c", url: "https://a.test/other")])
        source.find = { $0.selector == ["#a"] ? Self.element("a", y: 0.7) : nil }
        model.setShown(true)
        model.activate()
        #expect(await waitFor { model.elements["a"]?.y == 0.7 })
        #expect(Set(model.elements.keys) == ["a"])
        #expect(model.notesHere.map(\.id) == ["a", "b"])
        #expect(!source.lookups.contains { $0.query.selector == ["#c"] })
        await clockReady(clock)
        source.find = { $0.selector == ["#a"] ? Self.element("a", y: 0.2) : nil }
        clock.advance(by: TabNotesModel.idlePause)
        #expect(await waitFor { model.elements["a"]?.y == 0.2 })
    }

    /// Scrolling looks again at once, then often, and settles back to the slow pace.
    @Test func aMovingPageIsFollowedClosely() async {
        let (source, model, clock) = await open([Self.note("a")])
        source.find = { _ in Self.element("a", y: 0.3) }
        model.contentMoved()
        #expect(await waitFor { model.elements["a"]?.y == 0.3 })
        for _ in 0..<TabNotesModel.movingPasses {
            await clock.waitForSleeper(dueWithin: TabNotesModel.movingPause)
            clock.advance(by: TabNotesModel.movingPause)
        }
        await clockReady(clock)
        let asked = source.lookups.count
        clock.advance(by: TabNotesModel.movingPause)
        await drain()
        #expect(source.lookups.count == asked)
    }

    @Test func aFailedLookupKeepsThePin() async {
        let (source, model, clock) = fixture([Self.note("a")])
        source.find = { _ in Self.element("a") }
        model.setShown(true)
        model.activate()
        #expect(await waitFor { model.elements["a"] != nil })
        await clockReady(clock)
        source.lookupError = FakeBrowserNotesSource.Failure()
        let asked = source.lookups.count
        clock.advance(by: TabNotesModel.idlePause)
        #expect(await waitFor { source.lookups.count > asked })
        await clockReady(clock)
        #expect(model.elements["a"] != nil)
    }

    /// An element without a selector can't be asked for: its pin moves with the scroll position.
    @Test func aNoteWithoutASelectorMovesWithTheScroll() async throws {
        let (source, model, _) = fixture([Self.note("a", element: Self.element("a", y: 0.5, selector: []))])
        source.view.scrollY = 100
        model.setShown(true)
        model.activate()
        #expect(await waitFor { model.elements["a"] != nil })
        let pin = try #require(model.elements["a"])
        #expect(abs(pin.y - 0.3) < 0.0001)
        #expect(pin.isShown)
    }

    @Test func anotherPageHidesThePinsAndTheHighlight() async {
        let (source, model, clock) = fixture([Self.note("a")])
        source.find = { _ in Self.element("a") }
        model.setShown(true)
        model.activate()
        model.pointerMoved(to: CGPoint(x: 0.5, y: 0.5))
        #expect(await waitFor { model.elements["a"] != nil && model.element != nil })
        await clockReady(clock)
        source.find = { _ in nil }
        source.updateTab { $0.url = "https://b.test/" }
        #expect(await waitFor { model.elements.isEmpty && model.element == nil })
        #expect(model.notesHere.isEmpty)
        #expect(model.notes.map(\.id) == ["a"])
        source.find = { _ in Self.element("a") }
        source.updateTab { $0.url = "https://a.test/#section" }
        #expect(await waitFor { model.elements["a"] != nil })
    }

    /// Refused, the list says so; without a connection the next one lists again.
    @Test func onlyARefusedListIsAFailure() async {
        let (source, model, _) = fixture([Self.note("a")])
        source.listError = FakeBrowserNotesSource.Failure()
        model.setShown(true)
        model.toggle()
        #expect(await waitFor { source.calls == ["list"] })
        await drain()
        #expect(model.outcome == nil)
        source.listError = ProtocolError(code: .notFound, message: "No such tab")
        source.linkGeneration += 1
        #expect(await waitFor { if case .failed = model.outcome { true } else { false } })
        model.toggle()
        #expect(!model.isActive)
    }

    /// Picked with the keys before the pointer was ever over the page: its first place there takes nothing over.
    @Test func thePickedElementFollowsAMovingPage() async {
        let (source, model, _) = await open()
        source.find = { _ in Self.element("a", y: 0.5) }
        model.move(.parent)
        #expect(await waitFor { model.element?.y == 0.5 })
        #expect(model.isPicked)
        model.pointerMoved(to: CGPoint(x: 0.9, y: 0.9))
        #expect(model.isPicked && source.hovers.isEmpty)
        source.find = { _ in Self.element("a", y: 0.2) }
        model.contentMoved()
        #expect(await waitFor { model.element?.y == 0.2 })
    }

    /// An element without a selector is added by the place that found it.
    @Test func returnAddsAnElementWithoutASelectorByItsPlace() async {
        let (source, model, _) = await open()
        source.find = { _ in Self.element("a", selector: []) }
        model.pointerMoved(to: CGPoint(x: 0.5, y: 0.25))
        #expect(await waitFor { model.element != nil })
        model.addCandidate()
        #expect(await waitFor { source.adds.map(\.query) == [PageElementQuery(x: 0.5, y: 0.25)] })
    }

    /// The page changes while the old one's elements are being looked up: the new one's are looked up right after.
    @Test func aPageChangeDuringALookLooksAgainAtOnce() async {
        let (source, model, clock) = fixture([Self.note("a"), Self.note("b", url: "https://b.test/")])
        source.find = { _ in Self.element("a") }
        model.setShown(true)
        model.activate()
        model.pointerMoved(to: CGPoint(x: 0.5, y: 0.5))
        #expect(await waitFor { model.elements["a"] != nil && model.element != nil })
        await clockReady(clock)
        source.holds = ["lookup"]
        let asked = source.lookups.count
        clock.advance(by: TabNotesModel.idlePause)
        #expect(await waitFor { source.lookups.count > asked })
        source.find = { $0.selector == nil ? nil : Self.element("b") }
        source.updateTab { $0.url = "https://b.test/" }
        #expect(await waitFor { model.elements.isEmpty && model.element == nil })
        source.holds = []
        source.release("lookup")
        #expect(await waitFor { model.elements["b"] != nil })
    }

    // MARK: Sending

    @Test func sendWaitsForTheEditorThenClosesTheMode() async {
        let (source, model, _) = await open([Self.note("a")])
        #expect(!model.canSend)
        model.edit("a")
        model.setEditingText("fix it", of: "a")
        #expect(model.canSend)
        model.message = " please \n"
        source.holds = ["edit"]
        model.send(lastViewed: Self.agent("a1"), delivery: .afterTurn)
        #expect(model.isSending)
        #expect(!model.canSend)
        #expect(await waitFor { source.calls.last == "edit a=fix it" })
        await drain()
        #expect(source.sends.isEmpty)
        source.release("edit")
        #expect(await waitFor { !model.isSending })
        #expect(source.sends == [BrowserNoteSendParams(tabID: Self.tab, message: "please", lastViewed: Self.agent("a1"), delivery: .afterTurn)])
        #expect(!model.isActive)
        #expect(model.message.isEmpty)
        guard case .sent(let agent) = model.outcome else { Issue.record("no outcome"); return }
        #expect(agent == Self.agent("a1"))
    }

    @Test func aFailedSendKeepsEverything() async {
        let (source, model, _) = await open([Self.note("a", "text")])
        source.sendError = FakeBrowserNotesSource.Failure()
        model.message = "hello"
        model.send(lastViewed: nil)
        #expect(await waitFor { !model.isSending })
        #expect(model.isActive)
        #expect(model.message == "hello")
        #expect(model.notes.count == 1)
        guard case .failed = model.outcome else { Issue.record("no outcome"); return }
    }

    @Test func aMessageTypedWhileSendingStays() async {
        let (source, model, _) = await open([Self.note("a", "text")])
        source.holds = ["send"]
        model.message = "first"
        model.send(lastViewed: nil)
        #expect(await waitFor { source.sends.count == 1 })
        model.message = "second"
        source.release("send")
        #expect(await waitFor { !model.isSending })
        #expect(model.message == "second")
    }

    @Test func thePickedAgentShowsAtOnceAndIsSavedBeforeSending() async {
        let (source, model, _) = await open([Self.note("a", "text")], agents: ["a1", "a2"])
        #expect(model.recipient(lastViewed: Self.agent("a1")) == Self.agent("a1"))
        source.holds = ["agent"]
        model.setAgent(Self.agent("a2"))
        #expect(model.recipient(lastViewed: Self.agent("a1")) == Self.agent("a2"))
        model.send(lastViewed: Self.agent("a1"))
        #expect(await waitFor { source.calls.last == "agent a2" })
        await drain()
        #expect(source.sends.isEmpty)
        source.release("agent")
        #expect(await waitFor { !model.isSending })
        guard case .sent(let agent) = model.outcome else { Issue.record("no outcome"); return }
        #expect(agent == Self.agent("a2"))
    }

    /// The pick could not be saved: the daemon would send them to the agent before it.
    @Test func aPickThatCouldNotBeSavedSendsNothing() async {
        let (source, model, _) = await open([Self.note("a", "text")], agents: ["a1", "a2"])
        source.agentError = FakeBrowserNotesSource.Failure()
        source.holds = ["agent"]
        model.setAgent(Self.agent("a2"))
        model.send(lastViewed: Self.agent("a1"))
        #expect(await waitFor { source.calls.last == "agent a2" })
        source.release("agent")
        #expect(await waitFor { !model.isSending })
        #expect(source.sends.isEmpty && model.isActive)
        guard case .failed = model.outcome else { Issue.record("no outcome"); return }
        // The picker shows the first agent again: sending now is the person's choice.
        model.send(lastViewed: Self.agent("a1"))
        #expect(await waitFor { source.sends.count == 1 })
    }

    @Test func anAgentThatClosesDuringASendGetsNothing() async {
        let (source, model, _) = await open([Self.note("a")], agents: ["a1", "a2"])
        source.holds = ["edit"]
        model.edit("a")
        model.setEditingText("text", of: "a")
        model.send(lastViewed: Self.agent("a2"))
        #expect(await waitFor { source.calls.last == "edit a=text" })
        for id in source.sessions.keys { source.sessions[id]?.agents.removeAll { $0.id == Self.agent("a2") } }
        source.release("edit")
        #expect(await waitFor { !model.isSending })
        #expect(source.sends.isEmpty && model.notes.count == 1)
        guard case .failed = model.outcome else { Issue.record("no outcome"); return }
    }

    /// The notes never go to an agent nobody chose.
    @Test func aPickedAgentThatClosedLeavesNoRecipient() async {
        let (source, model, _) = await open([Self.note("a", "text")])
        source.updateTab { $0.notesAgent = Self.agent("gone") }
        #expect(model.recipient(lastViewed: Self.agent("a1")) == nil)
        model.send(lastViewed: Self.agent("a1"))
        await drain()
        #expect(source.sends.isEmpty)
    }

    /// Picked for the tab, its opener, last viewed, then the session's default agent.
    @Test func theRecipientRule() {
        var session = Fixtures.session("main", in: Fixtures.project())
        session.agents = ["a1", "a2", "a3"].map { Agent(id: Self.agent($0), conversationID: nil, previousConversationIDs: []) }
        var tab = BrowserTab(id: Self.tab, url: "")
        #expect(session.notesRecipient(of: tab, lastViewed: nil) == Self.agent("a1"))
        #expect(session.notesRecipient(of: tab, lastViewed: Self.agent("closed")) == Self.agent("a1"))
        #expect(session.notesRecipient(of: tab, lastViewed: Self.agent("a2")) == Self.agent("a2"))
        tab.openedBy = Self.agent("a3")
        #expect(session.notesRecipient(of: tab, lastViewed: Self.agent("a2")) == Self.agent("a3"))
        tab.notesAgent = Self.agent("a1")
        #expect(session.notesRecipient(of: tab, lastViewed: Self.agent("a2")) == Self.agent("a1"))
    }

    // MARK: Same document

    @Test(arguments: [
        ("https://a.test/", "https://a.test", true),
        ("https://a.test/p#one", "https://a.test/p#two", true),
        ("https://a.test/p", "https://a.test/p#two", true),
        ("https://a.test/#/users", "https://a.test/#/teams", false),
        ("https://a.test/#!/users", "https://a.test/", false),
        ("https://a.test/#/users", "https://a.test/#/users", true),
        ("https://a.test/p?q=1", "https://a.test/p?q=2", false),
        ("file:///tmp/a.html#x", "file:///tmp/a.html", true),
        ("", "", false),
    ])
    func sameDocument(_ lhs: String, _ rhs: String, _ same: Bool) {
        #expect(BrowserURL.isSameDocument(lhs, rhs) == same)
    }
}
