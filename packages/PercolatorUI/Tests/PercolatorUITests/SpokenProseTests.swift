import Testing

@testable import PercolatorUI

@Suite("SpokenProse", .timeLimit(.minutes(1)))
struct SpokenProseTests {
    @Test func keepsAParagraph() {
        #expect(SpokenProse.text(fromMarkdown: "Hello there, world.") == "Hello there, world.")
    }

    @Test func skipsFencedCode() {
        let markdown = "Before.\n\n```swift\nlet x = 1\n```\n\nAfter."
        #expect(SpokenProse.text(fromMarkdown: markdown) == "Before.\nAfter.")
    }

    @Test func skipsIndentedCode() {
        #expect(SpokenProse.text(fromMarkdown: "Before.\n\n    let x = 1\n\nAfter.") == "Before.\nAfter.")
    }

    @Test func keepsInlineCodeText() {
        #expect(SpokenProse.text(fromMarkdown: "run `ls` now") == "run ls now")
    }

    @Test func keepsLinkTextAndDropsTheURL() {
        #expect(SpokenProse.text(fromMarkdown: "see [the docs](https://example.com/x) please") == "see the docs please")
    }

    @Test func skipsImages() {
        #expect(SpokenProse.text(fromMarkdown: "a ![alt text](pic.png) b") == "a b")
    }

    @Test func skipsHTMLBlocksAndInlineHTML() {
        #expect(SpokenProse.text(fromMarkdown: "<div>\nhidden\n</div>\n\nvisible") == "visible")
        #expect(SpokenProse.text(fromMarkdown: "a <b>bold</b> c") == "a bold c")
    }

    @Test func keepsStructureAsSeparateLines() {
        let markdown = """
        # Title

        - one
        - two

        > quoted

        | A | B |
        |---|---|
        | 1 | 2 |
        """
        #expect(SpokenProse.text(fromMarkdown: markdown) == "Title\none\ntwo\nquoted\nA\nB\n1\n2")
    }

    @Test func softAndHardBreaksSeparateWords() {
        #expect(SpokenProse.text(fromMarkdown: "line one\nline two") == "line one line two")
        #expect(SpokenProse.text(fromMarkdown: "a  \nb") == "a b")
        #expect(SpokenProse.text(fromMarkdown: "a\\\nb") == "a b")
    }

    @Test func nestedListsGiveEachItemItsOwnLine() {
        let markdown = "- one\n  - one a\n  - one b\n- two\n  1. two a"
        #expect(SpokenProse.text(fromMarkdown: markdown) == "one\none a\none b\ntwo\ntwo a")
    }

    @Test func skipsCodeBlocksInsideBlockQuotes() {
        let markdown = "> Quoted.\n>\n> ```\n> let x = 1\n> ```\n>\n> More."
        #expect(SpokenProse.text(fromMarkdown: markdown) == "Quoted.\nMore.")
    }

    @Test func speaksInlineCodeInsideLinkText() {
        #expect(SpokenProse.text(fromMarkdown: "call [`foo`](https://example.com) now") == "call foo now")
    }

    @Test func setextHeadingsAreLines() {
        #expect(SpokenProse.text(fromMarkdown: "Title\n=====\n\nSub\n---\n\nBody") == "Title\nSub\nBody")
    }

    @Test func emphasisAndStrongKeepTheirText() {
        #expect(SpokenProse.text(fromMarkdown: "a *b* **c** ~~d~~ e") == "a b c d e")
    }

    @Test func allCodeIsEmpty() {
        #expect(SpokenProse.text(fromMarkdown: "```\nlet x = 1\n```") == "")
    }

    @Test func emptyAndWhitespaceAreEmpty() {
        #expect(SpokenProse.text(fromMarkdown: "") == "")
        #expect(SpokenProse.text(fromMarkdown: "  \n\n \t") == "")
    }

    private static let cases = [
        "", "  \n\n \t", "```\nlet x = 1\n```", "![alt](pic.png)", "<div>\nhidden\n</div>", "<b></b>",
        "Hello there, world.", "Before.\n\n```\nx\n```\n\nAfter.", "```\nx\n```\n\nAfter.", "# Title",
        "- one\n- two", "> quoted", "| A | B |\n|---|---|\n| 1 | 2 |", "`code`", "[`foo`](https://example.com)",
        "> ```\n> x\n> ```"
    ]

    @Test(arguments: cases)
    func hasProseAgreesWithTheExtractedText(markdown: String) {
        #expect(SpokenProse.hasProse(inMarkdown: markdown) == !SpokenProse.text(fromMarkdown: markdown).isEmpty)
    }

    @Test func hasProseIsFalseWithoutSpeakableText() {
        for markdown in ["", "```\nlet x = 1\n```", "![alt](pic.png)", "<div>\nhidden\n</div>"] {
            #expect(!SpokenProse.hasProse(inMarkdown: markdown), "\(markdown)")
        }
        #expect(SpokenProse.hasProse(inMarkdown: "Hello"))
    }

    @MainActor @Test func theCacheAnswersRepeatedAndDifferentRows() {
        let cache = SpokenProseCache()
        #expect(cache.hasProse(rowID: "a", markdown: "Hello"))
        #expect(cache.hasProse(rowID: "a", markdown: "Hello"))
        #expect(!cache.hasProse(rowID: "b", markdown: "```\nx\n```"))
        #expect(!cache.hasProse(rowID: "b", markdown: "```\nx\n```"))
        #expect(cache.hasProse(rowID: "a", markdown: "Hello"))
        #expect(cache.count == 2)
    }

    /// A row whose text changed is asked again, not answered from the old text.
    @MainActor @Test func theCacheAsksAgainWhenARowsTextChanges() {
        let cache = SpokenProseCache()
        #expect(!cache.hasProse(rowID: "a", markdown: "```\nx\n```"))
        #expect(cache.hasProse(rowID: "a", markdown: "Now with prose"))
        #expect(!cache.hasProse(rowID: "a", markdown: "```\ny\n```"))
        #expect(cache.count == 1)
    }

    @MainActor @Test func theCacheStaysBounded() {
        let cache = SpokenProseCache(capacity: 4)
        for index in 0 ..< 20 {
            #expect(cache.hasProse(rowID: "row \(index)", markdown: "text \(index)"))
            #expect(cache.count <= 4)
        }
        #expect(!cache.hasProse(rowID: "code", markdown: "```\nx\n```"))
    }
}
