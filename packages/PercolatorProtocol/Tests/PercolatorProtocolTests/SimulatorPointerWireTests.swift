import Foundation
import Testing
@testable import PercolatorProtocol

@Suite(.timeLimit(.minutes(1))) struct SimulatorPointerWireTests {
    @Test func requestGolden() throws {
        let session = SessionID(host: HostID(rawValue: "h"), local: "s")
        let envelope = Envelope.request(id: 1, .simulatorPointer(SimulatorPointerParams(sessionID: session, udid: "A1", events: [
            .begin, .move(x: 0.25, y: 0.5), .buttons(SimulatorPointerEvent.secondaryButton), .scroll(dx: 0, dy: -3), .scroll(dx: 0, dy: 3, phase: .changed), .end,
        ])))
        let encoder = PercolatorJSON.encoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(envelope)
        #expect(String(decoding: data, as: UTF8.self) == #"{"id":1,"method":"simulator.pointer","params":{"events":[{"kind":"begin"},{"kind":"move","x":0.25,"y":0.5},{"buttons":2,"kind":"buttons"},{"dx":0,"dy":-3,"kind":"scroll"},{"dx":0,"dy":3,"kind":"scroll","phase":"changed"},{"kind":"end"}],"sessionID":"h:s","udid":"A1"},"type":"req"}"#)
        #expect(try PercolatorJSON.decoder().decode(Envelope.self, from: data) == envelope)
    }

    @Test func anOlderDaemonIsNeverSentIt() {
        #expect(!ProtocolFeature.isSupported(method: "simulator.pointer", byPeer: 222))
        #expect(ProtocolFeature.isSupported(method: "simulator.pointer", byPeer: 223))
    }
}
