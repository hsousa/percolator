import Foundation
import Testing
@testable import PercolatorProtocol

/// `editor.saveCopy` on the wire (170, #1175): golden JSON, strict `replace`, the `fileExists` code.
@Suite(.timeLimit(.minutes(1))) struct EditorSaveCopyWireTests {
    private static let session = SessionID(host: HostID(rawValue: "h"), local: "s")

    private static func json(_ value: some Encodable) throws -> String {
        String(decoding: try PercolatorJSON.encoder().encode(value), as: UTF8.self)
    }

    private static func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try PercolatorJSON.decoder().decode(type, from: Data(json.utf8))
    }

    @Test func requestIsPinned() throws {
        let plain = Envelope.request(id: 1, .editorSaveCopy(EditorSaveCopyParams(sessionID: Self.session, bufferID: "b", path: "docs/a.txt")))
        #expect(try Self.json(plain) == #"{"id":1,"method":"editor.saveCopy","params":{"bufferID":"b","path":"docs/a.txt","sessionID":"h:s"},"type":"req"}"#)
        #expect(try Self.decode(Envelope.self, Self.json(plain)) == plain)
        let replacing = Envelope.request(id: 2, .editorSaveCopy(EditorSaveCopyParams(sessionID: Self.session, bufferID: "b", path: "a", replace: true)))
        #expect(try Self.json(replacing) == #"{"id":2,"method":"editor.saveCopy","params":{"bufferID":"b","path":"a","replace":true,"sessionID":"h:s"},"type":"req"}"#)
        #expect(try Self.decode(Envelope.self, Self.json(replacing)) == replacing)
        // `false` is never sent; a decoded `false` reads as not confirmed.
        #expect(EditorSaveCopyParams(sessionID: Self.session, bufferID: "b", path: "a", replace: false).replace == nil)
        let decodedFalse = #"{"id":3,"method":"editor.saveCopy","params":{"bufferID":"b","path":"a","replace":false,"sessionID":"h:s"},"type":"req"}"#
        guard case .request(_, .editorSaveCopy(let params)) = try Self.decode(Envelope.self, decodedFalse) else {
            Issue.record("not a saveCopy request")
            return
        }
        #expect(params.replace == nil)
    }

    @Test func malformedReplaceFailsTheRequest() {
        let json = #"{"id":1,"method":"editor.saveCopy","params":{"bufferID":"b","path":"a","replace":"yes","sessionID":"h:s"},"type":"req"}"#
        #expect(throws: (any Error).self) { try Self.decode(Envelope.self, json) }
    }

    @Test func fileExistsCodeIsPinned() throws {
        let error = ProtocolError(code: .fileExists, message: "a.txt already exists")
        #expect(try Self.json(error) == #"{"code":"fileExists","message":"a.txt already exists"}"#)
        #expect(try Self.decode(ProtocolError.self, Self.json(error)) == error)
    }
}
