import Foundation
import Testing
@testable import PercolatorProtocol

/// Notes on page elements (#1644, ADR 0069), protocol 250.
@Suite(.timeLimit(.minutes(1))) struct PageNotesWireTests {
    static let host = HostID(rawValue: "h")
    static let tab = BrowserTabID(host: host, local: "b")
    static let session = SessionID(host: host, local: "s")
    static func agent(_ local: String) -> AgentID { AgentID(host: host, local: local) }
    static let element = PageElement(selector: ["#save"], tag: "button", label: "Save", x: 0.1, y: 0.2, width: 0.3, height: 0.4)
    static let note = PromptNote(
        id: "n", text: "Bigger", target: .element(element),
        view: PageView(url: "https://a.test/", width: 800, height: 600, scrollX: 0, scrollY: 10), image: 1)

    private func json(_ value: some Encodable) throws -> String {
        let encoder = PercolatorJSON.encoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try PercolatorJSON.decoder().decode(type, from: Data(json.utf8))
    }

    @Test(arguments: [
        (Request.browserNotesLookup(BrowserNoteLookupParams(tabID: tab, query: PageElementQuery(x: 0.5, y: 0.25), hover: true)),
         #""browser.notes.lookup","params":{"hover":true,"query":{"x":0.5,"y":0.25},"tabID":"h:b"}"#),
        (.browserNotesList(BrowserTabTarget(tabID: tab)), #""browser.notes.list","params":{"tabID":"h:b"}"#),
        (.browserNotesAdd(BrowserNoteAddParams(tabID: tab, query: PageElementQuery(selector: ["#a"], move: .parent), text: "t")),
         ##""browser.notes.add","params":{"query":{"move":"parent","selector":["#a"]},"tabID":"h:b","text":"t"}"##),
        (.browserNotesEdit(BrowserNoteEditParams(tabID: tab, id: "n", text: "t")), #""browser.notes.edit","params":{"id":"n","tabID":"h:b","text":"t"}"#),
        (.browserNotesRemove(BrowserNoteTarget(tabID: tab, id: "n")), #""browser.notes.remove","params":{"id":"n","tabID":"h:b"}"#),
        (.browserNotesClear(BrowserTabTarget(tabID: tab)), #""browser.notes.clear","params":{"tabID":"h:b"}"#),
        (.browserNotesSetAgent(BrowserNoteAgentParams(tabID: tab, agentID: agent("a"))), #""browser.notes.setAgent","params":{"agentID":"h:a","tabID":"h:b"}"#),
        (.browserNotesSend(BrowserNoteSendParams(tabID: tab, message: "m", lastViewed: agent("a"), delivery: .afterTurn)),
         #""browser.notes.send","params":{"delivery":"afterTurn","lastViewed":"h:a","message":"m","tabID":"h:b"}"#),
    ])
    func requestsAreGoldenAndGated(request: Request, golden: String) throws {
        let text = try json(Envelope.request(id: 1, request))
        #expect(text == #"{"id":1,"method":\#(golden),"type":"req"}"#)
        #expect(try decode(Envelope.self, text) == .request(id: 1, request))
        #expect(ProtocolFeature.refusal(for: request, peerVersion: 249)?.code == .unsupported)
        #expect(ProtocolFeature.refusal(for: request, peerVersion: 250) == nil)
    }

    @Test func answersAndTheEventRoundTrip() throws {
        let notes = BrowserNotes(sessionID: Self.session, tabID: Self.tab, notes: [Self.note])
        let found = BrowserNoteFound(view: Self.note.view, element: Self.element)
        let envelopes: [Envelope] = [
            .response(id: 1, .browserNotes(notes)), .response(id: 1, .browserNote(Self.note)), .response(id: 1, .browserNoteFound(found)),
            .event(SequencedEvent(seq: 1, event: .browserNotes(notes))),
        ]
        for envelope in envelopes { #expect(try decode(Envelope.self, json(envelope)) == envelope) }
    }

    @Test func anUnknownTargetKeepsItsNote() throws {
        for target in [#"{"kind":"simulator","node":{"a":1}}"#, #"{"kind":"element","element":{"tag":7}}"#, "7", "null"] {
            let note = try decode(PromptNote.self, #"{"id":"n","text":"Bigger","target":\#(target)}"#)
            #expect(note.text == "Bigger")
            guard case .unknown = note.target else { Issue.record("read \(target) as an element"); continue }
        }
        let newer = try decode(PromptNoteTarget.self, #"{"kind":"simulator","node":{}}"#)
        #expect(newer == .unknown("simulator"))
        #expect(try json(newer) == #"{"kind":"simulator"}"#)
    }

    /// The message must always decode: bad notes leave a plain prompt.
    @Test func malformedNotesNeverFailAMessage() throws {
        for notes in ["7", "{}", #"{"notes":[]}"#, #"{"notes":[{"id":1}]}"#, "null"] {
            #expect(try decode(UserMessage.self, #"{"id":"u","text":"t","notes":\#(notes)}"#).notes == nil)
            let queued = try decode(QueuedPrompt.self, #"{"id":"q","text":"t","queuedAt":"1970-01-01T00:00:00.000Z","notes":\#(notes)}"#)
            #expect(queued.notes == nil && queued.text == "t")
        }
        let kept = try decode(PromptNotes.self, #"{"notes":[{"id":1},{"id":"n","text":"t"}]}"#)
        #expect(kept.notes.map(\.id) == ["n"])
    }

    @Test func aTabReadsItsNoteFieldsTolerantly() throws {
        let tab = BrowserTab(id: Self.tab, url: "", openedBy: Self.agent("a"), notesAgent: Self.agent("b"), noteCount: 2)
        #expect(try decode(BrowserTab.self, json(tab)) == tab)
        let bad = try decode(BrowserTab.self, #"{"id":"h:b","url":"","openedBy":7,"notesAgent":"nohost","noteCount":-1}"#)
        #expect(bad == BrowserTab(id: Self.tab, url: ""))
    }

    /// The picked agent alone, even once it closed; else the opener, then the last viewed, a closed one passed over.
    @Test func theRecipientRule() {
        let agents = ["a", "b", "c"].map { Agent(id: Self.agent($0), conversationID: nil, previousConversationIDs: []) }
        var tab = BrowserTab(id: Self.tab, url: "", openedBy: Self.agent("a"), notesAgent: Self.agent("b"))
        #expect(tab.noteRecipient(among: agents, lastViewed: Self.agent("c")) == Self.agent("b"))
        #expect(tab.noteRecipient(among: [agents[0], agents[2]], lastViewed: Self.agent("c")) == nil)
        tab.notesAgent = nil
        #expect(tab.noteRecipient(among: [agents[2]], lastViewed: Self.agent("c")) == Self.agent("c"))
        #expect(tab.noteRecipient(among: [agents[2]], lastViewed: Self.agent("gone")) == nil)
        #expect(tab.noteRecipient(among: agents, lastViewed: Self.agent("c")) == Self.agent("a"))
    }

    @Test func personTextLeavesThePageOut() {
        let message = UserMessage(id: "u", text: "page text", parentToolUseID: nil, notes: PromptNotes(message: "Fix these", notes: [Self.note]))
        #expect(message.personText == "Fix these\nBigger")
        #expect(UserMessage(id: "u", text: "plain", parentToolUseID: nil).personText == "plain")
    }

    /// Notes count toward the queue's limit, so a full queue still fits a frame.
    @Test func notesCountTowardTheQueue() throws {
        var element = Self.element
        element.html = String(repeating: "\u{1}", count: PromptQueue.maxTotalTextBytes / 2)
        let notes = PromptNotes(notes: [PromptNote(id: "n", text: "t", target: .element(element))])
        var queue = PromptQueue(items: [QueuedPrompt(id: "q", text: "t", queuedAt: Date(timeIntervalSince1970: 0), notes: notes)])
        #expect(queue.hasRoom(for: "t"))
        #expect(!queue.hasRoom(for: "t", notes: notes))
        #expect(try PercolatorJSON.encoder().encode(queue).count <= PromptQueue.maxEncodedBytes)
        queue.items.append(QueuedPrompt(id: "r", text: "t", queuedAt: Date(timeIntervalSince1970: 0), notes: notes))
        #expect(try decode(PromptQueue.self, json(queue)).items.map(\.id) == ["q"])
    }
}
