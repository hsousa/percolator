import Testing
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct PlainTextTests {
    @Test func stripsMarkdownMarkers() {
        #expect(PlainText.excerpt("## Title\n**bold** _it_ `code`", limit: 100) == "Title bold it code")
    }

    @Test func replacesLinksWithTheirText() {
        #expect(PlainText.excerpt("see [the docs](https://example.com/x) now", limit: 100) == "see the docs now")
    }

    @Test func keepsUnderscoresInsideWords() {
        #expect(PlainText.excerpt("use snake_case and my_var_name", limit: 100) == "use snake_case and my_var_name")
    }

    @Test func stripsEmphasisMarkersAtWordBoundaries() {
        #expect(PlainText.excerpt("_a_ *b* **c** __d__ e_f", limit: 100) == "a b c d e_f")
    }

    @Test func imageSyntaxBecomesItsAltText() {
        #expect(PlainText.excerpt("see ![a diagram](https://x.com/i.png) here", limit: 100) == "see a diagram here")
    }

    @Test func dropsHTMLComments() {
        #expect(PlainText.excerpt("a <!-- hidden\nmultiline --> b", limit: 100) == "a b")
    }

    @Test func collapsesWhitespace() {
        #expect(PlainText.excerpt("a \n\n  b\t\tc", limit: 100) == "a b c")
    }

    @Test func truncatesOnAWordBoundary() {
        #expect(PlainText.excerpt("alpha beta gamma delta", limit: 14) == "alpha beta…")
    }

    @Test func keepsTextWithinTheLimit() {
        #expect(PlainText.excerpt("alpha beta", limit: 10) == "alpha beta")
    }

    @Test func truncatesASingleLongWordHard() {
        #expect(PlainText.excerpt("abcdefghij", limit: 5) == "abcd…")
    }

    @Test(arguments: ["", "   \n\t", "<!-- only -->", "##", "``"])
    func nilWhenEmpty(_ raw: String) {
        #expect(PlainText.excerpt(raw, limit: 50) == nil)
    }
}
