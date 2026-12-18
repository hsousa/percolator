import Foundation
import Testing
@testable import PercolatorProtocol

/// Panel pictures on the wire (211, #1427, ADR 0052): `panel_check`'s screenshot ask and answer, the `panel.render`
/// envelope and `panel.render.answer`.
@Suite(.timeLimit(.minutes(1))) struct PanelRenderWireTests {
    static let session = SessionID(host: HostID(rawValue: "h"), local: "s")

    private func json(_ value: some Encodable) throws -> String {
        String(decoding: try PercolatorJSON.encoder().encode(value), as: UTF8.self)
    }

    private func decode<T: Decodable>(_ type: T.Type, _ text: String) throws -> T {
        try PercolatorJSON.decoder().decode(type, from: Data(text.utf8))
    }

    private func roundTrip<T: Codable & Equatable>(_ value: T) throws -> T {
        try PercolatorJSON.decoder().decode(T.self, from: PercolatorJSON.encoder().encode(value))
    }

    private var tree: PanelTree {
        get throws { try decode(PanelTree.self, #"{"panelAPI":1,"body":{"kind":"loading"}}"#) }
    }

    @Test func aCheckCarriesItsScreenshotAsk() throws {
        let params = PanelCheckParams(sessionID: Self.session, panel: "git", screenshot: PanelPictureRequest(width: 400, appearance: .dark))
        let envelope = Envelope.request(id: 1, .panelCheck(params))
        #expect(try json(envelope)
            == #"{"id":1,"method":"panel.check","params":{"panel":"git","screenshot":{"appearance":"dark","width":400},"sessionID":"h:s"},"type":"req"}"#)
        #expect(try roundTrip(envelope) == envelope)
        #expect(try json(PanelPictureRequest()) == "{}")
    }

    @Test func aPictureAskResolvesDefaultsAndClamps() {
        let bare = PanelPictureRequest()
        #expect(bare.resolvedWidth == PanelPictureRequest.defaultWidth)
        #expect(bare.resolvedHeight == PanelPictureRequest.defaultHeight)
        #expect(bare.resolvedAppearance == .light)
        let wild = PanelPictureRequest(width: 5, height: 1_000_000)
        #expect(wild.resolvedWidth == PanelPictureRequest.sizeRange.lowerBound)
        #expect(wild.resolvedHeight == PanelPictureRequest.sizeRange.upperBound)
    }

    @Test func aCheckedAnswerCarriesThePictureOrWhyNot() throws {
        let png = Data([0x89, 0x50, 0x4E, 0x47])
        let pictured = PanelCheckResult(tree: try tree, picture: png)
        #expect(try json(pictured) == #"{"picture":"iVBORw==","tree":{"body":{"kind":"loading"},"panelAPI":1}}"#)
        #expect(try roundTrip(pictured) == pictured)
        let missing = PanelCheckResult(tree: try tree, pictureProblem: "No Mac app is connected")
        #expect(try roundTrip(missing) == missing)
        let hostile = try decode(PanelCheckResult.self, #"{"picture":7,"pictureProblem":["x"],"stderr":"s"}"#)
        #expect(hostile.picture == nil && hostile.pictureProblem == nil && hostile.stderr == "s")
    }

    @Test func theRenderEnvelopeRoundTrips() throws {
        let render = PanelRender(token: "t1", tree: try tree, state: ["q": .string("x")], width: 900, height: 700, appearance: .light)
        let envelope = Envelope.panelRender(render)
        #expect(try json(envelope)
            == #"{"payload":{"appearance":"light","height":700,"state":{"q":"x"},"token":"t1","tree":{"body":{"kind":"loading"},"panelAPI":1},"width":900},"type":"panel.render"}"#)
        #expect(try roundTrip(envelope) == envelope)
    }

    @Test func anUnreadableRenderStillGivesItsToken() {
        let newer = Frame(kind: .control, payload: Data(#"{"payload":{"appearance":"sepia","token":"t9"},"type":"panel.render"}"#.utf8))
        let other = Frame(kind: .control, payload: Data(#"{"payload":{"token":"t9"},"type":"nonce"}"#.utf8))
        let garbage = Frame(kind: .control, payload: Data("{".utf8))
        #expect(PanelRender.token(inUndecodable: newer) == "t9")
        #expect(PanelRender.token(inUndecodable: other) == nil)
        #expect(PanelRender.token(inUndecodable: garbage) == nil)
    }

    @Test func theAnswerRequestRoundTrips() throws {
        let drawn = Envelope.request(id: 3, .panelRenderAnswer(PanelRenderAnswerParams(token: "t1", png: Data([1, 2]))))
        #expect(try json(drawn) == #"{"id":3,"method":"panel.render.answer","params":{"png":"AQI=","token":"t1"},"type":"req"}"#)
        #expect(try roundTrip(drawn) == drawn)
        let failed = Envelope.request(id: 4, .panelRenderAnswer(PanelRenderAnswerParams(token: "t1", error: "no window")))
        #expect(try roundTrip(failed) == failed)
    }

    @Test func helloSaysItDrawsPanelsOnlyWhenTrue() throws {
        let drawing = Hello(protocolVersion: 211, clientKind: .mac, drawsPanels: true)
        #expect(try json(drawing) == #"{"clientKind":"mac","drawsPanels":true,"protocolVersion":211}"#)
        #expect(try json(Hello(protocolVersion: 211, clientKind: .mac, drawsPanels: false)) == #"{"clientKind":"mac","protocolVersion":211}"#)
        #expect(try decode(Hello.self, #"{"clientKind":"mac","drawsPanels":"yes","protocolVersion":211}"#).drawsPanels == nil)
        #expect(try roundTrip(drawing) == drawing)
    }
}
