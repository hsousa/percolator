import Testing
@testable import PercolatorClient

@Suite(.timeLimit(.minutes(1))) struct TrustDisplayTests {
    @Test func plainTextIsUnchanged() {
        #expect(TrustDisplay.visible("make -j4 && echo \"hi\"") == "make -j4 && echo \"hi\"")
        #expect(TrustDisplay.visible("héllo wörld 日本") == "héllo wörld 日本")
    }

    @Test func newlinesAndTabsAreMadeVisible() {
        #expect(TrustDisplay.visible("make\nrm -rf ~") == "make\\u{A}rm -rf ~")
        #expect(TrustDisplay.visible("a\tb") == "a\\u{9}b")
    }

    @Test func bidiOverridesAreMadeVisible() {
        #expect(TrustDisplay.visible("ls \u{202E}gpj.txt") == "ls \\u{202E}gpj.txt")
        #expect(TrustDisplay.visible("a\u{2066}b\u{2069}") == "a\\u{2066}b\\u{2069}")
        #expect(TrustDisplay.visible("zero\u{200B}width") == "zero\\u{200B}width")
    }

    @Test func longValuesAreCappedUnlessExpanded() {
        let long = String(repeating: "x", count: 500)
        let capped = TrustDisplay.preview(long, limit: 100)
        #expect(capped.isTruncated)
        #expect(capped.text.count == 101)
        #expect(capped.text.hasSuffix("…"))
        let whole = TrustDisplay.preview(long, limit: 600)
        #expect(!whole.isTruncated)
        #expect(whole.text == long)
    }

    @Test func theCapAppliesAfterEscaping() {
        let preview = TrustDisplay.preview("\u{202E}abc", limit: 3)
        #expect(preview.isTruncated)
        #expect(!preview.text.contains("\u{202E}"))
    }

    @Test func spaceSeparatorsOtherThanAsciiSpaceAreMadeVisible() {
        #expect(TrustDisplay.visible("make\u{A0}all") == "make\\u{A0}all")
        #expect(TrustDisplay.visible("a\u{2003}b") == "a\\u{2003}b")
        #expect(TrustDisplay.visible("a\u{3000}b") == "a\\u{3000}b")
        #expect(TrustDisplay.visible("make all") == "make all")
    }
}
