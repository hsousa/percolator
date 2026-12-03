import Foundation
import Testing
@testable import PercolatorProtocol

/// Editor selections (171, #1174): `editor.select`, `editor.selection` -> `editorSelections`, `layout.reveal`'s
/// `selection`, the shared position map and line/column ranges.
@Suite(.timeLimit(.minutes(1))) struct EditorSelectionWireTests {
    static let session = SessionID(host: HostID(rawValue: "h"), local: "s")

    private static func json(_ value: some Encodable) throws -> String {
        String(decoding: try PercolatorJSON.encoder().encode(value), as: UTF8.self)
    }

    private static func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try PercolatorJSON.decoder().decode(T.self, from: Data(json.utf8))
    }

    // MARK: Wire

    @Test func selectRequestGolden() throws {
        let params = EditorSelectParams(sessionID: Self.session, bufferID: "b", epoch: "e", revision: 4, location: 2, length: 3)
        let envelope = Envelope.request(id: 7, .editorSelect(params))
        let golden = #"{"id":7,"method":"editor.select","params":{"bufferID":"b","epoch":"e","length":3,"location":2,"revision":4,"sessionID":"h:s"},"type":"req"}"#
        #expect(try Self.json(envelope) == golden)
        #expect(try Self.decode(Envelope.self, golden) == envelope)
    }

    @Test(arguments: [
        #"{"bufferID":"b","epoch":"e","length":3,"location":-1,"revision":4,"sessionID":"h:s"}"#,
        #"{"bufferID":"b","epoch":"e","length":-3,"location":1,"revision":4,"sessionID":"h:s"}"#,
        #"{"bufferID":"b","epoch":"e","length":3,"location":1,"revision":-4,"sessionID":"h:s"}"#,
        #"{"bufferID":"b","epoch":"e","length":3,"location":8589934593,"revision":4,"sessionID":"h:s"}"#,
        #"{"bufferID":"b","epoch":"e","location":1,"revision":4,"sessionID":"h:s"}"#,
    ])
    func malformedSelectFails(json: String) {
        #expect(throws: (any Error).self) { try Self.decode(EditorSelectParams.self, json) }
    }

    @Test func selectionRequestAndAnswerGolden() throws {
        let request = Envelope.request(id: 8, .editorSelection(SessionTarget(sessionID: Self.session)))
        let requestGolden = #"{"id":8,"method":"editor.selection","params":{"sessionID":"h:s"},"type":"req"}"#
        #expect(try Self.json(request) == requestGolden)
        #expect(try Self.decode(Envelope.self, requestGolden) == request)

        let info = EditorSelectionInfo(
            path: "a.swift", revision: 2, location: 1, length: 2, range: EditorLineRange(line: 1, column: 2, endLine: 1, endColumn: 4),
            text: "bc", truncated: false, current: true
        )
        let answer = Envelope.response(id: 8, .editorSelections(EditorSelections(selections: [info])))
        let answerGolden = #"{"id":8,"ok":true,"result":{"kind":"editorSelections","value":{"selections":[{"current":true,"length":2,"location":1,"path":"a.swift","range":{"column":2,"endColumn":4,"endLine":1,"line":1},"revision":2,"text":"bc"}]}},"type":"res"}"#
        #expect(try Self.json(answer) == answerGolden)
        #expect(try Self.decode(Envelope.self, answerGolden) == answer)
    }

    /// An entry this build can't read drops alone; a malformed flag reads nil.
    @Test func selectionsDecodeLossy() throws {
        let json = #"{"selections":[{"path":"a"},{"current":"yes","length":0,"location":0,"path":"b","range":{"line":1},"revision":0,"text":"","truncated":1}]}"#
        let decoded = try Self.decode(EditorSelections.self, json)
        #expect(decoded.selections.map(\.path) == ["b"])
        #expect(decoded.selections.first?.current == nil)
        #expect(decoded.selections.first?.truncated == nil)
    }

    @Test func revealCarriesASelection() throws {
        let surface = Surface.preview(PreviewTabID(host: HostID(rawValue: "h"), local: "p"))
        let params = LayoutRevealParams(sessionID: Self.session, surface: surface, selection: EditorLineRange(line: 3, endLine: 5))
        let golden = #"{"selection":{"endLine":5,"line":3},"sessionID":"h:s","surface":{"id":"h:p","kind":"preview"}}"#
        #expect(try Self.json(params) == golden)
        #expect(try Self.decode(LayoutRevealParams.self, golden) == params)
        // Without one it encodes as before (81).
        #expect(try Self.json(LayoutRevealParams(sessionID: Self.session, surface: .diff)) == #"{"sessionID":"h:s","surface":{"kind":"diff"}}"#)
    }

    @Test(arguments: [
        #"{"line":0}"#, #"{"line":3,"endLine":2}"#, #"{"line":1,"column":0}"#, #"{"line":1,"endColumn":2}"#, #"{"line":"1"}"#, #"{}"#,
    ])
    func aMalformedRangeReadsAsAPlainReveal(range: String) throws {
        let json = #"{"selection":"# + range + #","sessionID":"h:s","surface":{"kind":"diff"}}"#
        #expect(try Self.decode(LayoutRevealParams.self, json) == LayoutRevealParams(sessionID: Self.session, surface: .diff))
    }

    // MARK: Position map

    @Test func positionMapThroughOps() {
        let insert = TextOp(offset: 2, length: 0, text: "xy")
        #expect(TextOT.map(1, through: insert) == 1)
        // Text inserted at a position stays after it.
        #expect(TextOT.map(2, through: insert) == 2)
        #expect(TextOT.map(3, through: insert) == 5)
        let replace = TextOp(offset: 2, length: 3, text: "z")
        // Inside a replaced range: after the replacement.
        #expect(TextOT.map(3, through: replace) == 3)
        #expect(TextOT.map(5, through: replace) == 3)
        #expect(TextOT.map(7, through: replace) == 5)
        #expect(TextOT.map(7, through: [insert, replace]) == 7)
    }

    // MARK: Line ranges

    @Test func wholeLinesWithoutColumns() {
        let text = "one\ntwo\r\nthree\rfour"
        #expect(EditorLineRange(line: 2).resolved(in: text) == (4, 3))
        #expect(EditorLineRange(line: 2, endLine: 3).resolved(in: text) == (4, 10))
        #expect(EditorLineRange(line: 4).resolved(in: text) == (15, 4))
        // Past the end clamps to the last line.
        #expect(EditorLineRange(line: 9).resolved(in: text) == (15, 4))
        #expect(EditorLineRange(line: 1).resolved(in: "") == (0, 0))
    }

    @Test func columns() {
        let text = "one\ntwo\nthree"
        #expect(EditorLineRange(line: 2, column: 2).resolved(in: text) == (5, 0))
        #expect(EditorLineRange(line: 2, column: 2, endLine: 3, endColumn: 3).resolved(in: text) == (5, 5))
        #expect(EditorLineRange(line: 2, column: 2, endLine: 3).resolved(in: text) == (5, 8))
        #expect(EditorLineRange(line: 1, column: 2, endColumn: 4).resolved(in: text) == (1, 2))
        // A column past the line's end stops before its break.
        #expect(EditorLineRange(line: 1, column: 99).resolved(in: text) == (3, 0))
        // An end before the start selects nothing.
        #expect(EditorLineRange(line: 1, column: 3, endColumn: 1).resolved(in: text) == (2, 0))
    }

    @Test func columnInsideASurrogatePairMovesToItsStart() {
        let text = "a😀b"
        #expect(EditorLineRange(line: 1, column: 3).resolved(in: text) == (1, 0))
    }

    @Test func rangeOfAnOffsetRange() {
        let text = "one\r\ntwo\nthree"
        #expect(EditorLineRange(location: 6, length: 6, in: text) == EditorLineRange(line: 2, column: 2, endLine: 3, endColumn: 4))
        #expect(EditorLineRange(location: 0, length: 0, in: text) == EditorLineRange(line: 1, column: 1, endLine: 1, endColumn: 1))
        #expect(EditorLineRange(location: 99, length: 5, in: "ab") == EditorLineRange(line: 1, column: 3, endLine: 1, endColumn: 3))
        // Round trip.
        let range = EditorLineRange(location: 6, length: 6, in: text)
        #expect(range.resolved(in: text) == (6, 6))
    }

    @Test func validity() {
        #expect(EditorLineRange(line: 1).isValid)
        #expect(EditorLineRange(line: 2, column: 1, endLine: 2, endColumn: 1).isValid)
        #expect(!EditorLineRange(line: 0).isValid)
        #expect(!EditorLineRange(line: 2, endLine: 1).isValid)
        #expect(!EditorLineRange(line: 1, endColumn: 3).isValid)
        #expect(!EditorLineRange(line: 1, column: 0).isValid)
        #expect(!EditorLineRange(line: 1, column: 1, endColumn: 0).isValid)
    }

    @Test func selectedTextCut() {
        let short = EditorSelectionInfo.cut("abc")
        #expect(short.text == "abc" && !short.truncated)
        let long = EditorSelectionInfo.cut(String(repeating: "a", count: EditorSelectionInfo.maxTextUnits + 5))
        #expect(long.text.utf16.count == EditorSelectionInfo.maxTextUnits && long.truncated)
        // Never splits a pair at the cut.
        let paired = EditorSelectionInfo.cut(String(repeating: "a", count: EditorSelectionInfo.maxTextUnits - 1) + "😀")
        #expect(paired.text.utf16.count == EditorSelectionInfo.maxTextUnits - 1 && paired.truncated)
    }
}
