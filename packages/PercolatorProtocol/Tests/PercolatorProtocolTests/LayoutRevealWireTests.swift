import Foundation
import Testing
@testable import PercolatorProtocol

/// `layout.reveal` request and `layout.revealed` event goldens (81, #67).
@Suite(.timeLimit(.minutes(1))) struct LayoutRevealWireTests {
    static let host = HostID(rawValue: "h")
    static let session = SessionID(host: host, local: "s")

    private func json(_ value: some Encodable) throws -> String {
        String(decoding: try PercolatorJSON.encoder().encode(value), as: UTF8.self)
    }

    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try PercolatorJSON.decoder().decode(T.self, from: Data(json.utf8))
    }

    @Test func requestGolden() throws {
        let envelope = Envelope.request(id: 3, .layoutReveal(LayoutRevealParams(sessionID: Self.session, surface: .diff)))
        let golden = #"{"id":3,"method":"layout.reveal","params":{"sessionID":"h:s","surface":{"kind":"diff"}},"type":"req"}"#
        #expect(try json(envelope) == golden)
        #expect(try decode(Envelope.self, golden) == envelope)
    }

    @Test func eventGolden() throws {
        let surface = Surface.terminal(TerminalID(host: Self.host, local: "t"))
        let envelope = Envelope.event(SequencedEvent(seq: 5, event: .layoutRevealed(LayoutRevealParams(sessionID: Self.session, surface: surface))))
        let golden = #"{"event":"layout.revealed","payload":{"sessionID":"h:s","surface":{"id":"h:t","kind":"terminal"}},"seq":5,"type":"evt"}"#
        #expect(try json(envelope) == golden)
        #expect(try decode(Envelope.self, golden) == envelope)
    }

    @Test(arguments: [
        Surface.agent(AgentID(host: host, local: "a")), .diff, .files, .settings, .home, .terminal(TerminalID(host: host, local: "t")),
        .tasks(AgentID(host: host, local: "a")), .browser(BrowserTabID(host: host, local: "b")), .simulator(SimulatorTabID(host: host, local: "m")),
    ])
    func everySurfaceKindRoundTrips(surface: Surface) throws {
        let params = LayoutRevealParams(sessionID: Self.session, surface: surface)
        #expect(try decode(LayoutRevealParams.self, json(params)) == params)
    }

    /// A newer peer's surface kind decodes as `.unknown` (fields kept), never failing the event: clients ignore it.
    @Test func unknownSurfaceIsTolerated() throws {
        let golden = #"{"event":"layout.revealed","payload":{"sessionID":"h:s","surface":{"id":"x","kind":"canvas","zoom":2}},"seq":5,"type":"evt"}"#
        let envelope = try decode(Envelope.self, golden)
        let expected = Surface.unknown(kind: "canvas", id: "x", extra: ["zoom": .number(2)])
        #expect(envelope == .event(SequencedEvent(seq: 5, event: .layoutRevealed(LayoutRevealParams(sessionID: Self.session, surface: expected)))))
        #expect(try json(envelope) == golden)
    }

    @Test func missingSurfaceFailsTheRequest() {
        #expect(throws: (any Error).self) {
            try decode(LayoutRevealParams.self, #"{"sessionID":"h:s"}"#)
        }
    }
}
