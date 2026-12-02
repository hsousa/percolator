import Foundation
import Testing
@testable import PercolatorProtocol

/// #1167 (ADR 0038): the text op model's wire coding. No request or event carries it yet (the daemon issue adds them).
@Suite(.timeLimit(.minutes(1))) struct TextOpWireTests {
    private func json(_ value: some Encodable) throws -> String {
        String(decoding: try PercolatorJSON.encoder().encode(value), as: UTF8.self)
    }

    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try PercolatorJSON.decoder().decode(type, from: Data(json.utf8))
    }

    @Test func anEditIsPinnedByGoldenJSON() throws {
        let edit = TextEdit(baseRevision: 12, ops: [TextOp(offset: 3, length: 2, text: "é😀"), TextOp(offset: 0, length: 0, text: "")])
        let text = try json(edit)
        #expect(text == #"{"baseRevision":12,"ops":[{"length":2,"offset":3,"text":"é😀"},{"length":0,"offset":0,"text":""}]}"#)
        #expect(try decode(TextEdit.self, text) == edit)
    }

    @Test func anAuthorIsAPlainString() throws {
        #expect(try json([TextAuthor.disk, TextAuthor("h:conn-7")]) == #"["disk","h:conn-7"]"#)
        #expect(try decode([TextAuthor].self, #"["disk"]"#) == [.disk])
    }

    @Test func negativeOrMissingFieldsFailToDecode() {
        #expect(throws: DecodingError.self) { try decode(TextOp.self, #"{"offset":-1,"length":0,"text":""}"#) }
        #expect(throws: DecodingError.self) { try decode(TextOp.self, #"{"offset":0,"length":-2,"text":""}"#) }
        #expect(throws: DecodingError.self) { try decode(TextOp.self, #"{"offset":0,"length":0}"#) }
        #expect(throws: DecodingError.self) { try decode(TextOp.self, #"{"offset":"0","length":0,"text":""}"#) }
        #expect(throws: DecodingError.self) { try decode(TextEdit.self, #"{"baseRevision":-1,"ops":[]}"#) }
        #expect(throws: DecodingError.self) { try decode(TextEdit.self, #"{"ops":[]}"#) }
        #expect(throws: DecodingError.self) { try decode(TextEdit.self, #"{"baseRevision":1,"ops":[{"offset":0}]}"#) }
    }
}
