import Foundation
import Testing
@testable import PercolatorProtocol

@Suite(.timeLimit(.minutes(1))) struct DaemonLifecycleTests {
    func json(_ envelope: Envelope) throws -> String {
        String(decoding: try PercolatorJSON.encoder().encode(envelope), as: UTF8.self)
    }

    func roundTrip(_ envelope: Envelope) throws -> Envelope {
        try PercolatorJSON.decoder().decode(Envelope.self, from: PercolatorJSON.encoder().encode(envelope))
    }

    @Test func shutdownParamsWithoutRestartMeanAQuit() throws {
        let params = try JSONDecoder().decode(DaemonShutdownParams.self, from: Data("{}".utf8))
        #expect(params.restart == nil)
        #expect(!params.restarts)
        #expect(DaemonShutdownParams(restart: true).restarts)
    }

    @Test func aShutdownRequestWithoutParamsDecodesAsAQuit() throws {
        let envelope = try PercolatorJSON.decoder().decode(
            Envelope.self, from: Data(#"{"id":1,"method":"daemon.shutdown","type":"req"}"#.utf8)
        )
        #expect(envelope == .request(id: 1, .daemonShutdown(DaemonShutdownParams())))
    }

    @Test func shutdownRequestGoldens() throws {
        #expect(try json(.request(id: 1, .daemonShutdown(DaemonShutdownParams(restart: true))))
            == #"{"id":1,"method":"daemon.shutdown","params":{"restart":true},"type":"req"}"#)
        #expect(try json(.request(id: 2, .daemonShutdown(DaemonShutdownParams())))
            == #"{"id":2,"method":"daemon.shutdown","params":{},"type":"req"}"#)
    }

    @Test(arguments: [nil, false, true] as [Bool?])
    func shutdownRequestsRoundTrip(restart: Bool?) throws {
        let envelope = Envelope.request(id: 3, .daemonShutdown(DaemonShutdownParams(restart: restart)))
        #expect(try roundTrip(envelope) == envelope)
    }

    @Test(arguments: [false, true])
    func theStoppingNoticeRoundTrips(restart: Bool) throws {
        let envelope = Envelope.event(SequencedEvent(seq: 4, event: .daemonStopping(DaemonStopping(restart: restart))))
        #expect(try roundTrip(envelope) == envelope)
        #expect(try json(envelope) == #"{"event":"daemon.stopping","payload":{"restart":\#(restart)},"seq":4,"type":"evt"}"#)
    }

    @Test func shutdownParamsToleratePresentNullAndUnknownFields() throws {
        let nulled = try PercolatorJSON.decoder().decode(
            Envelope.self,
            from: Data(#"{"id":5,"method":"daemon.shutdown","params":{"restart":null,"extra":1},"type":"req"}"#.utf8)
        )
        #expect(nulled == .request(id: 5, .daemonShutdown(DaemonShutdownParams())))
    }

    /// Wrong-typed fields read as absent since 87 (a wrong `restart` is a quit); a non-object `params` is still refused.
    @Test func shutdownParamsOfTheWrongTypeAreRefused() throws {
        let tolerated = try PercolatorJSON.decoder().decode(
            Envelope.self,
            from: Data(#"{"id":6,"method":"daemon.shutdown","params":{"restart":"yes"},"type":"req"}"#.utf8)
        )
        #expect(tolerated == .request(id: 6, .daemonShutdown(DaemonShutdownParams())))
        #expect(throws: (any Error).self) {
            try PercolatorJSON.decoder().decode(
                Envelope.self,
                from: Data(#"{"id":7,"method":"daemon.shutdown","params":5,"type":"req"}"#.utf8)
            )
        }
    }

    @Test func theStoppingNoticeNeedsItsPayload() {
        #expect(throws: (any Error).self) {
            try PercolatorJSON.decoder().decode(
                Envelope.self, from: Data(#"{"event":"daemon.stopping","seq":4,"type":"evt"}"#.utf8)
            )
        }
        #expect(throws: (any Error).self) {
            try PercolatorJSON.decoder().decode(
                Envelope.self,
                from: Data(#"{"event":"daemon.stopping","payload":{"restart":"x"},"seq":4,"type":"evt"}"#.utf8)
            )
        }
    }
}
