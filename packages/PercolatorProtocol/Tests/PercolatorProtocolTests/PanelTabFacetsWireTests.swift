import Foundation
import Testing
@testable import PercolatorProtocol

/// What a client draws a panel tab with before (or without) its tree (205, #1419, ADR 0050): the tab's title, symbol and
/// badge, the view's folder and problem, and `panel.refresh`.
@Suite(.timeLimit(.minutes(1))) struct PanelTabFacetsWireTests {
    static let session = PanelWireTests.session
    static let tab = PanelWireTests.tab

    private func json(_ value: some Encodable) throws -> String {
        String(decoding: try PercolatorJSON.encoder().encode(value), as: UTF8.self)
    }

    private func decode<T: Decodable>(_ type: T.Type, _ text: String) throws -> T {
        try PercolatorJSON.decoder().decode(type, from: Data(text.utf8))
    }

    @Test func aTabCarriesItsTitleSymbolAndBadge() throws {
        let tab = PanelTab(
            id: Self.tab, panel: "prs", title: "Pull requests", symbol: "arrow.triangle.pull",
            badge: PanelBadge(text: "3", role: .attention))
        let text = try json(tab)
        #expect(text == #"{"badge":{"role":"attention","text":"3"},"id":"h:pn1","panel":"prs","symbol":"arrow.triangle.pull","title":"Pull requests"}"#)
        #expect(try decode(PanelTab.self, text) == tab)
    }

    @Test func anOlderTabReadsWithoutFacetsAndMalformedOnesReadNil() throws {
        let older = try decode(PanelTab.self, #"{"id":"h:pn1","panel":"prs"}"#)
        #expect(older.title == nil && older.symbol == nil && older.badge == nil)
        let garbled = try decode(PanelTab.self, #"{"id":"h:pn1","panel":"prs","title":4,"symbol":[],"badge":{"role":"error"}}"#)
        #expect(garbled.title == nil && garbled.symbol == nil && garbled.badge == nil)
    }

    @Test func aViewCarriesItsFolderAndProblem() throws {
        let view = PanelView(sessionID: Self.session, tabID: Self.tab, folder: "/h/panels/prs", problem: .needsNewer)
        let text = try json(view)
        #expect(text == #"{"folder":"/h/panels/prs","problem":"needsNewer","running":false,"sessionID":"h:s","tabID":"h:pn1"}"#)
        #expect(try decode(PanelView.self, text) == view)
        #expect(try decode(PanelView.self, #"{"sessionID":"h:s","tabID":"h:pn1","problem":"notFound"}"#).problem == .notFound)
    }

    @Test func anUnknownProblemReadsNil() throws {
        let view = try decode(PanelView.self, #"{"sessionID":"h:s","tabID":"h:pn1","problem":"exploded","folder":3}"#)
        #expect(view.problem == nil)
        #expect(view.folder == nil)
    }

    /// A client's own confirmation (⌘⌫ on an action without one) encodes as a program's would.
    @Test func aClientMadeConfirmationRoundTrips() throws {
        let confirm = PanelConfirm(title: "Delete", message: "Gone for good", button: "Delete")
        #expect(try json(confirm) == #"{"button":"Delete","message":"Gone for good","title":"Delete"}"#)
        #expect(try decode(PanelConfirm.self, try json(confirm)) == confirm)
        #expect(PanelConfirm(title: "Close").message == nil)
    }

    @Test func panelRefreshIsPinned() throws {
        let refresh = Envelope.request(id: 8, .panelRefresh(PanelTabTarget(sessionID: Self.session, tabID: Self.tab)))
        #expect(try json(refresh) == #"{"id":8,"method":"panel.refresh","params":{"sessionID":"h:s","tabID":"h:pn1"},"type":"req"}"#)
        #expect(try decode(Envelope.self, try json(refresh)) == refresh)
        #expect(ProtocolFeature.isSupported(method: "panel.refresh", byPeer: 204) == false)
        #expect(ProtocolFeature.isSupported(method: "panel.refresh", byPeer: 205))
    }
}
