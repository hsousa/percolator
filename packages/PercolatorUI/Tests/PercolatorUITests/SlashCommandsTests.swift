import Foundation
import SwiftUI
import Testing
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct SlashCommandsTests {
    /// The token at character offset `caret` (nil = end), as (token text, query, whole field).
    private func token(_ text: String, at caret: Int? = nil) -> (token: String, query: String, whole: Bool)? {
        let index = caret.map { text.index(text.startIndex, offsetBy: $0) } ?? text.endIndex
        return SlashCommands.token(in: text, caret: index).map { (String(text[$0.range]), $0.query, $0.isWholeField) }
    }

    @Test func aWholeFieldWordIsAWholeFieldToken() {
        #expect(token("/co")! == ("/co", "co", true))
        #expect(token("/")! == ("/", "", true), "a bare / queries everything")
        #expect(token("") == nil)
    }

    @Test func aTokenCountsAnywhereAfterWhitespace() {
        #expect(token("run /co")! == ("/co", "co", false))
        #expect(token("run /ptr:commit and /ptr:do")! == ("/ptr:do", "ptr:do", false))
        #expect(token("first line\n/co")! == ("/co", "co", false), "after a newline")
        #expect(token("a\t/co")! == ("/co", "co", false), "after a tab")
        #expect(token("/compact now", at: 3)! == ("/compact", "co", false), "mid-line, other text after it")
    }

    @Test func theQueryIsThePartBeforeTheCaretAndTheTokenTheWholeWord() {
        let text = "x /compact y"
        #expect(token(text, at: 3)! == ("/compact", "", false), "caret right after the /")
        #expect(token(text, at: 5)! == ("/compact", "co", false), "caret inside the token")
        #expect(token(text, at: 10)! == ("/compact", "compact", false), "caret right after its last character")
        #expect(token(text, at: 2) == nil, "caret before the / is not in the token")
    }

    @Test func aSlashInsideAWordOrAPathIsNoToken() {
        #expect(token("see a/b") == nil)
        #expect(token("and/or") == nil)
        #expect(token("open https://x/y") == nil)
        #expect(token("//") == nil)
        #expect(token("/ptr:done/") == nil)
        #expect(token("/usr/bin") == nil)
        #expect(token("src/foo") == nil)
    }

    @Test func aCaretAfterWhitespaceIsInNoToken() {
        #expect(token("/co ") == nil, "trailing space after the token")
        #expect(token("run /co ") == nil)
        #expect(token("/co\n") == nil)
        #expect(token("hello") == nil)
        #expect(token("   ") == nil)
    }

    @Test func unicodeAndMultibyteTextKeepIndicesValid() {
        #expect(token("👍🏽 /ré")! == ("/ré", "ré", false))
        #expect(token("日本語 /コマンド")! == ("/コマンド", "コマンド", false))
        #expect(token("👨‍👩‍👧 /x", at: 1) == nil, "caret after an emoji, before a space")
        // A mid-character index (between a letter and its combining accent) rounds down instead of trapping.
        let combining = "e\u{301}/co"
        let mid = combining.unicodeScalars.index(after: combining.startIndex)
        #expect(SlashCommands.token(in: combining, caret: mid) == nil)
        let text = "é /co"
        #expect(SlashCommands.token(in: text, caret: text.utf16.index(text.startIndex, offsetBy: 5))?.query == "co")
    }

    @Test func aCaretOutsideTheTextIsNoToken() {
        let long = "a much longer text /co"
        #expect(SlashCommands.token(in: "/c", caret: long.endIndex) == nil, "a stale caret past the end never traps")
    }

    @Test func aRealSelectionHasNoToken() {
        let text = "run /co"
        let start = text.index(text.startIndex, offsetBy: 4)
        #expect(SlashCommands.token(in: text, selection: ComposerSelection(start..<text.endIndex, in: text)) == nil)
        #expect(SlashCommands.token(in: text, selection: ComposerSelection(insertionPoint: text.endIndex, in: text))?.query == "co")
        #expect(SlashCommands.token(in: text, selection: nil)?.query == "co", "no caret known yet: the end of the text")
        #expect(SlashCommands.token(in: text, selection: ComposerSelection(insertionPoint: start, in: text)) == nil)
    }

    @Test func completingReplacesTheSlashWord() {
        #expect(SlashCommands.completing("compact") == "/compact ")
    }

    private func replaced(_ text: String, at caret: Int? = nil, with name: String) throws -> (String, Int) {
        let index = caret.map { text.index(text.startIndex, offsetBy: $0) } ?? text.endIndex
        let token = try #require(SlashCommands.token(in: text, caret: index))
        let result = SlashCommands.replacing(token, in: text, with: name)
        return (result.text, result.text.distance(from: result.text.startIndex, to: result.caret))
    }

    @Test func replacingPutsTheCommandAndOneSpaceThenTheCaret() throws {
        #expect(try replaced("/co", with: "compact") == ("/compact ", 9), "at the field's start, as before")
        #expect(try replaced("run /co", with: "compact") == ("run /compact ", 13), "at the end")
        #expect(try replaced("x /co y", at: 5, with: "compact") == ("x /compact y", 11), "an existing space isn't doubled")
        #expect(try replaced("x /co\ny", at: 5, with: "compact") == ("x /compact \ny", 11), "before a newline")
        #expect(try replaced("👍🏽 /co 🎉", at: 5, with: "ré") == ("👍🏽 /ré 🎉", 6))
    }
}
