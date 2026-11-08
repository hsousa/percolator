import Testing
@testable import PercolatorProtocol

@Suite(.timeLimit(.minutes(1))) struct PromptExcerptTests {
    @Test func shortPromptIsKeptWhole() { #expect(PromptExcerpt.make("Fix the login crash") == "Fix the login crash") }

    @Test func longPromptCutsAtSixWordsWithEllipsis() {
        #expect(PromptExcerpt.make("Fix the login crash when the keychain item is missing") == "Fix the login crash when the…")
    }

    @Test func cutsAtFortyCharactersOnAWordBoundary() {
        #expect(PromptExcerpt.make("Supercalifragilistic expialidocious internationalization reconsiderations") == "Supercalifragilistic expialidocious…")
    }

    @Test func usesTheFirstNonEmptyLineAndCollapsesWhitespace() {
        #expect(PromptExcerpt.make("\n\n  Rebase   on\tmain  \nthen push") == "Rebase on main")
    }

    @Test func emptyOrBlankFallsBack() {
        #expect(PromptExcerpt.make("") == "New Session")
        #expect(PromptExcerpt.make(" \n\t ") == "New Session")
        #expect(PromptExcerpt.make("\n\n\r\n") == "New Session")
    }

    @Test func aSingleOverlongWordIsHardCut() {
        let word = String(repeating: "a", count: 60)
        #expect(PromptExcerpt.make(word) == String(repeating: "a", count: 40) + "…")
    }

    @Test func keepsEmojiWhole() { #expect(PromptExcerpt.make("🚀 ship it") == "🚀 ship it") }

    @Test func aWordExactlyAtTheLimitIsKeptWithoutEllipsis() {
        let word = String(repeating: "b", count: 40)
        #expect(PromptExcerpt.make(word) == word)
    }

    @Test func aWordOneOverTheLimitIsHardCut() {
        #expect(PromptExcerpt.make(String(repeating: "b", count: 41)) == String(repeating: "b", count: 40) + "…")
    }

    @Test func exactlySixWordsAreKeptWithoutEllipsis() {
        #expect(PromptExcerpt.make("one two three four five six") == "one two three four five six")
        #expect(PromptExcerpt.make("one two three four five six seven") == "one two three four five six…")
    }

    @Test func stopsBeforeTheWordThatWouldPassFortyCharacters() {
        // 20 + 1 + 19 = 40 fits; the next word does not.
        let first = String(repeating: "x", count: 20)
        let second = String(repeating: "y", count: 19)
        #expect(PromptExcerpt.make("\(first) \(second) z") == "\(first) \(second)…")
        #expect(PromptExcerpt.make("\(first) \(second)") == "\(first) \(second)")
        #expect(PromptExcerpt.make("\(first) \(second)y") == "\(first)…")
    }

    @Test func countsEmojiAndCombiningSequencesAsOneCharacter() {
        let flags = String(repeating: "🇵🇹", count: 41)
        #expect(PromptExcerpt.make(flags) == String(repeating: "🇵🇹", count: 40) + "…")
        #expect(PromptExcerpt.make("café résumé naïve") == "café résumé naïve")
    }

    @Test func aSlashCommandIsKeptAsTyped() {
        #expect(PromptExcerpt.make("/review") == "/review")
        #expect(PromptExcerpt.make("/model opus please switch for this long task now") == "/model opus please switch for this…")
    }

    @Test func carriageReturnLinesAndUnicodeSeparatorsSplitLines() {
        #expect(PromptExcerpt.make("\r\nHello there\r\nsecond") == "Hello there")
        #expect(PromptExcerpt.make("first\u{2028}second") == "first")
    }
}
