import Foundation
import Testing

/// Every Swift Testing suite carries `.timeLimit(...)` (#371, AGENTS.md Rules): each `@Suite` names one, a top-level
/// `@Test` names its own, and a type holding `@Test`s without `@Suite` (an implicit suite, which has no attribute to
/// carry a limit) is flagged. Tests in an extension inherit the limit of the suite it extends. Scans the test sources
/// of every package and the Mac app via `#filePath`.
// 3 minutes: a repo scan grows with the repo (71 s on the 3-core CI runner, #1234).
@Suite(.timeLimit(.minutes(3)), .offThePool) struct SuiteTimeLimitGuardTests {
    /// Test source roots, relative to the repo. Core's also hold the sim worker kit's and the MCP kit's tests.
    static let testDirectories = [
        "packages/PercolatorClient/Tests", "packages/PercolatorCore/Tests", "packages/PercolatorProtocol/Tests",
        "packages/PercolatorSlots/Tests", "packages/PercolatorUI/Tests", "apps/mac/Tests", "apps/mac/UITests",
        "tools/ProjectFormatCheck/Tests",
    ]

    struct Finding: Hashable, CustomStringConvertible {
        enum Kind: Hashable {
            /// `@Suite` without `.timeLimit` among its traits.
            case suite
            /// `@Test` outside any type or extension without `.timeLimit` among its traits.
            case topLevelTest
            /// A struct/class/enum/actor holding `@Test`s with no `@Suite`.
            case implicitSuite
            /// Braces or parens do not balance after blanking: the scanner cannot read the file, so it checks nothing.
            case unbalanced
        }

        let line: Int
        let kind: Kind

        var description: String {
            switch kind {
            case .suite: "\(line): @Suite without .timeLimit(...)"
            case .topLevelTest: "\(line): top-level @Test without .timeLimit(...)"
            case .implicitSuite: "\(line): type holds @Test but has no @Suite(.timeLimit(...))"
            case .unbalanced: "\(line): unbalanced braces/parens: the guard cannot read this file"
            }
        }
    }

    struct Token: Equatable {
        let text: Substring
        /// In UTF-8 bytes.
        let offset: Int
        let line: Int
    }

    /// Words (identifiers, keywords, `@attributes`, `#directives`) and single punctuation characters of `code`. Reads
    /// UTF-8 bytes, and a `Character` only where one isn't ASCII (#1543).
    static func tokens(of code: String) -> [Token] {
        func isWord(_ c: Character) -> Bool { c.isLetter || c.isNumber || c == "_" || c == "$" }
        let bytes = Array(code.utf8)
        let view = code.utf8
        let asciiWord = asciiWord
        let space = UInt8(ascii: " "), tab: UInt8 = 9, carriageReturn: UInt8 = 13
        let newline = UInt8(ascii: "\n"), at = UInt8(ascii: "@"), hash = UInt8(ascii: "#")
        var result: [Token] = []
        var line = 1
        var offset = 0
        var index = code.startIndex
        while offset < bytes.count {
            let byte = bytes[offset]
            var end = offset + 1
            var isWordStart = asciiWord[Int(byte)] || byte == at || byte == hash
            var isSpace = byte == space || (byte >= tab && byte <= carriageReturn)
            if byte == newline { line += 1 }
            if byte >= 0x80 {
                let c = code[index]
                end = offset + c.utf8.count
                isWordStart = isWord(c)
                isSpace = c.isWhitespace
            }
            while isWordStart, end < bytes.count {
                if asciiWord[Int(bytes[end])] {
                    end += 1
                } else if bytes[end] >= 0x80 {
                    let c = code[view.index(index, offsetBy: end - offset)]
                    guard isWord(c) else { break }
                    end += c.utf8.count
                } else {
                    break
                }
            }
            let next = view.index(index, offsetBy: end - offset)
            if !isSpace { result.append(Token(text: code[index..<next], offset: offset, line: line)) }
            index = next
            offset = end
        }
        return result
    }

    /// By byte: a word's ASCII letter, digit, `_` or `$`.
    static let asciiWord: [Bool] = {
        var table = [Bool](repeating: false, count: 256)
        for byte in "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_$".utf8 { table[Int(byte)] = true }
        return table
    }()

    /// The tokens of `file`'s code, or nil when it holds none of `words`: a scanner that only ever reports at one of them
    /// finds nothing there, and most files hold none (#1543).
    static func tokens(of file: URL, naming words: some Sequence<Substring>) throws -> [Token]? {
        let data = try Data(contentsOf: file)
        guard words.contains(where: { data.range(of: Data($0.utf8)) != nil }) else { return nil }
        return tokens(of: LayeringGuardTests.blankingCommentsAndStrings(in: String(decoding: data, as: UTF8.self)))
    }

    enum Scope {
        case type(hasSuite: Bool, line: Int)
        case `extension`
        /// Functions, accessors, closures, control flow, protocols.
        case other
    }

    static let typeKeywords: Set<Substring> = ["struct", "class", "enum", "actor"]
    static let declarationKeywords: Set<Substring> = typeKeywords.union([
        "extension", "protocol", "func", "init", "deinit", "subscript", "var", "let", "case", "typealias", "macro",
    ])

    /// What a `{` opens, from the tokens since the previous `{`, `}` or `;` at the same paren depth (its attributes,
    /// modifiers and declaration): the last declaration keyword decides (`class func` is a function).
    static func scope(of header: ArraySlice<Token>) -> Scope {
        guard let keyword = header.lastIndex(where: { declarationKeywords.contains($0.text) }) else { return .other }
        let text = header[keyword].text
        if text == "extension" { return .extension }
        guard typeKeywords.contains(text) else { return .other }
        return .type(hasSuite: header[..<keyword].contains { $0.text == "@Suite" }, line: header[keyword].line)
    }

    /// Index of the `)` closing the `(` at `open`, or nil.
    static func closingParen(_ tokens: [Token], from open: Int) -> Int? {
        var depth = 0
        for k in open..<tokens.count {
            if tokens[k].text == "(" { depth += 1 }
            if tokens[k].text == ")" {
                depth -= 1
                if depth == 0 { return k }
            }
        }
        return nil
    }

    /// Whether the attribute at `index` (`@Suite`/`@Test`) has a `(...)` right after it naming `timeLimit`.
    static func attributeHasTimeLimit(_ tokens: [Token], at index: Int) -> Bool {
        let attribute = tokens[index]
        guard index + 1 < tokens.count, tokens[index + 1].text == "(",
              tokens[index + 1].offset == attribute.offset + attribute.text.utf8.count,
              let close = closingParen(tokens, from: index + 1) else { return false }
        return tokens[(index + 1)...close].contains { $0.text == "timeLimit" }
    }

    /// The limit-less suites and top-level tests of one Swift source, in source order.
    static func findings(in source: String) -> [Finding] {
        let tokens = Self.tokens(of: LayeringGuardTests.blankingCommentsAndStrings(in: source))
        var findings: [Finding] = []
        // Per open brace: what it opened, the paren depth inside it, the header it interrupted, whether it ends one.
        var scopes: [(scope: Scope, parenDepth: Int, outerHeaderStart: Int, endsHeader: Bool)] = []
        var flaggedImplicit: Set<Int> = []
        var parenDepth = 0
        var headerStart = 0
        for (index, token) in tokens.enumerated() {
            let atScopeLevel = parenDepth == (scopes.last?.parenDepth ?? 0)
            switch token.text {
            case "(":
                parenDepth += 1
            case ")":
                parenDepth -= 1
            case "{":
                // A brace inside parens (a closure argument, e.g. in a trait) never ends the current header.
                let opened = atScopeLevel ? Self.scope(of: tokens[headerStart..<index]) : .other
                scopes.append((opened, parenDepth, headerStart, atScopeLevel))
                headerStart = index + 1
            case "}":
                if let closed = scopes.popLast() { headerStart = closed.endsHeader ? index + 1 : closed.outerHeaderStart }
            case ";":
                if atScopeLevel { headerStart = index + 1 }
            case "@Suite":
                if !attributeHasTimeLimit(tokens, at: index) { findings.append(Finding(line: token.line, kind: .suite)) }
            case "@Test":
                switch scopes.last?.scope {
                case nil:
                    if !attributeHasTimeLimit(tokens, at: index) {
                        findings.append(Finding(line: token.line, kind: .topLevelTest))
                    }
                case .type(hasSuite: false, line: let line):
                    if flaggedImplicit.insert(line).inserted { findings.append(Finding(line: line, kind: .implicitSuite)) }
                default:
                    break
                }
            default:
                break
            }
        }
        if parenDepth != 0 || !scopes.isEmpty { findings.append(Finding(line: 1, kind: .unbalanced)) }
        return findings.sorted { $0.line < $1.line }
    }

    // MARK: - The repo

    @Test func everySuiteInTheRepoCarriesATimeLimit() throws {
        var files = 0
        var problems: [String] = []
        for directory in Self.testDirectories {
            let root = LayeringGuardTests.repo.appending(path: directory, directoryHint: .isDirectory)
            for file in LayeringGuardTests.swiftFiles(under: root).sorted(by: { $0.path < $1.path }) {
                files += 1
                let source = try String(contentsOf: file, encoding: .utf8)
                let relative = String(file.path.dropFirst(LayeringGuardTests.repo.path.count)).trimmingPrefix("/")
                problems += Self.findings(in: source).map { "\(relative):\($0)" }
            }
        }
        #expect(files > 300, "scanned only \(files) test files: wrong repo root?")
        #expect(problems.isEmpty, """
            Every @Suite (and top-level @Test) needs .timeLimit(...) (default .minutes(1); AGENTS.md Rules):
            \(problems.joined(separator: "\n"))
            """)
    }

    // MARK: - The scanner

    @Test(arguments: [
        "@Suite struct A {}",
        "@Suite(\"Name\") struct A {}",
        "@Suite(.serialized) struct A {}",
        "@MainActor @Suite struct A {}",
        "@Suite @MainActor struct A {}",
        "@Suite() struct A {}",
        "@Suite\nstruct A {}",
    ])
    func suiteWithoutLimitIsFlagged(source: String) {
        #expect(Self.findings(in: source) == [Finding(line: 1, kind: .suite)])
    }

    @Test(arguments: [
        "@Suite(.timeLimit(.minutes(1))) struct A {}",
        "@Suite(\"Name\", .timeLimit(.minutes(2))) struct A {}",
        "@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) final class A {}",
        "@Suite(.timeLimit(.minutes(1))) @MainActor struct A {}",
    ])
    func suiteWithLimitPasses(source: String) {
        #expect(Self.findings(in: source).isEmpty)
    }

    @Test func multiLineTraitsAreReadToTheirClosingParen() {
        let withLimit = """
            @Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["X"] == "1"),
                   .timeLimit(.minutes(5)))
            struct A {
                @Test func a() {}
            }
            """
        #expect(Self.findings(in: withLimit).isEmpty)
        let without = """
            @Suite(.serialized,
                   .enabled(if: ProcessInfo.processInfo.environment["X"] == "1"))
            struct A {}
            """
        #expect(Self.findings(in: without) == [Finding(line: 1, kind: .suite)])
    }

    @Test func nestedParensAndClosuresInTraitsDoNotEndTheAttribute() {
        let withLimit = """
            @Suite(.enabled(if: { if f(g(1)) { return true }; return false }()), .tags(.a), .timeLimit(.minutes(1)))
            struct A {
                @Test func a() {}
            }
            """
        #expect(Self.findings(in: withLimit).isEmpty)
        // `timeLimit` after the attribute's own `)` belongs to something else.
        let without = "@Suite(.enabled(if: f(g(1)))) struct A { let x = timeLimit(1) }"
        #expect(Self.findings(in: without) == [Finding(line: 1, kind: .suite)])
        // `(` after a space is not the attribute's argument list.
        #expect(Self.findings(in: "@Suite (.timeLimit(.minutes(1))) struct A {}") == [Finding(line: 1, kind: .suite)])
    }

    @Test func attributesInCommentsAndStringsAreIgnored() {
        let source = ##"""
            // @Suite struct InAComment {}
            /* @Suite struct InABlock { /* @Test func nested() {} */ } */
            /// @Test func inADocComment() {}
            let a = "@Suite struct InAString {}"
            let b = #"@Test func inARaw() { "quoted" }"#
            let c = """
                @Suite struct InAMultiLine {}
                """
            let d = "\(f("@Suite")) and \("{")"
            let e = #""""#
            let r = /@Suite\s+struct/
            @Suite(.timeLimit(.minutes(1))) struct Real {
                @Test func a() { #expect(x == "@Suite") }
            }
            """##
        #expect(Self.findings(in: source).isEmpty)
    }

    @Test func topLevelTestNeedsItsOwnLimit() {
        let source = """
            import Testing

            @Test func bare() {}
            @Test("named", arguments: [1, 2]) func named(x: Int) {}
            @Test(.timeLimit(.minutes(1))) func limited() {}
            @Test(.enabled(if: true), .timeLimit(.minutes(1)))
            func multiLine() {}
            """
        #expect(Self.findings(in: source) == [Finding(line: 3, kind: .topLevelTest), Finding(line: 4, kind: .topLevelTest)])
    }

    @Test func testsInsideASuiteAreCoveredByIt() {
        let source = """
            @Suite(.timeLimit(.minutes(1))) struct A {
                @Test func a() {}
                @Test(arguments: [1]) func b(x: Int) { if x > 0 { print(x) } }
                @Suite(.timeLimit(.minutes(1))) struct Nested {
                    @Test func c() {}
                }
            }
            """
        #expect(Self.findings(in: source).isEmpty)
    }

    @Test func extensionOnlyFilesInheritTheExtendedSuite() {
        let source = """
            import Testing

            extension SomeSuite {
                @Test func a() {}
                @Test func b() { let f = { (x: Int) in x }; _ = f(1) }
            }
            """
        #expect(Self.findings(in: source).isEmpty)
    }

    @Test func nestedSuiteInAnExtensionStillNeedsItsLimit() {
        let source = """
            extension Outer {
                @Suite(.serialized) struct Inner {
                    @Test func a() {}
                }
            }
            """
        #expect(Self.findings(in: source) == [Finding(line: 2, kind: .suite)])
    }

    @Test func implicitSuiteIsFlaggedOnce() {
        let source = """
            @MainActor
            struct Implicit {
                let value = 1
                @Test func a() {}
                @Test func b() {}
            }
            enum Helpers {
                static func help() {}
            }
            """
        #expect(Self.findings(in: source) == [Finding(line: 2, kind: .implicitSuite)])
    }

    @Test func implicitSuiteNestedInASuiteIsFlagged() {
        let source = """
            @Suite(.timeLimit(.minutes(1))) struct Outer {
                @Test func a() {}
                let x = 1
                struct Inner {
                    @Test func b() {}
                }
            }
            """
        #expect(Self.findings(in: source) == [Finding(line: 4, kind: .implicitSuite)])
    }

    @Test func classMembersAreNotTypes() {
        let source = """
            @Suite(.timeLimit(.minutes(1))) final class A {
                class func make() -> A { A() }
                @Test func a() {}
            }
            """
        #expect(Self.findings(in: source).isEmpty)
    }

    @Test func unbalancedSourceIsReported() {
        #expect(Self.findings(in: "@Suite(.timeLimit(.minutes(1))) struct A {") == [Finding(line: 1, kind: .unbalanced)])
    }

    @Test func blankingKeepsOffsetsAndLines() {
        let source = ##"let a = "x\(f("}"))y"; let r = /a{2}/; let b = #"\#(g(")"))"#"## + "\n// }"
        let blanked = LayeringGuardTests.blankingCommentsAndStrings(in: source)
        #expect(blanked.count == source.count)
        #expect(blanked.filter { $0 == "\n" }.count == 1)
        #expect(!blanked.contains("}") && !blanked.contains("{"))
        #expect(blanked.filter { $0 == "(" }.count == blanked.filter { $0 == ")" }.count)
    }

    @Test func tokensKeepWordsBeyondASCIIAndTheirLines() {
        let tokens = Self.tokens(of: "let é1 = naïve\u{A0}+ π\n@Suite #expect(a_$b→c)")
        #expect(tokens.map(\.text) == ["let", "é1", "=", "naïve", "+", "π", "@Suite", "#expect", "(", "a_$b", "→", "c", ")"])
        #expect(tokens.map(\.line) == [1, 1, 1, 1, 1, 1, 2, 2, 2, 2, 2, 2, 2])
    }

    @Test func onlyAFileNamingAWordIsTokenized() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "tokens-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: file) }
        try "let é = 1\nclock.sleep()".write(to: file, atomically: true, encoding: .utf8)
        #expect(try Self.tokens(of: file, naming: ["waitpid", "sleep"])?.map(\.text) == ["let", "é", "=", "1", "clock", ".", "sleep", "(", ")"])
        #expect(try Self.tokens(of: file, naming: ["waitpid"]) == nil)
    }

    @Test func divisionIsNotARegex() {
        let source = "let a = (b / c) { }\nlet d = e/f\nlet g = h /= 2"
        #expect(LayeringGuardTests.blankingCommentsAndStrings(in: source) == source)
    }
}
