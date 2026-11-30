import Foundation
import Testing
@testable import PercolatorProtocol

/// `push.register`/`push.unregister`, `Device.push`, `pushRelayNotAllowed` (158, #1125, ADR 0033) and the relay rules.
@Suite(.timeLimit(.minutes(1)))
struct PushWireTests {
    private static let key = Data(repeating: 7, count: 32).base64EncodedString()

    private func json(_ value: some Encodable) throws -> String {
        String(decoding: try PercolatorJSON.encoder().encode(value), as: UTF8.self)
    }

    @Test func registerRequestGolden() throws {
        let params = PushRegisterParams(relay: "https://push.butitworks.com", id: "abc", key: "a2V5", kinds: [.waiting, .finished], muted: true)
        let envelope = Envelope.request(id: 3, .pushRegister(params))
        let text = try json(envelope)
        #expect(text == #"{"id":3,"method":"push.register","params":{"id":"abc","key":"a2V5","kinds":["waiting","finished"],"muted":true,"relay":"https://push.butitworks.com"},"type":"req"}"#)
        guard case .request(_, .pushRegister(let decoded)) = try PercolatorJSON.decoder().decode(Envelope.self, from: Data(text.utf8)) else {
            Issue.record("not a push.register")
            return
        }
        #expect(decoded == params)
    }

    @Test func unregisterRequestGolden() throws {
        let text = try json(Envelope.request(id: 4, .pushUnregister))
        #expect(text == #"{"id":4,"method":"push.unregister","type":"req"}"#)
        guard case .request(_, .pushUnregister) = try PercolatorJSON.decoder().decode(Envelope.self, from: Data(text.utf8)) else {
            Issue.record("not a push.unregister")
            return
        }
    }

    @Test func registerParamsDropUnknownKindsAndDefaultMuted() throws {
        let text = #"{"relay":"https://r.example","id":"i","key":"k","kinds":["waiting","later",3]}"#
        let params = try PercolatorJSON.decoder().decode(PushRegisterParams.self, from: Data(text.utf8))
        #expect(params.kinds == [.waiting])
        #expect(params.muted == false)
    }

    @Test(arguments: [
        #"{"id":"i","key":"k","kinds":[]}"#, #"{"relay":"https://r","key":"k","kinds":[]}"#,
        #"{"relay":"https://r","id":"i","kinds":[]}"#, #"{"relay":"https://r","id":"i","key":"k"}"#,
    ])
    func registerParamsNeedRelayIDKeyAndKinds(_ text: String) {
        #expect(throws: (any Error).self) { try PercolatorJSON.decoder().decode(PushRegisterParams.self, from: Data(text.utf8)) }
    }

    @Test func keyBytesNeedExactly32() {
        #expect(PushRegisterParams(relay: "", id: "", key: Self.key, kinds: []).keyBytes == Data(repeating: 7, count: 32))
        #expect(PushRegisterParams(relay: "", id: "", key: Data(count: 31).base64EncodedString(), kinds: []).keyBytes == nil)
        #expect(PushRegisterParams(relay: "", id: "", key: "not base64!", kinds: []).keyBytes == nil)
    }

    @Test func devicePushGoldenAndTolerantDecode() throws {
        let device = Device(
            id: "d-1", name: "P", publicKey: "k", addedAt: Date(timeIntervalSince1970: 0),
            push: DevicePush(registered: true, kinds: [.waiting], muted: false)
        )
        let text = try json(device)
        #expect(text == #"{"addedAt":"1970-01-01T00:00:00.000Z","id":"d-1","name":"P","publicKey":"k","push":{"kinds":["waiting"],"muted":false,"registered":true}}"#)
        #expect(try PercolatorJSON.decoder().decode(Device.self, from: Data(text.utf8)) == device)
        let base = #"{"addedAt":"1970-01-01T00:00:00.000Z","id":"d-1","name":"P","publicKey":"k""#
        let decode = { (field: String) in try PercolatorJSON.decoder().decode(Device.self, from: Data((base + field + "}").utf8)).push }
        #expect(try decode("") == nil, "an older daemon's device")
        #expect(try decode(#","push":3"#) == nil, "wrong type")
        #expect(try decode(#","push":{}"#) == nil, "no registered")
        #expect(try decode(#","push":{"registered":true,"kinds":["x","stopped"],"muted":"y"}"#) == DevicePush(registered: true, kinds: [.stopped], muted: false))
    }

    @Test func relayErrorCodeRoundTrips() throws {
        let text = try json(ProtocolError(code: .pushRelayNotAllowed, message: "m"))
        #expect(text.contains(#""code":"pushRelayNotAllowed""#))
        #expect(try PercolatorJSON.decoder().decode(ProtocolError.self, from: Data(text.utf8)).code == .pushRelayNotAllowed)
    }

    @Test(arguments: [
        ("https://push.butitworks.com", "https://push.butitworks.com"),
        ("https://push.butitworks.com/", "https://push.butitworks.com"),
        ("HTTPS://Push.Example.COM", "https://push.example.com"),
        ("https://relay.example:443", "https://relay.example"),
        ("https://relay.example:8443/", "https://relay.example:8443"),
    ])
    func originsCanonicalise(_ input: String, _ expected: String) {
        #expect(PushRelay.origin(input) == expected)
    }

    @Test(arguments: [
        "http://push.butitworks.com", "push.butitworks.com", "https://", "https://u:p@relay.example", "https://relay.example/send",
        "https://relay.example?x=1", "https://relay.example#f", "", "ftp://relay.example", "https://relay example",
    ])
    func nonOriginsRefused(_ input: String) {
        #expect(PushRelay.origin(input) == nil)
    }

    @Test func deviceIDRule() {
        #expect(PushRelay.isDeviceID("Ab0-_9"))
        #expect(PushRelay.isDeviceID(String(repeating: "a", count: PushRelay.maxDeviceIDLength)))
        #expect(!PushRelay.isDeviceID(""))
        #expect(!PushRelay.isDeviceID(String(repeating: "a", count: PushRelay.maxDeviceIDLength + 1)))
        #expect(!PushRelay.isDeviceID("a/b"))
        #expect(!PushRelay.isDeviceID("é"))
    }
}
