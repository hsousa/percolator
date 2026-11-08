import Testing

@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct ComposerTokenInsertionTests {
    static func insert(_ text: String, at offset: Int?, length: Int = 0) -> (String, Int) {
        let range = offset.map { text.index(text.startIndex, offsetBy: $0)..<text.index(text.startIndex, offsetBy: $0 + length) }
        let result = ComposerTokenInsertion.insert("[Image #1]", into: text, replacing: range)
        return (result.text, result.text.distance(from: result.text.startIndex, to: result.caret))
    }

    @Test func atTheEndOfAWordALeadingSpaceIsAdded() { #expect(Self.insert("look", at: 4) == ("look [Image #1]", 15)) }
    @Test func afterWhitespaceNoSpaceIsAdded() { #expect(Self.insert("look ", at: 5) == ("look [Image #1]", 15)) }
    @Test func inAnEmptyFieldTheTokenStandsAlone() { #expect(Self.insert("", at: 0) == ("[Image #1]", 10)) }
    @Test func noSelectionAppends() { #expect(Self.insert("a", at: nil) == ("a [Image #1]", 12)) }
    @Test func aSelectionIsReplaced() { #expect(Self.insert("abc def", at: 4, length: 3) == ("abc [Image #1]", 14)) }
    @Test func midWordStillGetsItsSpace() { #expect(Self.insert("abcd", at: 2) == ("ab [Image #1]cd", 13)) }
    @Test func afterANewlineNoSpace() { #expect(Self.insert("a\n", at: 2) == ("a\n[Image #1]", 12)) }
    @Test func atTheStartNoSpace() { #expect(Self.insert("abc", at: 0) == ("[Image #1]abc", 10)) }

    /// A selection from an older text (indices past its end) appends instead of trapping.
    @Test func aStaleSelectionAppends() {
        let long = "a much longer text"
        let stale = long.index(long.startIndex, offsetBy: 10)..<long.index(long.startIndex, offsetBy: 12)
        let result = ComposerTokenInsertion.insert("[Image #1]", into: "ab", replacing: stale)
        #expect(result.text == "ab [Image #1]")
    }
}
