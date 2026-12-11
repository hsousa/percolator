import Foundation
import Testing
@testable import PercolatorProtocol

/// 68 (#291): `simulator.uiTree` / `simulator.app` / `simulator.text` and the `simulatorUITree` result.
@Suite(.timeLimit(.minutes(1))) struct SimulatorAgentWireTests {
    static let session = SessionID(host: HostID(rawValue: "h"), local: "s")
    static let udid = "6F1D2B3A-0000-4000-8000-000000000001"

    private func decode(_ raw: String) throws -> Envelope {
        try PercolatorJSON.decoder().decode(Envelope.self, from: Data(raw.utf8))
    }

    private func roundTrip(_ envelope: Envelope) throws -> Envelope {
        try PercolatorJSON.decoder().decode(Envelope.self, from: PercolatorJSON.encoder().encode(envelope))
    }

    static let tree = SimulatorUITree(width: 393, height: 852, elements: [
        SimulatorUIElement(role: "Button", label: "Sign In", value: nil, x: 0.1, y: 0.5, w: 0.8, h: 0.06, enabled: true),
        SimulatorUIElement(role: "TextField", label: nil, value: "a@b.c", x: 0, y: 0.2, w: 1, h: 0.05, enabled: false),
    ])

    @Test(arguments: [
        Request.simulatorUITree(SimulatorDeviceParams(sessionID: session, udid: udid)),
        .simulatorApp(SimulatorAppParams(sessionID: session, udid: udid, action: .launch, value: "com.apple.Preferences")),
        .simulatorApp(SimulatorAppParams(sessionID: session, udid: udid, action: .terminate, value: "com.apple.Preferences")),
        .simulatorApp(SimulatorAppParams(sessionID: session, udid: udid, action: .openURL, value: "https://example.com")),
        .simulatorText(SimulatorTextParams(sessionID: session, udid: udid, text: "hi", keys: nil)),
        .simulatorText(SimulatorTextParams(sessionID: session, udid: udid, text: "", keys: ["return", "delete"])),
    ])
    func requestsRoundTrip(_ request: Request) throws {
        #expect(try roundTrip(.request(id: 4, request)) == .request(id: 4, request))
    }

    @Test func methodStringsArePinned() {
        #expect(Request.simulatorUITree(SimulatorDeviceParams(sessionID: Self.session, udid: "U")).method == "simulator.uiTree")
        #expect(Request.simulatorApp(SimulatorAppParams(sessionID: Self.session, udid: "U", action: .launch, value: "x")).method == "simulator.app")
        #expect(Request.simulatorText(SimulatorTextParams(sessionID: Self.session, udid: "U", text: "x")).method == "simulator.text")
    }

    @Test func theTreeResultRoundTrips() throws {
        let envelope = Envelope.response(id: 5, .simulatorUITree(Self.tree))
        #expect(try roundTrip(envelope) == envelope)
    }

    @Test func appActionRawValuesArePinned() {
        #expect(SimulatorAppAction.allCases.map(\.rawValue) == ["launch", "terminate", "openURL"])
    }

    @Test func anUnknownAppActionFailsTheRequestDecode() {
        let raw = #"{"type":"req","id":1,"method":"simulator.app","params":{"sessionID":"h:s","udid":"U","action":"install","value":"x"}}"#
        #expect(throws: (any Error).self) { try decode(raw) }
    }

    @Test func missingKeysDecodesNilAndUnknownFieldsAreTolerated() throws {
        let raw = #"{"type":"req","id":1,"method":"simulator.text","params":{"sessionID":"h:s","udid":"U","text":"x","future":{"a":1}}}"#
        guard case .request(_, .simulatorText(let params)) = try decode(raw) else { Issue.record("wrong case"); return }
        #expect(params.keys == nil)
        #expect(params.text == "x")
    }

    @Test func unknownTreeFieldsAreTolerated() throws {
        let raw = #"{"type":"res","id":1,"ok":true,"result":{"kind":"simulatorUITree","value":{"width":10,"height":20,"future":1,"elements":[{"role":"Button","x":0,"y":0,"w":1,"h":1,"enabled":true,"extra":"z"}]}}}"#
        let envelope = try decode(raw)
        guard case .response(_, .simulatorUITree(let tree)) = envelope else { Issue.record("\(envelope)"); return }
        try #require(tree.elements.count == 1)
        #expect(tree.elements[0].label == nil)
        #expect(tree.elements[0].value == nil)
    }

    private func elementJSON(_ element: SimulatorUIElement) throws -> String {
        String(decoding: try PercolatorJSON.encoder().encode(element), as: UTF8.self)
    }

    private func decodeElement(_ raw: String) throws -> SimulatorUIElement {
        try PercolatorJSON.decoder().decode(SimulatorUIElement.self, from: Data(raw.utf8))
    }

    @Test func anElementIdentifierEncodesAndRoundTrips() throws {
        let element = SimulatorUIElement(role: "Button", identifier: "signIn", x: 0, y: 0, w: 1, h: 1, enabled: true)
        #expect(try elementJSON(element).contains(#""identifier":"signIn""#))
        #expect(try decodeElement(elementJSON(element)) == element)
    }

    @Test func anOlderDaemonsElementWithoutIdentifierDecodesNil() throws {
        let element = try decodeElement(#"{"role":"Button","x":0,"y":0,"w":1,"h":1,"enabled":true}"#)
        #expect(element.identifier == nil)
        #expect(element.role == "Button")
    }

    @Test func aMalformedIdentifierDecodesNilAndKeepsTheElement() throws {
        let element = try decodeElement(#"{"role":"Button","identifier":5,"x":0,"y":0,"w":1,"h":1,"enabled":true}"#)
        #expect(element.identifier == nil)
        #expect(element.role == "Button")
    }

    @Test func aNilIdentifierIsOmittedFromTheEncodedElement() throws {
        let element = SimulatorUIElement(role: "Button", x: 0, y: 0, w: 1, h: 1, enabled: true)
        #expect(try !elementJSON(element).contains("identifier"))
    }
}
