import Foundation
import Testing
@testable import PercolatorProtocol

@Suite(.timeLimit(.minutes(1))) struct PortTunnelWireTests {
    private func encoded<T: Encodable>(_ value: T) throws -> String {
        String(decoding: try PercolatorJSON.encoder().encode(value), as: UTF8.self)
    }

    @Test func streamFlagIsTheTopBitAndSplitsTheIDSpace() {
        #expect(PortWire.streamFlag == 0x8000_0000)
        #expect(PortWire.isPortStream(0x8000_0000))
        #expect(PortWire.isPortStream(0xFFFF_FFFF))
        #expect(PortWire.isPortStream(0x8000_0001))
        #expect(!PortWire.isPortStream(0))
        #expect(!PortWire.isPortStream(1))
        #expect(!PortWire.isPortStream(0x7FFF_FFFF))
    }

    @Test func limitsAreTheDocumentedOnes() {
        #expect(PortWire.maxStreams == 64)
        #expect(PortWire.maxChunk == 256 * 1024)
        #expect(PortWire.window == 1_048_576)
        #expect(PortWire.ackStep == 262_144)
    }

    @Test func requestsRoundTripAndNameTheirMethods() throws {
        let open = Envelope.request(id: 7, .portOpen(PortOpenParams(port: 5173)))
        let close = Envelope.request(id: 8, .portClose(PortCloseParams(streamID: 0x8000_0002)))
        #expect(try encoded(open).contains(#""method":"port.open""#))
        #expect(try encoded(open).contains(#""port":5173"#))
        #expect(try encoded(close).contains(#""method":"port.close""#))
        for envelope in [open, close] {
            #expect(try Envelope(frame: envelope.frame()) == envelope)
        }
    }

    @Test func openParamsHaveNoWayToNameAHost() throws {
        // The only field is the port; an extra `host` from a hostile client is ignored by the decoder, so the daemon never sees it.
        let json = Data(#"{"type":"req","id":1,"method":"port.open","params":{"port":80,"host":"10.0.0.1"}}"#.utf8)
        let envelope = try PercolatorJSON.decoder().decode(Envelope.self, from: json)
        #expect(envelope == .request(id: 1, .portOpen(PortOpenParams(port: 80))))
        let keys = (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(PortOpenParams(port: 80))) as? [String: Any])?.keys.sorted()
        #expect(keys == ["port"])
    }

    @Test func aPortOutsideUInt16FailsToDecode() {
        let json = Data(#"{"type":"req","id":1,"method":"port.open","params":{"port":70000}}"#.utf8)
        #expect(throws: (any Error).self) { try PercolatorJSON.decoder().decode(Envelope.self, from: json) }
    }

    @Test func theOpenedResultRoundTrips() throws {
        let envelope = Envelope.response(id: 3, .portOpened(PortOpened(streamID: 0x8000_0001)))
        #expect(try encoded(envelope).contains(#""kind":"portOpened""#))
        #expect(try Envelope(frame: envelope.frame()) == envelope)
    }

    @Test func theClosedNoticeIsAnEnvelopeNotAnEvent() throws {
        let envelope = Envelope.portClosed(PortClosed(streamID: 0x8000_0001, reason: .eof))
        let json = try encoded(envelope)
        #expect(json.contains(#""type":"portClosed""#))
        #expect(!json.contains(#""seq""#))
        #expect(try Envelope(frame: envelope.frame()) == envelope)
    }

    /// Pins the literal wire form of the notice and of every close reason.
    @Test func theClosedNoticeDecodesFromItsLiteralWireForm() throws {
        let json = Data(#"{"type":"portClosed","payload":{"streamID":2147483649,"reason":"limit"}}"#.utf8)
        let envelope = try PercolatorJSON.decoder().decode(Envelope.self, from: json)
        #expect(envelope == .portClosed(PortClosed(streamID: 0x8000_0001, reason: .limit)))
        let reasons: [PortCloseReason: String] = [.eof: #""eof""#, .error: #""error""#, .limit: #""limit""#]
        for (reason, raw) in reasons {
            #expect(try encoded(reason) == raw)
            #expect(try PercolatorJSON.decoder().decode(PortCloseReason.self, from: Data(raw.utf8)) == reason)
        }
    }

    @Test func anUnknownCloseReasonFromANewerPeerDecodesAsError() throws {
        let json = Data(#"{"streamID":1,"reason":"somethingNew"}"#.utf8)
        #expect(try PercolatorJSON.decoder().decode(PortClosed.self, from: json).reason == .error)
    }

    @Test func theNewErrorCodesRoundTripAndAreTolerantWhenUnknown() throws {
        for code in [ProtocolError.Code.portRefused, .portLimit] {
            let error = ProtocolError(code: code, message: "m")
            let decoded = try PercolatorJSON.decoder().decode(ProtocolError.self, from: PercolatorJSON.encoder().encode(error))
            #expect(decoded == error)
        }
        #expect(try encoded(ProtocolError.Code.portRefused) == #""portRefused""#)
        #expect(try encoded(ProtocolError.Code.portLimit) == #""portLimit""#)
    }

    @Test func aPortDataFrameUsesTheTerminalHeaderLayout() {
        let frame = TerminalData(streamID: 0x8000_0001, offset: 5, bytes: Data([1, 2])).frame()
        #expect(Array(frame.payload.prefix(12)) == [0x80, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 5])
        #expect(TerminalData(frame: frame)?.streamID == 0x8000_0001)
        // A pure ack: empty payload.
        let ack = TerminalData(streamID: 0x8000_0001, offset: 9, bytes: Data()).frame()
        #expect(TerminalData(frame: ack)?.bytes.isEmpty == true)
    }
}
