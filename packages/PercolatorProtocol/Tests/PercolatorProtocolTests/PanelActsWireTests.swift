import Foundation
import Testing
@testable import PercolatorProtocol

/// Panel actions on the wire (207, #1424): `panel.act`'s key and pick, its `panelActed` answer, a view's acts, a callback's
/// `then` and a confirmation's `destructive`.
@Suite(.timeLimit(.minutes(1))) struct PanelActsWireTests {
    static let host = HostID(rawValue: "h")
    static let session = SessionID(host: host, local: "s")
    static let tab = PanelTabID(host: host, local: "pn1")
    static let project = ProjectID(host: host, local: "p")

    private func json(_ value: some Encodable) throws -> String {
        String(decoding: try PercolatorJSON.encoder().encode(value), as: UTF8.self)
    }

    private func decode<T: Decodable>(_ type: T.Type, _ text: String) throws -> T {
        try PercolatorJSON.decoder().decode(type, from: Data(text.utf8))
    }

    private func roundTrip<T: Codable & Equatable>(_ value: T) throws -> T {
        try PercolatorJSON.decoder().decode(T.self, from: PercolatorJSON.encoder().encode(value))
    }

    @Test func anActCarriesItsKeyAndAPickItsTokenAndProject() throws {
        let act = Envelope.request(id: 4, .panelAct(PanelActParams(
            sessionID: Self.session, tabID: Self.tab, input: .pick(token: "t1", project: Self.project), key: "panel-action-r1-0")))
        #expect(try json(act) == #"{"id":4,"method":"panel.act","params":{"input":{"kind":"pick","project":"h:p","token":"t1"},"key":"panel-action-r1-0","sessionID":"h:s","tabID":"h:pn1"},"type":"req"}"#)
        #expect(try roundTrip(act) == act)
        // A key that isn't a string reads nil; the click still decodes.
        let odd = try decode(PanelActParams.self, #"{"sessionID":"h:s","tabID":"h:pn1","input":{"kind":"detail","row":"r"},"key":3}"#)
        #expect(odd.key == nil && odd.input == .detail(row: "r"))
        #expect(throws: DecodingError.self) { try decode(PanelUserInput.self, #"{"kind":"pick","token":"t"}"#) }
    }

    @Test func everyEffectIsPinnedAndAnUnknownOneReadsNothingToDo() throws {
        let effects: [(PanelClientEffect, String)] = [
            (.copy("main"), #"{"kind":"copy","text":"main"}"#),
            (.show(Self.session), #"{"kind":"show","sessionID":"h:s"}"#),
            (.pickProject(token: "t", remote: "https://x/r.git", projects: [Self.project]),
             #"{"kind":"pickProject","projects":["h:p"],"remote":"https://x/r.git","token":"t"}"#),
            (.settings, #"{"kind":"settings"}"#),
        ]
        for (effect, pinned) in effects {
            #expect(try json(effect) == pinned)
            #expect(try roundTrip(PanelActed(effect: effect)) == PanelActed(effect: effect))
        }
        let answer = Envelope.response(id: 5, .panelActed(PanelActed(effect: .copy("x"))))
        #expect(try json(answer) == #"{"id":5,"ok":true,"result":{"kind":"panelActed","value":{"effect":{"kind":"copy","text":"x"}}},"type":"res"}"#)
        #expect(try json(PanelActed()) == "{}")
        #expect(try decode(PanelActed.self, #"{"effect":{"kind":"teleport"}}"#) == PanelActed())
        // A pick list with a bad entry keeps the rest.
        let picked = try decode(PanelClientEffect.self, #"{"kind":"pickProject","token":"t","remote":"r","projects":["h:p",7]}"#)
        #expect(picked == .pickProject(token: "t", remote: "r", projects: [Self.project]))
    }

    /// 264, #1695.
    @Test func anAnswerNamesTheTabItOpenedAndAMalformedOneReadsNil() throws {
        let opened = PanelActed(openedTab: .browser(BrowserTabID(host: Self.host, local: "b")))
        #expect(try json(opened) == #"{"openedTab":{"id":"h:b","kind":"browser"}}"#)
        #expect(try roundTrip(opened) == opened)
        for malformed in ["7", #""browser""#, "null", "[]"] {
            #expect(try decode(PanelActed.self, #"{"effect":{"kind":"settings"},"openedTab":\#(malformed)}"#) == PanelActed(effect: .settings), "\(malformed)")
        }
    }

    @Test func anInsertCarriesTextOrOneAttachmentNeverBoth() throws {
        let agent = AgentID(host: Self.host, local: "a")
        let text = PanelClientEffect.insert(PanelComposerInsert(agentID: agent, content: .text("Fix #12")))
        #expect(try json(text) == #"{"insert":{"agentID":"h:a","text":"Fix #12"},"kind":"insert"}"#)
        #expect(try roundTrip(PanelActed(effect: text)) == PanelActed(effect: text))
        let info = AttachmentInfo(id: AttachmentID(hashing: Data("abc".utf8)), name: "a.swift", kind: .file, mimeType: "text/plain", size: 3)
        let file = PanelClientEffect.insert(PanelComposerInsert(agentID: agent, content: .attachment(info)))
        #expect(try roundTrip(PanelActed(effect: file)) == PanelActed(effect: file))
        #expect(try json(file).contains(#""attachment":{"#))
        // Both, or neither: nothing to do (an older or broken daemon), never a guess.
        #expect(try decode(PanelActed.self, #"{"effect":{"kind":"insert","insert":{"agentID":"h:a"}}}"#) == PanelActed())
        let both = #"{"effect":{"kind":"insert","insert":{"agentID":"h:a","text":"x","attachment":{"id":"\#(String(repeating: "ab", count: 32))","name":"n","kind":"file","mimeType":"m","size":1}}}}"#
        #expect(try decode(PanelActed.self, both) == PanelActed())
    }

    @Test func aRunTerminalCarriesItsPanelLinkAndAMalformedOneReadsNil() throws {
        let link = PanelRunLink(tabID: Self.tab, name: "Tests", closeOnSuccess: true)
        #expect(try json(link) == #"{"closeOnSuccess":true,"name":"Tests","tabID":"h:pn1"}"#)
        let base = #"{"id":"h:t","name":"zsh","cwd":"/","state":"running","createdAt":"1970-01-01T00:00:00.000Z""#
        let info = try decode(TerminalInfo.self, base + #","panelRun":{"tabID":"h:pn1","name":"Tests"}}"#)
        #expect(info.panelRun == PanelRunLink(tabID: Self.tab, name: "Tests"))
        #expect(try roundTrip(info) == info)
        #expect(try decode(TerminalInfo.self, base + #","panelRun":{"name":"Tests"}}"#).panelRun == nil)
        #expect(try decode(TerminalInfo.self, base + #","panelRun":"Tests"}"#).panelRun == nil)
        #expect(try decode(TerminalInfo.self, base + "}").panelRun == nil)
    }

    @Test func aViewsActsArePinnedAndBadEntriesDropped() throws {
        let view = PanelView(sessionID: Self.session, tabID: Self.tab, acts: ["a": .running, "b": .failed("No network")])
        #expect(try json(view) == #"{"acts":{"a":{"state":"running"},"b":{"message":"No network","state":"failed"}},"running":false,"sessionID":"h:s","tabID":"h:pn1"}"#)
        #expect(try roundTrip(view) == view)
        let lossy = try decode(PanelView.self, #"{"sessionID":"h:s","tabID":"h:pn1","acts":{"a":{"state":"sleeping"},"b":{"state":"failed"},"c":1}}"#)
        #expect(lossy.acts == ["b": .failed("")])
        let none = try decode(PanelView.self, #"{"sessionID":"h:s","tabID":"h:pn1","acts":{"a":{"state":"zzz"}}}"#)
        #expect(none.acts == nil)
        #expect(try decode(PanelView.self, #"{"sessionID":"h:s","tabID":"h:pn1","acts":[1]}"#).acts == nil)
    }

    @Test func aTreeCarriesItsThenAndAMalformedOneReadsNil() throws {
        let tree = try decode(PanelTree.self, #"{"panelAPI":1,"body":{"kind":"loading"},"then":{"verb":"copy","text":"x"}}"#)
        #expect(tree.then == PanelVerb(verb: "copy", arguments: ["text": .string("x")]))
        #expect(try json(tree) == #"{"body":{"kind":"loading"},"panelAPI":1,"then":{"text":"x","verb":"copy"}}"#)
        #expect(try decode(PanelTree.self, #"{"panelAPI":1,"body":{"kind":"loading"},"then":{"text":"x"}}"#).then == nil)
    }

    @Test func aTreeCarriesStaleAndAMalformedOneReadsNil() throws {
        let tree = try decode(PanelTree.self, #"{"panelAPI":1,"body":{"kind":"loading"},"stale":true}"#)
        #expect(tree.stale == true)
        #expect(try json(tree) == #"{"body":{"kind":"loading"},"panelAPI":1,"stale":true}"#)
        #expect(try decode(PanelTree.self, #"{"panelAPI":1,"body":{"kind":"loading"},"stale":"yes"}"#).stale == nil)
    }

    @Test func aConfirmationIsDestructiveAsWrittenElseByTheActionsStyle() throws {
        let plain = try decode(PanelAction.self, #"{"title":"Close","action":{"verb":"refresh"},"confirm":{"title":"Sure?"}}"#)
        let styled = try decode(PanelAction.self, #"{"title":"Delete","style":"destructive","action":{"verb":"refresh"},"confirm":{"title":"Sure?"}}"#)
        let marked = try decode(
            PanelAction.self, #"{"title":"Discard","style":"primary","action":{"verb":"refresh"},"confirm":{"title":"Sure?","destructive":true}}"#)
        let unmarked = try decode(
            PanelAction.self, #"{"title":"Delete","style":"destructive","action":{"verb":"refresh"},"confirm":{"title":"Sure?","destructive":false}}"#)
        #expect(plain.confirm?.isDestructive(for: plain) == false)
        #expect(styled.confirm?.isDestructive(for: styled) == true)
        #expect(marked.confirm?.isDestructive(for: marked) == true)
        #expect(unmarked.confirm?.isDestructive(for: unmarked) == false)
        #expect(try decode(PanelConfirm.self, #"{"title":"t","destructive":"yes"}"#).destructive == nil)
        #expect(try json(PanelConfirm(title: "t", destructive: true)) == #"{"destructive":true,"title":"t"}"#)
    }

    @Test func panelActionGoneRoundTrips() throws {
        #expect(try decode(ProtocolError.Code.self, #""panelActionGone""#) == .panelActionGone)
    }
}
