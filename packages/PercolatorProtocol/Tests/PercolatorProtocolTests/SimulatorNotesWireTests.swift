import Foundation
import Testing
@testable import PercolatorProtocol

/// Notes on an app's controls (#1648, ADR 0069), protocol 252.
@Suite(.timeLimit(.minutes(1))) struct SimulatorNotesWireTests {
    static let host = HostID(rawValue: "h")
    static let tab = SimulatorTabID(host: host, local: "m")
    static let session = SessionID(host: host, local: "s")
    static func agent(_ local: String) -> AgentID { AgentID(host: host, local: local) }
    static let control = AppControl(app: "Shop", role: "Button", label: "Save", identifier: "save", x: 0.5, y: 0.25, width: 0.25, height: 0.5)
    static let note = PromptNote(
        id: "n", text: "Bigger", target: .control(control),
        screen: DeviceScreen(udid: "U", name: "iPhone 17", width: 402, height: 874, mark: "ff"), image: 1)

    private func json(_ value: some Encodable) throws -> String {
        let encoder = PercolatorJSON.encoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try PercolatorJSON.decoder().decode(type, from: Data(json.utf8))
    }

    @Test(arguments: [
        (Request.simulatorNotesList(SimulatorNotesTarget(sessionID: session, tabID: tab)), #""simulator.notes.list","params":{"sessionID":"h:s","tabID":"h:m"}"#),
        (.simulatorNotesAdd(SimulatorNoteAddParams(sessionID: session, tabID: tab, udid: "U", x: 0.5, y: 0.25, text: "t")),
         #""simulator.notes.add","params":{"sessionID":"h:s","tabID":"h:m","text":"t","udid":"U","x":0.5,"y":0.25}"#),
        (.simulatorNotesEdit(SimulatorNoteEditParams(sessionID: session, tabID: tab, id: "n", text: "t")),
         #""simulator.notes.edit","params":{"id":"n","sessionID":"h:s","tabID":"h:m","text":"t"}"#),
        (.simulatorNotesRemove(SimulatorNoteTarget(sessionID: session, tabID: tab, id: "n")),
         #""simulator.notes.remove","params":{"id":"n","sessionID":"h:s","tabID":"h:m"}"#),
        (.simulatorNotesClear(SimulatorNotesTarget(sessionID: session, tabID: tab)), #""simulator.notes.clear","params":{"sessionID":"h:s","tabID":"h:m"}"#),
        (.simulatorNotesSetAgent(SimulatorNoteAgentParams(sessionID: session, tabID: tab, agentID: agent("a"))),
         #""simulator.notes.setAgent","params":{"agentID":"h:a","sessionID":"h:s","tabID":"h:m"}"#),
        (.simulatorNotesSend(SimulatorNoteSendParams(sessionID: session, tabID: tab, message: "m", lastViewed: agent("a"), delivery: .afterTurn)),
         #""simulator.notes.send","params":{"delivery":"afterTurn","lastViewed":"h:a","message":"m","sessionID":"h:s","tabID":"h:m"}"#),
    ])
    func requestsAreGoldenAndGated(request: Request, golden: String) throws {
        let text = try json(Envelope.request(id: 1, request))
        #expect(text == #"{"id":1,"method":\#(golden),"type":"req"}"#)
        #expect(try decode(Envelope.self, text) == .request(id: 1, request))
        #expect(ProtocolFeature.refusal(for: request, peerVersion: 250)?.code == .unsupported)
        #expect(ProtocolFeature.refusal(for: request, peerVersion: 252) == nil)
    }

    @Test func answersAndTheEventRoundTrip() throws {
        let notes = SimulatorNotes(sessionID: Self.session, tabID: Self.tab, notes: [Self.note])
        let picked = SimulatorNoteAddParams(sessionID: Self.session, tabID: Self.tab, udid: "U", x: 0, y: 0, control: Self.control, text: "t")
        let envelopes: [Envelope] = [
            .response(id: 1, .simulatorNotes(notes)), .response(id: 1, .simulatorNote(Self.note)), .request(id: 1, .simulatorNotesAdd(picked)),
            .event(SequencedEvent(seq: 1, event: .simulatorNotes(notes))),
        ]
        for envelope in envelopes { #expect(try decode(Envelope.self, json(envelope)) == envelope) }
    }

    @Test func aMalformedControlOrScreenKeepsTheNote() throws {
        let note = try decode(PromptNote.self, #"{"id":"n","text":"Bigger","target":{"kind":"control","control":{"app":7}},"screen":{"udid":7}}"#)
        #expect(note == PromptNote(id: "n", text: "Bigger", target: .unknown("control")))
    }

    @Test func aSendReadsAnUnknownDeliveryAsNone() throws {
        #expect(try decode(SimulatorNoteSendParams.self, #"{"sessionID":"h:s","tabID":"h:m","delivery":"later"}"#)
            == SimulatorNoteSendParams(sessionID: Self.session, tabID: Self.tab))
    }

    @Test func aTabReadsItsNoteFieldsTolerantly() throws {
        let tab = SimulatorTab(id: Self.tab, udid: "U", openedBy: Self.agent("a"), notesAgent: Self.agent("b"), noteCount: 2)
        #expect(try decode(SimulatorTab.self, json(tab)) == tab)
        #expect(try decode(SimulatorTab.self, #"{"id":"h:m","openedBy":7,"notesAgent":"nohost","noteCount":0}"#) == SimulatorTab(id: Self.tab))
        let agents = ["a", "b"].map { Agent(id: Self.agent($0), conversationID: nil, previousConversationIDs: []) }
        #expect(tab.noteRecipient(among: agents, lastViewed: nil) == Self.agent("b"))
    }

    @Test func notesOfAControlCountTheirText() {
        var long = Self.note
        long.screen?.name += "1234"
        #expect(long.textBytes == Self.note.textBytes + 4)
        long.target = .control(AppControl(app: "Shop", role: "Button", label: "Save!", identifier: "save", x: 0, y: 0, width: 0, height: 0))
        #expect(long.textBytes == Self.note.textBytes + 5)
    }
}

/// Which control a note is on, and where it is now.
@Suite(.timeLimit(.minutes(1))) struct SimulatorControlRulesTests {
    static func element(
        _ role: String, _ label: String? = nil, id: String? = nil, value: String? = nil, _ x: Double, _ y: Double, _ w: Double, _ h: Double
    ) -> SimulatorUIElement {
        SimulatorUIElement(role: role, label: label, value: value, identifier: id, x: x, y: y, w: w, h: h, enabled: true)
    }
    static func tree(_ elements: [SimulatorUIElement], app: String? = "Shop") -> SimulatorUITree {
        SimulatorUITree(width: 400, height: 800, elements: elements, app: app)
    }
    static let screen = tree([
        element("Group", "Row", 0, 0, 1, 0.5), element("Button", "Buy", id: "buy", 0.1, 0.1, 0.4, 0.2), element("Image", "Star", 0.2, 0.15, 0.1, 0.1),
    ])

    @Test func thePointPicksTheSmallestControl() {
        #expect(Self.screen.control(atX: 0.25, y: 0.2)?.label == "Star")
        #expect(Self.screen.control(atX: 0.45, y: 0.2)?.label == "Buy")
        #expect(Self.screen.control(atX: 0.9, y: 0.4)?.label == "Row")
        #expect(Self.screen.control(atX: 0.9, y: 0.9) == nil)
        #expect(Self.screen.spot(atX: 0.9, y: 0.9) == .spot(x: 0.9, y: 0.9, app: "Shop"))
        let twins = Self.tree([Self.element("Button", "Under", 0, 0, 1, 1), Self.element("Button", "Over", 0, 0, 1, 1)])
        #expect(twins.control(atX: 0.5, y: 0.5)?.label == "Over")
    }

    @Test func largerAndSmallerStepThroughTheControls() throws {
        let star = try #require(Self.screen.control(atX: 0.25, y: 0.2))
        let buy = try #require(Self.screen.larger(than: star))
        let row = try #require(Self.screen.larger(than: buy))
        #expect([buy.label, row.label] == ["Buy", "Row"])
        #expect(Self.screen.larger(than: row) == nil)
        #expect(Self.screen.smaller(than: row, x: 0.25, y: 0.2) == buy)
        #expect(Self.screen.smaller(than: buy) == star)
        #expect(Self.screen.smaller(than: buy, x: 0.45, y: 0.2) == nil)
        #expect(Self.screen.smaller(than: star) == nil)
    }

    @Test func aControlIsFoundAgainByIdentifierElseByTypeAndLabel() throws {
        let buy = try #require(Self.screen.control(atX: 0.45, y: 0.2)), star = try #require(Self.screen.control(atX: 0.25, y: 0.2))
        let moved = Self.tree([
            Self.element("Button", "Bought", id: "buy", 0.1, 0.6, 0.4, 0.2), Self.element("Image", "Star", 0.2, 0.7, 0.1, 0.1),
        ])
        #expect(moved.find(buy)?.y == 0.6)
        #expect(moved.find(star)?.y == 0.7)
        // The label alone is not enough once there was an identifier, nor the type alone.
        #expect(Self.tree([Self.element("Button", "Buy", 0.1, 0.1, 0.4, 0.2)]).find(buy) == nil)
        #expect(Self.tree([Self.element("Button", "Star", 0.2, 0.15, 0.1, 0.1)]).find(star) == nil)
    }

    /// Two rows alike: scrolled by one, the other row lies where the first was; scrolled further, only the other is left.
    @Test func amongSeveralAlikeNoNameFindsOne() {
        func rows(_ places: Double...) -> SimulatorUITree { Self.tree(places.map { Self.element("Button", "Delete", 0, $0, 1, 0.1) }) }
        let both = rows(0.1, 0.2), second = AppControl(both.elements[1], app: "Shop")
        #expect(both.find(second) == nil && both.mark(of: second) == both.mark)
        #expect(both.follow(second) == second)
        #expect(rows(0.15, 0.25).follow(second) == nil)
        #expect(rows(0.6).follow(second, from: both) == nil, "the one left may be the other")
        #expect(rows(0.6).follow(second, from: rows(0.2))?.y == 0.6)
        #expect(rows(0.2).mark(of: second) == nil, "alone it is found by its name")
        let nameless = AppControl(Self.element("Image", nil, 0, 0, 0.1, 0.1), app: "Shop")
        let image = Self.tree([Self.element("Image", nil, 0, 0, 0.1, 0.1)])
        #expect(image.follow(nameless) == nameless && image.find(nameless) == nil && image.mark(of: nameless) == image.mark)
        #expect(Self.tree([Self.element("Image", nil, 0, 0.5, 0.1, 0.1)]).follow(nameless) == nil)
    }

    /// A timer's words are others at every look.
    @Test func aControlWhoseWordsChangeIsFollowedByItsPlace() {
        let time = AppControl(Self.element("StaticText", "00:12", 0, 0.1, 1, 0.1), app: "Shop")
        let later = Self.tree([Self.element("StaticText", "00:13", 0, 0.1, 1, 0.1)])
        #expect(later.follow(time)?.label == "00:13" && later.find(time) == nil)
        #expect(Self.tree(later.elements, app: "Mail").follow(time) == nil)
        #expect(Self.tree([Self.element("Button", "00:13", 0, 0.1, 1, 0.1)]).follow(time) == nil, "another type")
        #expect(Self.tree([Self.element("StaticText", "00:13", id: "t", 0, 0.1, 1, 0.1)]).follow(time) == nil, "an identifier is another's")
        #expect(Self.tree([Self.element("StaticText", "00:13", 0, 0.5, 1, 0.1)]).follow(time) == nil, "elsewhere")
        #expect(later.follow(.spot(x: 0.5, y: 0.1, app: "Shop")) == nil)
    }

    @Test func anotherAppsControlIsNotIt() {
        let buy = AppControl(Self.screen.elements[1], app: "Shop")
        #expect(Self.tree(Self.screen.elements, app: "Mail").find(buy) == nil)
        #expect(Self.tree(Self.screen.elements, app: nil).find(buy) != nil)
        #expect(Self.screen.find(.spot(x: 0.2, y: 0.2, app: "Shop")) == nil)
    }

    @Test func theMarkFollowsNamesAndPlacesButNoValues() {
        func mark(_ element: SimulatorUIElement, app: String? = "Shop") -> String { Self.tree([element], app: app).mark }
        let field = Self.element("TextField", "Name", value: "a", 0, 0, 1, 0.1)
        #expect(mark(field) == mark(Self.element("TextField", "Name", value: "secret", 0, 0, 1, 0.1)))
        #expect(mark(field) != mark(Self.element("TextField", "Name", 0, 0.1, 1, 0.1)))
        #expect(mark(field) != mark(Self.element("TextField", "Mail", 0, 0, 1, 0.1)))
        #expect(mark(field) != mark(field, app: "Mail"))
        // Stored with notes: never changes between builds.
        #expect(Self.tree([], app: nil).mark == "72f8644480490683")
        #expect(mark(Self.element("Button", "a", .nan, .infinity, 1, 1)).isEmpty == false)
    }

    @Test func theAppsTextIsCleanedAndCapped() {
        let control = AppControl(Self.element("Button", "a\nb\u{202E}c" + String(repeating: "é", count: 400), value: "typed", 0, 0, 1, 1), app: "S\u{0}hop")
        #expect(control.label.hasPrefix("a bcé") && control.label.utf8.count <= AppControl.maxTextBytes)
        #expect(control.app == "S hop")
        #expect(!control.label.contains("typed"))
    }
}
