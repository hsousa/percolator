import Foundation
import SwiftTreeSitter
import Synchronization
import TreeSitterBash
import TreeSitterDiff
import TreeSitterJSON
import TreeSitterMarkdown
import TreeSitterSwift
import TreeSitterTSX
import TreeSitterTypeScript

enum Languages {
    private static let aliases: [String: String] = [
        "swift": "swift", "ts": "typescript", "tsx": "typescript", "typescript": "typescript",
        "js": "javascript", "jsx": "javascript", "javascript": "javascript", "mjs": "javascript",
        "json": "json", "jsonc": "json", "sh": "bash", "bash": "bash", "zsh": "bash", "shell": "bash",
        "md": "markdown", "markdown": "markdown", "diff": "diff", "patch": "diff",
    ]

    static func canonical(_ name: String?) -> String? {
        guard let name else { return nil }
        return aliases[name.lowercased()]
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
        default: nil
        }
    }

    private static func queryData(for canonical: String) -> Data? {
        // TypeScript's query only adds to JavaScript's, so it needs both.
        let names = canonical == "typescript" ? ["javascript", "typescript"] : [canonical]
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
