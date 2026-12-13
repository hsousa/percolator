import Foundation
@testable import PercolatorProtocol
import Testing

/// `terminal.theme` (#1385): the appearance a client shows a session's terminals in; `DiskCheckoutUsage.terminalMemoryBytes`.
@Suite(.timeLimit(.minutes(1)))
struct TerminalThemeWireTests {
    private let session = SessionID(host: HostID(rawValue: "h"), local: "s")

    private func json(_ envelope: Envelope) throws -> String {
        String(decoding: try PercolatorJSON.encoder().encode(envelope), as: UTF8.self)
    }

    private func params(_ text: String) throws -> TerminalThemeParams {
        let envelope = try PercolatorJSON.decoder().decode(Envelope.self, from: Data(text.utf8))
        guard case .request(_, .terminalTheme(let params)) = envelope else {
            Issue.record("not a terminal.theme request")
            throw CancellationError()
        }
        return params
    }

    private func checkout(_ extra: String) throws -> DiskCheckoutUsage {
        let text = ##"{"derivedDataBytes":0,"disposableBytes":0,"path":"\/w","sessionIDs":[],"simulatorBytes":0,"worktreeBytes":0"## + extra + "}"
        return try PercolatorJSON.decoder().decode(DiskCheckoutUsage.self, from: Data(text.utf8))
    }

    @Test func requestGoldenAndRoundTrip() throws {
        let request = Request.terminalTheme(TerminalThemeParams(sessionID: session, scheme: .dark, foreground: "#FFFFFF", background: "#000000"))
        #expect(request.method == "terminal.theme")
        let envelope = Envelope.request(id: 1, request)
        let text = try json(envelope)
        #expect(text == ##"{"id":1,"method":"terminal.theme","params":{"background":"#000000","foreground":"#FFFFFF","scheme":"dark","sessionID":"h:s"},"type":"req"}"##)
        #expect(try PercolatorJSON.decoder().decode(Envelope.self, from: Data(text.utf8)) == envelope)
    }

    @Test func aMalformedColourReadsNilAndTheRequestStillDecodes() throws {
        let decoded = try params(##"{"id":2,"method":"terminal.theme","params":{"background":"red","foreground":7,"scheme":"light","sessionID":"h:s"},"type":"req"}"##)
        #expect(decoded.scheme == .light)
        #expect(decoded.foreground == nil)
        #expect(decoded.background == nil)
    }

    @Test func lowercaseHexIsNormalisedToUppercase() throws {
        let decoded = try params(##"{"id":3,"method":"terminal.theme","params":{"background":"#0a0b0c","foreground":"#abcdef","scheme":"dark","sessionID":"h:s"},"type":"req"}"##)
        #expect(decoded.foreground == "#ABCDEF")
        #expect(decoded.background == "#0A0B0C")
    }

    @Test func missingColoursDecodeNil() throws {
        let decoded = try params(#"{"id":4,"method":"terminal.theme","params":{"scheme":"dark","sessionID":"h:s"},"type":"req"}"#)
        #expect(decoded == TerminalThemeParams(sessionID: session, scheme: .dark))
        let text = try json(.request(id: 4, .terminalTheme(decoded)))
        #expect(text == #"{"id":4,"method":"terminal.theme","params":{"scheme":"dark","sessionID":"h:s"},"type":"req"}"#)
    }

    @Test func anUnknownOrMissingSchemeFailsTheDecode() {
        #expect(throws: (any Error).self) {
            try params(#"{"id":5,"method":"terminal.theme","params":{"scheme":"sepia","sessionID":"h:s"},"type":"req"}"#)
        }
        #expect(throws: (any Error).self) {
            try params(#"{"id":6,"method":"terminal.theme","params":{"sessionID":"h:s"},"type":"req"}"#)
        }
    }

    @Test func olderPeersAreRefusedLocally() {
        #expect(!ProtocolFeature.isSupported(method: "terminal.theme", byPeer: 196))
        #expect(ProtocolFeature.isSupported(method: "terminal.theme", byPeer: 197))
    }

    @Test func terminalMemoryBytesRoundTripsAndToleratesBadValues() throws {
        let with = try checkout(#","terminalMemoryBytes":4096"#)
        #expect(with.terminalMemoryBytes == 4096)
        let encoded = try PercolatorJSON.encoder().encode(with)
        #expect(try PercolatorJSON.decoder().decode(DiskCheckoutUsage.self, from: encoded) == with)
        #expect(try checkout("").terminalMemoryBytes == nil)
        #expect(try checkout(#","terminalMemoryBytes":"lots""#).terminalMemoryBytes == nil)
    }
}
