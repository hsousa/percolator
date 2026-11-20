import Foundation
import Testing
@testable import PercolatorProtocol

@Suite(.timeLimit(.minutes(1))) struct ArchiveIfIdleWireTests {
    static let session = SessionID(host: HostID(rawValue: "h"), local: "s")

    private func json(_ params: SessionArchiveParams) throws -> String {
        String(decoding: try PercolatorJSON.encoder().encode(Envelope.request(id: 4, .sessionArchive(params))), as: UTF8.self)
    }

    @Test func ifIdleIsPinnedByGoldenJSON() throws {
        let params = SessionArchiveParams(sessionID: Self.session, removeWorktree: false, force: false, ifIdle: true)
        let json = try json(params)
        #expect(json == #"{"id":4,"method":"session.archive","params":{"force":false,"ifIdle":true,"removeWorktree":false,"sessionID":"h:s"},"type":"req"}"#)
        #expect(try PercolatorJSON.decoder().decode(Envelope.self, from: Data(json.utf8)) == .request(id: 4, .sessionArchive(params)))
    }

    @Test func stopWorkIsPinnedByGoldenJSON() throws {
        let params = SessionArchiveParams(sessionID: Self.session, removeWorktree: false, force: false, stopWork: true)
        let json = try json(params)
        #expect(json == #"{"id":4,"method":"session.archive","params":{"force":false,"removeWorktree":false,"sessionID":"h:s","stopWork":true},"type":"req"}"#)
        #expect(try PercolatorJSON.decoder().decode(Envelope.self, from: Data(json.utf8)) == .request(id: 4, .sessionArchive(params)))
    }

    @Test func workRunningIsItsOwnErrorCode() throws {
        let error = ProtocolError(code: .workRunning, message: "m")
        let json = String(decoding: try PercolatorJSON.encoder().encode(error), as: UTF8.self)
        #expect(json.contains(#""code":"workRunning""#))
        #expect(try PercolatorJSON.decoder().decode(ProtocolError.self, from: Data(json.utf8)) == error)
    }

    @Test func falseIsOmittedSoOlderPayloadsStayTheSame() throws {
        let params = SessionArchiveParams(sessionID: Self.session, removeWorktree: false, force: true)
        #expect(try json(params) == #"{"id":4,"method":"session.archive","params":{"force":true,"removeWorktree":false,"sessionID":"h:s"},"type":"req"}"#)
        #expect(params.ifIdle == nil && params.stopWork == nil)
    }

    @Test func aPayloadWithoutIfIdleReadsAsNotAsked() throws {
        let json = #"{"id":4,"method":"session.archive","params":{"force":false,"removeWorktree":false,"sessionID":"h:s"},"type":"req"}"#
        let envelope = try PercolatorJSON.decoder().decode(Envelope.self, from: Data(json.utf8))
        guard case .request(_, .sessionArchive(let params)) = envelope else {
            Issue.record("not an archive request")
            return
        }
        #expect(params.ifIdle == nil && params.stopWork == nil)
    }
}
