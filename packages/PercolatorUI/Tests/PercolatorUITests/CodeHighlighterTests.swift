import Testing
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct CodeHighlighterTests {
    let highlighter = TreeSitterHighlighter()

    func kinds(_ code: String, _ language: String, in text: String) -> Set<HighlightKind> {
        let utf16 = Array(code.utf16)
        let target = Array(text.utf16)
        return Set(highlighter.spans(for: code, language: language).compactMap { span in
            Array(utf16[span.range]) == target ? span.kind : nil
        })
    }

    @Test func aliasesResolveToCanonicalLanguages() {
        #expect(Languages.canonical("ts") == "typescript")
        #expect(Languages.canonical("SH") == "bash")
        #expect(Languages.canonical("patch") == "diff")
        #expect(Languages.canonical("cobol") == nil)
        #expect(Languages.canonical(nil) == nil)
    }

    @Test func unknownLanguagesAreNotHighlighted() {
        #expect(highlighter.spans(for: "x = 1", language: "cobol").isEmpty)
        #expect(highlighter.spans(for: "x = 1", language: nil).isEmpty)
    }

    @Test func swiftKeywordsAndStrings() {
        let code = "let name = \"hi\""
        #expect(kinds(code, "swift", in: "let").contains(.keyword))
        #expect(kinds(code, "swift", in: "hi").contains(.string))
    }

    @Test func jsonKeysAndNumbers() {
        let code = "{\"a\": 1}"
        #expect(kinds(code, "json", in: "1").contains(.number))
    }

    @Test func javaScriptAndJSXHighlight() {
        #expect(kinds("const a = <b/>", "jsx", in: "const").contains(.keyword))
    }

    @Test func diffMarksAddedAndRemovedLines() {
        let code = "-old\n+new"
        #expect(kinds(code, "diff", in: "-old").contains(.removed))
        #expect(kinds(code, "diff", in: "+new").contains(.added))
    }

    @Test func typeScriptUsesJavaScriptQueryToo() {
        let code = "const n: number = 1"
        #expect(kinds(code, "ts", in: "const").contains(.keyword))
        #expect(kinds(code, "ts", in: "1").contains(.number))
    }

    @Test func bashAndMarkdownProduceSpans() {
        #expect(kinds("echo \"a\" # c", "sh", in: "# c").contains(.comment))
        #expect(!highlighter.spans(for: "# Title\n\n- item", language: "md").isEmpty)
    }

    @Test func everyShippedLanguageParsesWithoutCrashing() {
        for language in ["swift", "typescript", "javascript", "json", "bash", "markdown", "diff"] {
            _ = highlighter.spans(for: "x", language: language)
        }
    }
}
