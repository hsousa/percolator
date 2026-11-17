import Foundation
import SwiftTreeSitter
import Synchronization
import TreeSitterBash
import TreeSitterC
import TreeSitterCPP
import TreeSitterCSS
import TreeSitterDiff
import TreeSitterGo
import TreeSitterHTML
import TreeSitterJava
import TreeSitterJSON
import TreeSitterMarkdown
import TreeSitterPython
import TreeSitterRuby
import TreeSitterRust
import TreeSitterSwift
import TreeSitterTOML
import TreeSitterTSX
import TreeSitterTypeScript
import TreeSitterYAML

/// A new language needs: its grammar pinned in Package.swift (a tag whose manifest lists `scanner.c` explicitly), an
/// alias, a display name, a `language(for:)` case, `Resources/Queries/<name>-highlights.scm` from that tag, and a
/// `CodeHighlighterTests` case.
enum Languages {
    private static let aliases: [String: String] = [
        "swift": "swift", "ts": "typescript", "tsx": "typescript", "typescript": "typescript",
        "js": "javascript", "jsx": "javascript", "javascript": "javascript", "mjs": "javascript",
        "json": "json", "jsonc": "json", "sh": "bash", "bash": "bash", "zsh": "bash", "shell": "bash",
        "md": "markdown", "markdown": "markdown", "diff": "diff", "patch": "diff",
        "py": "python", "python": "python", "python3": "python", "go": "go", "golang": "go", "rs": "rust", "rust": "rust",
        "rb": "ruby", "ruby": "ruby", "yml": "yaml", "yaml": "yaml", "toml": "toml", "html": "html", "htm": "html",
        "css": "css", "c": "c", "h": "c", "cpp": "cpp", "c++": "cpp", "cc": "cpp", "cxx": "cpp", "hpp": "cpp",
        "hh": "cpp", "java": "java",
    ]

    /// What a code block's header calls each canonical language.
    private static let displayNames: [String: String] = [
        "swift": "Swift", "typescript": "TypeScript", "javascript": "JavaScript", "json": "JSON", "bash": "Shell",
        "markdown": "Markdown", "diff": "Diff", "python": "Python", "go": "Go", "rust": "Rust", "ruby": "Ruby",
        "yaml": "YAML", "toml": "TOML", "html": "HTML", "css": "CSS", "c": "C", "cpp": "C++", "java": "Java",
    ]

    /// Every canonical language with a grammar.
    static var all: [String] { displayNames.keys.sorted() }

    static func canonical(_ name: String?) -> String? {
        guard let name else { return nil }
        return aliases[name.lowercased()]
    }

    /// What a code block's header draws beside the label: a bundled logo (`Languages.xcassets`, devicon v2.18.0, MIT;
    /// coloured, except Rust, Markdown and Bash, black or near-black logos that vanish in dark mode, which are templates
    /// tinted like the label) or an SF Symbol.
    enum Mark: Equatable, Sendable {
        case asset(String)
        case symbol(String)
    }

    /// Any code without a logo: an unknown tag.
    static let genericSymbol = "chevron.left.forwardslash.chevron.right"

    /// The mark beside a tag's label: diff = a plus/minus symbol (no logo), other known languages = their logo, unknown
    /// tags = `genericSymbol`; nil without a tag (no label either).
    static func mark(for tag: String?) -> Mark? {
        guard let tag = tag?.trimmingCharacters(in: .whitespacesAndNewlines), !tag.isEmpty else { return nil }
        switch canonical(tag) {
        case "diff": return .symbol("plus.forwardslash.minus")
        case let known?: return .asset("language-\(known)")
        case nil: return .symbol(genericSymbol)
        }
    }

    /// A code block's language label: a known tag's display name, an unknown tag as written, nil without a tag.
    static func label(for tag: String?) -> String? {
        guard let tag = tag?.trimmingCharacters(in: .whitespacesAndNewlines), !tag.isEmpty else { return nil }
        return canonical(tag).flatMap { displayNames[$0] } ?? tag
    }

    /// A grammar plus its compiled highlights query. Both are immutable and `Sendable`.
    struct Grammar: Sendable {
        let language: Language
        let query: Query
    }

    private static let cache = Mutex<[String: Grammar]>([:])

    static func grammar(for canonical: String) -> Grammar? {
        if let hit = cache.withLock({ $0[canonical] }) { return hit }
        guard let language = language(for: canonical), let data = queryData(for: canonical),
              let query = try? Query(language: language, data: data)
        else { return nil }
        let grammar = Grammar(language: language, query: query)
        cache.withLock { $0[canonical] = grammar }
        return grammar
    }

    private static func language(for canonical: String) -> Language? {
        switch canonical {
        case "swift": Language(tree_sitter_swift())
        // No separate JavaScript grammar: its Package.swift drops scanner.c (relative fileExists), so JS/JSX use the TSX grammar.
        case "javascript": Language(tree_sitter_tsx())
        case "typescript": Language(tree_sitter_typescript())
        case "json": Language(tree_sitter_json())
        case "bash": Language(tree_sitter_bash())
        case "markdown": Language(tree_sitter_markdown())
        case "diff": Language(tree_sitter_diff())
        case "python": Language(tree_sitter_python())
        case "go": Language(tree_sitter_go())
        case "rust": Language(tree_sitter_rust())
        case "ruby": Language(tree_sitter_ruby())
        case "yaml": Language(tree_sitter_yaml())
        case "toml": Language(tree_sitter_toml())
        case "html": Language(tree_sitter_html())
        case "css": Language(tree_sitter_css())
        case "c": Language(tree_sitter_c())
        case "cpp": Language(tree_sitter_cpp())
        case "java": Language(tree_sitter_java())
        default: nil
        }
    }

    private static func queryData(for canonical: String) -> Data? {
        // TypeScript's and C++'s queries only add to JavaScript's and C's, so each needs both.
        let names = switch canonical {
        case "typescript": ["javascript", "typescript"]
        case "cpp": ["c", "cpp"]
        default: [canonical]
        }
        var combined = Data()
        for name in names {
            guard let url = Bundle.module.url(forResource: "\(name)-highlights", withExtension: "scm"),
                  let data = try? Data(contentsOf: url)
            else { return nil }
            combined.append(data)
            combined.append(Data("\n".utf8))
        }
        return combined
    }
}
