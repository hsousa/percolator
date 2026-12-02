import SwiftUI
import Synchronization
import Testing
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct FilePreviewLinesTests {
    private func strings(_ lines: [AttributedString]) -> [String] { lines.map { String($0.characters) } }

    /// Returns `spans` for any code and counts how often it was asked.
    final class FakeHighlighter: CodeHighlighter {
        let spans: [HighlightSpan]
        private let asked = Mutex<[String?]>([])
        var calls: [String?] { asked.withLock { $0 } }
        init(spans: [HighlightSpan]) { self.spans = spans }
        func spans(for code: String, language: String?) -> [HighlightSpan] {
            asked.withLock { $0.append(language) }
            return spans
        }
    }

    @Test func splitsOnNewlinesDroppingCarriageReturnsAndTheEmptyLastLine() {
        #expect(strings(FilePreviewLines.lines("a\nb\n", spans: [])) == ["a", "b"])
        #expect(strings(FilePreviewLines.lines("a\r\nb", spans: [])) == ["a", "b"])
        #expect(strings(FilePreviewLines.lines("a\r\nb\r\n", spans: [])) == ["a", "b"])
        #expect(strings(FilePreviewLines.lines("a\n\nb", spans: [])) == ["a", "", "b"])
        #expect(strings(FilePreviewLines.lines("", spans: [])) == [""])
        #expect(strings(FilePreviewLines.lines("\n", spans: [])) == [""])
        #expect(strings(FilePreviewLines.lines("a\n\n", spans: [])) == ["a", ""])
    }

    @Test func aLoneCarriageReturnEndsALine() {
        // Classic Mac line endings: never drawn as a break inside one gutter row.
        #expect(strings(FilePreviewLines.lines("a\rb\r", spans: [])) == ["a", "b"])
        #expect(strings(FilePreviewLines.lines("a\r\rb", spans: [])) == ["a", "", "b"])
        #expect(strings(FilePreviewLines.lines("a\r\n\rb", spans: [])) == ["a", "", "b"])
    }

    @Test func aVeryLongSingleLineIsCutWithAnEllipsis() throws {
        let max = FilePreviewLines.maxLineLength
        let long = String(repeating: "x", count: 1 << 20)
        let lines = FilePreviewLines.lines(long, spans: [])
        try #require(lines.count == 1)
        #expect(String(lines[0].characters) == String(repeating: "x", count: max) + "…")
        #expect(FilePreviewLines.widestLine(long) == max + 1)
        #expect(FilePreviewLines.isShortened(long))
        #expect(FilePreviewLines.render(long, path: "a", spans: []).shortened)
    }

    @Test func linesAtTheCapAreDrawnWhole() {
        let max = FilePreviewLines.maxLineLength
        let text = String(repeating: "x", count: max) + "\nshort"
        #expect(strings(FilePreviewLines.lines(text, spans: [])) == [String(repeating: "x", count: max), "short"])
        #expect(!FilePreviewLines.isShortened(text))
        #expect(FilePreviewLines.widestLine(text) == max)
        #expect(!FilePreviewLines.render(text, path: "a", spans: []).shortened)
    }

    @Test func onlyTheLongLineIsCut() throws {
        let max = FilePreviewLines.maxLineLength
        let text = "a\n" + String(repeating: "y", count: max + 5) + "\nb"
        let lines = strings(FilePreviewLines.lines(text, spans: []))
        try #require(lines.count == 3)
        #expect(lines[0] == "a" && lines[2] == "b")
        #expect(lines[1] == String(repeating: "y", count: max) + "…")
    }

    @Test func spansBeyondTheCapAreDropped() {
        let max = FilePreviewLines.maxLineLength
        let text = String(repeating: "x", count: max + 100) + "\nlet"
        let lines = FilePreviewLines.lines(text, spans: [
            HighlightSpan(range: (max - 2) ..< (max + 50), kind: .string), HighlightSpan(range: (max + 10) ..< (max + 20), kind: .keyword),
            HighlightSpan(range: (max + 101) ..< (max + 104), kind: .keyword),
        ])
        // Coloured up to the cut, the "…" and the rest plain; the next line keeps its span.
        let first = lines[0].runs.map { (String(lines[0][$0.range].characters), $0.foregroundColor != nil) }
        #expect(first.map(\.0) == [String(repeating: "x", count: max - 2), "xx", "…"])
        #expect(first.map(\.1) == [false, true, false])
        #expect(lines[1].runs.first?.foregroundColor != nil)
    }

    @Test func theCutNeverSplitsASurrogatePair() {
        let max = FilePreviewLines.maxLineLength
        // An emoji (two UTF-16 units) straddling the cut is dropped whole.
        let text = String(repeating: "x", count: max - 1) + "😀" + "tail"
        let line = String(FilePreviewLines.lines(text, spans: [])[0].characters)
        #expect(line == String(repeating: "x", count: max - 1) + "…")
    }

    // MARK: Which lines show

    static func rendered(_ path: String, _ source: String, highlighted: Bool = false) -> FilePreviewLines.Rendered {
        FilePreviewLines.render(source, path: path, spans: highlighted ? [HighlightSpan(range: 0 ..< 1, kind: .keyword)] : [])
    }

    @Test func theSameFileKeepsItsOldLinesUntilTheNewOnesAreReady() {
        let old = Self.rendered("a", "old")
        #expect(FilePreviewLines.shown(old, path: "a", text: "old") == old)
        // A quiet re-read: new text of the same file, its lines not built yet.
        #expect(FilePreviewLines.shown(old, path: "a", text: "new") == old)
        // Another file: a spinner, never the previous file's lines.
        #expect(FilePreviewLines.shown(old, path: "b", text: "old") == nil)
        #expect(FilePreviewLines.shown(nil, path: "a", text: "old") == nil)
    }

    @Test func aFinishedRenderIsKeptOnlyForTheCurrentText() {
        let old = Self.rendered("a", "old")
        let plain = Self.rendered("a", "new")
        let styled = Self.rendered("a", "new", highlighted: true)
        // Plain first, then highlighted.
        #expect(FilePreviewLines.accept(plain, over: old, path: "a", text: "new", cancelled: false) == plain)
        #expect(FilePreviewLines.accept(styled, over: plain, path: "a", text: "new", cancelled: false) == styled)
        // A plain pass never replaces the same text's highlighted lines.
        #expect(FilePreviewLines.accept(plain, over: styled, path: "a", text: "new", cancelled: false) == styled)
        // Cancelled, stale (older text or another file) or nothing: what shows stays.
        #expect(FilePreviewLines.accept(plain, over: old, path: "a", text: "new", cancelled: true) == old)
        #expect(FilePreviewLines.accept(Self.rendered("a", "older"), over: old, path: "a", text: "new", cancelled: false) == old)
        #expect(FilePreviewLines.accept(Self.rendered("b", "new"), over: old, path: "a", text: "new", cancelled: false) == old)
        #expect(FilePreviewLines.accept(nil, over: old, path: "a", text: "new", cancelled: false) == old)
        // Another file's new lines replace the previous file's.
        #expect(FilePreviewLines.accept(Self.rendered("b", "x"), over: old, path: "b", text: "x", cancelled: false) == Self.rendered("b", "x"))
    }

    @Test func plainLinesAreBuiltOffTheMainActor() async {
        let rendered = await FilePreviewLines.plain("ab\nabcd", path: "a.txt")
        #expect(rendered == FilePreviewLines.render("ab\nabcd", path: "a.txt", spans: []))
        #expect(rendered?.columns == 4 && rendered?.highlighted == false && rendered?.shortened == false)
    }
    @Test func aSpanAcrossLinesColoursEachPartAndOnlyThem() {
        // A block comment over two lines, then plain text.
        let lines = FilePreviewLines.lines("/*x\ny*/z", spans: [HighlightSpan(range: 0 ..< 7, kind: .comment)])
        #expect(strings(lines) == ["/*x", "y*/z"])
        #expect(lines[0].runs.count == 1)
        #expect(lines[0].runs.first?.foregroundColor != nil)
        #expect(lines[1].runs.count == 2)
        #expect(lines[1].runs.last?.foregroundColor == nil)
    }

    @Test func aSpanOverManyLinesAndLineBreaksColoursEveryLine() {
        // A string over three CRLF lines: the breaks themselves are never part of a line.
        let text = "\"a\r\nb\r\nc\" d"
        let lines = FilePreviewLines.lines(text, spans: [HighlightSpan(range: 0 ..< 10, kind: .string)])
        #expect(strings(lines) == ["\"a", "b", "c\" d"])
        #expect(lines[0].runs.count == 1 && lines[0].runs.first?.foregroundColor != nil)
        #expect(lines[1].runs.count == 1 && lines[1].runs.first?.foregroundColor != nil)
        #expect(lines[2].runs.count == 2 && lines[2].runs.first?.foregroundColor != nil && lines[2].runs.last?.foregroundColor == nil)
    }

    @Test func spansAreUTF16OffsetsIntoTheWholeText() {
        let lines = FilePreviewLines.lines("😀\nlet", spans: [HighlightSpan(range: 3 ..< 6, kind: .keyword)])
        #expect(strings(lines) == ["😀", "let"])
        #expect(lines[1].runs.first?.foregroundColor != nil)
        #expect(lines[0].runs.first?.foregroundColor == nil)
    }

    @Test func invalidSpansAreSkipped() {
        let lines = FilePreviewLines.lines("ab\ncd", spans: [
            HighlightSpan(range: -1 ..< 1, kind: .keyword), HighlightSpan(range: 2 ..< 2, kind: .keyword), HighlightSpan(range: 4 ..< 99, kind: .keyword),
        ])
        #expect(strings(lines) == ["ab", "cd"])
        #expect(lines[0].runs.count == 1 && lines[0].runs.first?.foregroundColor == nil)
        // Past the end: clamped to the last line.
        #expect(lines[1].runs.last?.foregroundColor != nil)
    }

    @Test func widestLineCountsColumns() {
        #expect(FilePreviewLines.widestLine("ab\nabcd\nabc") == 4)
        #expect(FilePreviewLines.widestLine("ab\r\nabc\r\n") == 3)
        #expect(FilePreviewLines.widestLine("a\tb") == 5)
        #expect(FilePreviewLines.widestLine("") == 0)
    }

    @Test func aKnownLanguageIsHighlightedOnceOverTheWholeText() async {
        let fake = FakeHighlighter(spans: [HighlightSpan(range: 0 ..< 3, kind: .keyword)])
        let rendered = await FilePreviewLines.highlighted("let\nx", path: "Sources/a.swift", language: detected("Sources/a.swift"), highlighter: fake)
        #expect(fake.calls == ["swift"])
        #expect(rendered.map { strings($0.lines) } == ["let", "x"])
        #expect(rendered?.lines[0].runs.first?.foregroundColor != nil)
        #expect(rendered?.highlighted == true && rendered?.path == "Sources/a.swift" && rendered?.source == "let\nx")
    }

    @Test func anUnknownExtensionStaysPlain() async {
        let fake = FakeHighlighter(spans: [HighlightSpan(range: 0 ..< 1, kind: .keyword)])
        #expect(await FilePreviewLines.highlighted("x", path: "notes.weird", language: detected("notes.weird"), highlighter: fake) == nil)
        #expect(await FilePreviewLines.highlighted("x", path: "Makefile", language: detected("Makefile"), highlighter: fake) == nil)
        #expect(fake.calls.isEmpty)
    }

    @Test func textOverTheHighlightCapStaysPlain() async {
        let fake = FakeHighlighter(spans: [HighlightSpan(range: 0 ..< 1, kind: .keyword)])
        let big = String(repeating: "a", count: HighlightedText.maxHighlightedLength + 1)
        #expect(await FilePreviewLines.highlighted(big, path: "a.swift", language: detected("a.swift"), highlighter: fake) == nil)
        #expect(fake.calls.isEmpty)
    }

    @Test func aPickedLanguageHighlightsAndNoneStaysPlain() async {
        let fake = FakeHighlighter(spans: [HighlightSpan(range: 0 ..< 1, kind: .keyword)])
        let rendered = await FilePreviewLines.highlighted("x", path: "notes.txt", language: "python", highlighter: fake)
        #expect(fake.calls == ["python"])
        #expect(rendered?.language == "python" && rendered?.highlighted == true)
        #expect(await FilePreviewLines.highlighted("x", path: "a.swift", language: nil, highlighter: fake) == nil)
        #expect(fake.calls == ["python"])
    }

    @Test func anotherLanguagesLinesReplaceTheShownOnes() {
        let swift = FilePreviewLines.render("x", path: "a", language: "swift", spans: [HighlightSpan(range: 0 ..< 1, kind: .keyword)])
        let plain = FilePreviewLines.render("x", path: "a", language: nil, spans: [])
        let python = FilePreviewLines.render("x", path: "a", language: "python", spans: [])
        // Plain Text picked: its plain lines replace the Swift colours of the same text.
        #expect(FilePreviewLines.accept(plain, over: swift, path: "a", language: nil, text: "x", cancelled: false) == plain)
        #expect(FilePreviewLines.accept(python, over: swift, path: "a", language: "python", text: "x", cancelled: false) == python)
        // A render for a language no longer asked for is stale.
        #expect(FilePreviewLines.accept(swift, over: plain, path: "a", language: nil, text: "x", cancelled: false) == plain)
    }

    @Test func noSpansMeansPlain() async {
        let fake = FakeHighlighter(spans: [])
        #expect(await FilePreviewLines.highlighted("x", path: "a.json", language: detected("a.json"), highlighter: fake) == nil)
    }
}

/// The language a preview detects for `path`.
private func detected(_ path: String) -> String? { PreviewLanguageMenu.detected(path: path) }
