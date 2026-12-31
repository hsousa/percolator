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

    /// The kind whose colour `text`'s first occurrence is drawn in: `HighlightedText.attributed` applies coloured spans in
    /// order, so the last one covering it wins.
    func shownKind(_ code: String, _ language: String, in text: String) -> HighlightKind? {
        let utf16 = Array(code.utf16), target = Array(text.utf16)
        guard let start = (0...(utf16.count - target.count)).first(where: { Array(utf16[$0..<($0 + target.count)]) == target })
        else { return nil }
        let range = start..<(start + target.count)
        return highlighter.spans(for: code, language: language)
            .last { $0.range.contains(range.lowerBound) && $0.range.upperBound >= range.upperBound
                && HighlightedText.color(for: $0.kind) != nil }?.kind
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

    /// The query copy comes from the pinned grammar's tag: these need both (#1671).
    @Test(arguments: [
        ("protocol P { associatedtype A }", "associatedtype"),
        ("macro m() = #externalMacro(module: \"A\", type: \"B\")", "macro"),
        ("actor Store {}", "actor"),
        ("let b = consume a", "consume"),
        // Incomplete code, as an agent streams it.
        ("func f() { guard ", "guard"),
    ])
    func swiftKeywordsOfThePinnedGrammar(code: String, keyword: String) {
        #expect(shownKind(code, "swift", in: keyword) == .keyword)
    }

    /// A contextual keyword used as a name stays a name.
    @Test func swiftContextualKeywordsAsNamesAreNotKeywords() {
        #expect(shownKind("let copy = 1", "swift", in: "copy") != .keyword)
        #expect(shownKind("let actor = 1", "swift", in: "actor") != .keyword)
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

    @Test func everyShippedLanguageHasAGrammarAndCompiledQuery() {
        #expect(Languages.all.count == 18)
        for language in Languages.all {
            #expect(Languages.grammar(for: language) != nil, "\(language)")
            _ = highlighter.spans(for: "x", language: language)
        }
    }

    @Test func newAliasesResolve() {
        #expect(Languages.canonical("py") == "python")
        #expect(Languages.canonical("golang") == "go")
        #expect(Languages.canonical("rs") == "rust")
        #expect(Languages.canonical("rb") == "ruby")
        #expect(Languages.canonical("yml") == "yaml")
        #expect(Languages.canonical("htm") == "html")
        #expect(Languages.canonical("h") == "c")
        #expect(Languages.canonical("C++") == "cpp")
    }

    @Test(arguments: [
        ("python", "def f():\n    return \"s\"  # c", "def", HighlightKind.keyword),
        ("python", "def f():\n    return \"s\"  # c", "# c", .comment),
        ("go", "func main() { x := \"s\" }", "func", .keyword),
        ("go", "func main() { x := \"s\" }", "\"s\"", .string),
        ("rust", "fn main() { let x = 42; }", "fn", .keyword),
        // Upstream captures Rust number literals as `@constant.builtin`; our query copy makes them numbers.
        ("rust", "fn main() { let x = 42; }", "42", .number),
        ("ruby", "def hi\n  puts 'yo'\nend", "def", .keyword),
        ("ruby", "def hi\n  puts 'yo'\nend", "'yo'", .string),
        ("yaml", "name: 3 # c", "name", .property),
        ("yaml", "name: 3 # c", "# c", .comment),
        ("toml", "[a]\nb = \"s\"", "b", .property),
        ("toml", "[a]\nb = \"s\"", "\"s\"", .string),
        ("toml", "[a]\nb = \"s\"", "a", .type),
        ("html", "<div class=\"a\">x</div>", "div", .keyword),
        ("html", "<div class=\"a\">x</div>", "class", .property),
        ("css", "a { color: red; }", "color", .property),
        ("css", "a { color: red; }", "a", .keyword),
        ("c", "int main(void) { return 0; } // c", "return", .keyword),
        ("c", "int main(void) { return 0; } // c", "// c", .comment),
        ("cpp", "class A { public: int x; };", "class", .keyword),
        ("cpp", "int main() { return 0; }", "return", .keyword),
        ("java", "class A { String s = \"x\"; }", "class", .keyword),
        ("java", "class A { String s = \"x\"; }", "\"x\"", .string),
    ])
    func newLanguagesHighlight(language: String, code: String, text: String, kind: HighlightKind) {
        #expect(shownKind(code, language, in: text) == kind)
    }

    @Test func tagCapturesColourAsKeywords() {
        #expect(TreeSitterHighlighter.kind(forCapture: "tag") == .keyword)
        #expect(TreeSitterHighlighter.kind(forCapture: "tag.error") == .keyword)
    }

    @Test func markIsTheLogoOfAKnownLanguageElseTheGenericCodeSymbol() {
        #expect(Languages.mark(for: "swift") == .asset("language-swift"))
        #expect(Languages.mark(for: "py") == .asset("language-python"))
        #expect(Languages.mark(for: "C++") == .asset("language-cpp"))
        #expect(Languages.mark(for: "patch") == .symbol("plus.forwardslash.minus"))
        #expect(Languages.mark(for: "cobol") == .symbol(Languages.genericSymbol))
        #expect(Languages.mark(for: "  ") == nil)
        #expect(Languages.mark(for: nil) == nil)
    }

    /// Every language's logo is in `Languages.xcassets`; only diff (no logo) draws a symbol.
    @Test func everyLanguageLogoIsBundled() throws {
        for language in Languages.all {
            switch try #require(Languages.mark(for: language)) {
            case .asset(let name):
                #expect(CodeLanguageMark.bundledImage(name) != nil, "\(name) missing from Languages.xcassets")
            case .symbol(let symbol):
                #expect(language == "diff", "\(language) draws \(symbol), not its logo")
            }
        }
    }

    @Test func labelNamesKnownLanguagesAndKeepsUnknownTags() {
        #expect(Languages.label(for: "py") == "Python")
        #expect(Languages.label(for: "c++") == "C++")
        #expect(Languages.label(for: "zsh") == "Shell")
        #expect(Languages.label(for: "TS") == "TypeScript")
        #expect(Languages.label(for: "cobol") == "cobol")
        #expect(Languages.label(for: " elixir ") == "elixir")
        #expect(Languages.label(for: "") == nil)
        #expect(Languages.label(for: "  ") == nil)
        #expect(Languages.label(for: nil) == nil)
    }
}
