import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorClient

/// `DaemonClient.diffBlob` (#1153): sends the side and `sizeOnly`, returns the answer, throws a refusal or a wrong answer.
@Suite(.timeLimit(.minutes(1))) struct DaemonClientDiffBlobTests {
    static let session = SessionID(host: HostID(rawValue: "h"), local: "s")
    static let refusal = ProtocolError(code: .notFound, message: "No such side.")

    /// Answers `diff.blob` for `a.png` with its params echoed (data only when not `sizeOnly`), `gone.png` with a refusal,
    /// anything else `.accepted`.
    private static func serve(_ server: LoopbackTransport) -> Task<Void, Never> {
        Task {
            do {
                for try await frame in server.frames {
                    guard case let .request(id, request)? = try? Envelope(frame: frame) else { continue }
                    let response: Response
                    switch request {
                    case .hello:
                        response = .welcome(FakeRemoteDaemon.welcome())
                    case .diffBlob(let params) where params.path == "a.png":
                        let data = params.sizeOnly == true ? nil : Data([0x89, 0x50])
                        response = .diffBlob(DiffBlob(sessionID: params.sessionID, path: params.path, side: params.side, size: 2, data: data))
                    case .diffBlob(let params) where params.path == "gone.png":
                        response = .failure(refusal)
                    default:
                        response = .accepted
                    }
                    try await server.send(Envelope.response(id: id, response).frame())
                }
            } catch {}
        }
    }

    @Test func itAnswersRefusesOrRejectsAWrongAnswer() async throws {
        let (clientEnd, serverEnd) = LoopbackTransport.pair()
        let server = Self.serve(serverEnd)
        defer { server.cancel() }
        let (client, _) = try await DaemonClient.connect(transport: clientEnd, clientKind: .test)

        let full = try await client.diffBlob(session: Self.session, path: "a.png", side: .base, sizeOnly: false)
        #expect(full == DiffBlob(sessionID: Self.session, path: "a.png", side: .base, size: 2, data: Data([0x89, 0x50])))
        let sized = try await client.diffBlob(session: Self.session, path: "a.png", side: .current, sizeOnly: true)
        #expect(sized.side == .current)
        #expect(sized.data == nil)
        await #expect(throws: Self.refusal) {
            _ = try await client.diffBlob(session: Self.session, path: "gone.png", side: .base, sizeOnly: false)
        }
        await #expect(throws: ClientError.unexpectedResponse) {
            _ = try await client.diffBlob(session: Self.session, path: "other.png", side: .base, sizeOnly: false)
        }
        await client.close()
    }
}
