import Foundation
import Testing
@testable import PercolatorProtocol

/// Editor buffers on the wire (#1168, ADR 0038): golden JSON and tolerant decoding.
@Suite(.timeLimit(.minutes(1))) struct EditorWireTests {
    private static let session = SessionID(host: HostID(rawValue: "h"), local: "s")

    private static func json(_ value: some Encodable) throws -> String {
        String(decoding: try PercolatorJSON.encoder().encode(value), as: UTF8.self)
    }

    private static func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try PercolatorJSON.decoder().decode(type, from: Data(json.utf8))
    }

    @Test func openRequestIsPinned() throws {
        let plain = Envelope.request(id: 1, .editorOpen(EditorOpenParams(sessionID: Self.session, path: "a.txt")))
        #expect(try Self.json(plain) == #"{"id":1,"method":"editor.open","params":{"path":"a.txt","sessionID":"h:s"},"type":"req"}"#)
        let unlocked = Envelope.request(id: 2, .editorOpen(EditorOpenParams(sessionID: Self.session, path: "/x", unlock: true)))
        #expect(try Self.json(unlocked) == #"{"id":2,"method":"editor.open","params":{"path":"/x","sessionID":"h:s","unlock":true},"type":"req"}"#)
        #expect(try Self.decode(Envelope.self, Self.json(unlocked)) == unlocked)
        // `false` is never sent; a decoded `false` reads as not unlocked.
        #expect(EditorOpenParams(sessionID: Self.session, path: "a", unlock: false).unlock == nil)
    }

    @Test func malformedUnlockFailsTheRequest() {
        let json = #"{"id":1,"method":"editor.open","params":{"path":"a","sessionID":"h:s","unlock":"yes"},"type":"req"}"#
        #expect(throws: (any Error).self) { try Self.decode(Envelope.self, json) }
    }

    @Test func openedIsPinned() throws {
        let buffer = EditorBuffer(bufferID: "b", epoch: "e", revision: 3, text: "a\r\n", author: TextAuthor("c1"), lineEnding: .crlf, bom: true)
        let opened = Envelope.response(id: 1, .editorOpened(EditorOpened(editable: true, buffer: buffer)))
        #expect(try Self.json(opened) == #"{"id":1,"ok":true,"result":{"kind":"editorOpened","value":{"buffer":{"author":"c1","bom":true,"bufferID":"b","epoch":"e","lineEnding":"crlf","revision":3,"text":"a\r\n"},"editable":true}},"type":"res"}"#)
        #expect(try Self.decode(Envelope.self, Self.json(opened)) == opened)
        let refused = Envelope.response(id: 2, .editorOpened(EditorOpened(editable: false, reason: .tooLarge, buffer: nil)))
        #expect(try Self.json(refused) == #"{"id":2,"ok":true,"result":{"kind":"editorOpened","value":{"editable":false,"reason":"tooLarge"}},"type":"res"}"#)
    }

    @Test func unknownReasonAndLineEndingDecodeTolerant() throws {
        let opened = try Self.decode(EditorOpened.self, #"{"editable":false,"reason":"cosmicRays"}"#)
        #expect(opened.reason == .unknown)
        let buffer = try Self.decode(
            EditorBuffer.self, #"{"author":"c1","bom":"x","bufferID":"b","epoch":"e","lineEnding":"nel","revision":0,"text":""}"#
        )
        #expect(buffer.lineEnding == .lf)
        #expect(buffer.bom == nil)
        let state = try Self.decode(EditorState.self, #"{"bufferID":"b","closed":1,"editable":true,"epoch":"e","reason":7,"sessionID":"h:s"}"#)
        #expect(state.reason == nil)
        #expect(state.closed == nil)
    }

    @Test func editAndCloseArePinned() throws {
        let edit = Envelope.request(id: 1, .editorEdit(EditorEditParams(
            sessionID: Self.session, bufferID: "b", epoch: "e", baseRevision: 2, ops: [TextOp(offset: 1, length: 0, text: "x")]
        )))
        #expect(try Self.json(edit) == #"{"id":1,"method":"editor.edit","params":{"baseRevision":2,"bufferID":"b","epoch":"e","ops":[{"length":0,"offset":1,"text":"x"}],"sessionID":"h:s"},"type":"req"}"#)
        #expect(try Self.decode(Envelope.self, Self.json(edit)) == edit)
        let edited = Envelope.response(id: 1, .editorEdited(EditorEdited(revision: 3)))
        #expect(try Self.json(edited) == #"{"id":1,"ok":true,"result":{"kind":"editorEdited","value":{"revision":3}},"type":"res"}"#)
        let close = Envelope.request(id: 2, .editorClose(EditorBufferTarget(sessionID: Self.session, bufferID: "b")))
        #expect(try Self.json(close) == #"{"id":2,"method":"editor.close","params":{"bufferID":"b","sessionID":"h:s"},"type":"req"}"#)
        #expect(try Self.decode(Envelope.self, Self.json(close)) == close)
    }

    @Test func negativeOpFailsTheEdit() {
        let json = #"{"id":1,"method":"editor.edit","params":{"baseRevision":0,"bufferID":"b","epoch":"e","ops":[{"length":-1,"offset":0,"text":""}],"sessionID":"h:s"},"type":"req"}"#
        #expect(throws: (any Error).self) { try Self.decode(Envelope.self, json) }
    }

    @Test func pushesArePinned() throws {
        let ops = Envelope.editorOps(EditorOps(
            sessionID: Self.session, bufferID: "b", epoch: "e", revision: 4, ops: [TextOp(offset: 0, length: 1, text: "")], author: .disk
        ))
        #expect(try Self.json(ops) == #"{"payload":{"author":"disk","bufferID":"b","epoch":"e","ops":[{"length":1,"offset":0,"text":""}],"revision":4,"sessionID":"h:s"},"type":"editor.ops"}"#)
        #expect(try Self.decode(Envelope.self, Self.json(ops)) == ops)
        let state = Envelope.editorState(EditorState(sessionID: Self.session, bufferID: "b", epoch: "e", editable: false, reason: .deleted, closed: true))
        #expect(try Self.json(state) == #"{"payload":{"bufferID":"b","closed":true,"editable":false,"epoch":"e","reason":"deleted","sessionID":"h:s"},"type":"editor.state"}"#)
        #expect(try Self.decode(Envelope.self, Self.json(state)) == state)
    }

    /// 169 (#1204): the save outcome push and the open's snapshot of it.
    @Test func saveOutcomesArePinned() throws {
        let saved = Envelope.editorSaved(EditorSaved(sessionID: Self.session, bufferID: "b", epoch: "e", revision: 5))
        #expect(try Self.json(saved) == #"{"payload":{"bufferID":"b","epoch":"e","revision":5,"sessionID":"h:s"},"type":"editor.saved"}"#)
        #expect(try Self.decode(Envelope.self, Self.json(saved)) == saved)
        let failed = Envelope.editorSaved(EditorSaved(sessionID: Self.session, bufferID: "b", epoch: "e", revision: 4, failure: "the disk is full"))
        #expect(try Self.json(failed) == #"{"payload":{"bufferID":"b","epoch":"e","failure":"the disk is full","revision":4,"sessionID":"h:s"},"type":"editor.saved"}"#)
        #expect(try Self.decode(Envelope.self, Self.json(failed)) == failed)
        let buffer = EditorBuffer(
            bufferID: "b", epoch: "e", revision: 3, text: "", author: TextAuthor("c1"), lineEnding: .lf, savedRevision: 2, saveFailure: "the disk is full"
        )
        #expect(try Self.json(buffer) == #"{"author":"c1","bufferID":"b","epoch":"e","lineEnding":"lf","revision":3,"saveFailure":"the disk is full","savedRevision":2,"text":""}"#)
        #expect(try Self.decode(EditorBuffer.self, Self.json(buffer)) == buffer)
    }

    @Test func saveOutcomesDecodeTolerant() throws {
        // An older daemon's buffer: no outcome (the client derives the strip itself).
        let older = try Self.decode(EditorBuffer.self, #"{"author":"c1","bufferID":"b","epoch":"e","lineEnding":"lf","revision":0,"text":""}"#)
        #expect(older.savedRevision == nil)
        #expect(older.saveFailure == nil)
        let hostile = try Self.decode(
            EditorBuffer.self, #"{"author":"c1","bufferID":"b","epoch":"e","revision":0,"saveFailure":7,"savedRevision":-1,"text":""}"#
        )
        #expect(hostile.savedRevision == nil)
        #expect(hostile.saveFailure == nil)
        let empty = try Self.decode(EditorSaved.self, #"{"bufferID":"b","epoch":"e","failure":"","revision":1,"sessionID":"h:s"}"#)
        #expect(empty.failure == nil)
        let wrong = try Self.decode(EditorSaved.self, #"{"bufferID":"b","epoch":"e","failure":["x"],"revision":1,"sessionID":"h:s"}"#)
        #expect(wrong.failure == nil)
        #expect(throws: (any Error).self) { try Self.decode(EditorSaved.self, #"{"bufferID":"b","epoch":"e","sessionID":"h:s"}"#) }
        // A long reason is cut at a character, within the cap.
        let long = String(repeating: "é", count: 200)
        let cut = try #require(EditorSaved(sessionID: Self.session, bufferID: "b", epoch: "e", revision: 1, failure: long).failure)
        #expect(cut.utf8.count <= EditorSaved.maxFailureBytes)
        #expect(cut == String(repeating: "é", count: EditorSaved.maxFailureBytes / 2))
        // The open's snapshot keeps the push's rules: one buffer reads the same on every client.
        let snapshot = EditorBuffer(
            bufferID: "b", epoch: "e", revision: 0, text: "", author: TextAuthor("c1"), lineEnding: .lf, savedRevision: -1, saveFailure: long
        )
        #expect(snapshot.savedRevision == nil)
        #expect(snapshot.saveFailure == cut)
        #expect(EditorBuffer(bufferID: "b", epoch: "e", revision: 0, text: "", author: TextAuthor("c1"), lineEnding: .lf, saveFailure: "").saveFailure == nil)
    }

    @Test func lineEndingTexts() {
        #expect(EditorLineEnding.lf.text == "\n")
        #expect(EditorLineEnding.crlf.text == "\r\n")
        #expect(EditorLineEnding.cr.text == "\r")
    }
}
