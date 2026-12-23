import Foundation
import Testing

/// The terminal engine stays behind `TerminalRenderer` (#336): only the engine's own files (`SwiftTerm*.swift` in
/// PercolatorUI) import SwiftTerm, so a host, a twin or a shared type never reaches its types. Scans the repo via
/// `#filePath`; tests may import it (engine tests).
@Suite(.timeLimit(.minutes(3)), .offThePool) struct TerminalEngineGuardTests {
    static let roots = ["packages", "apps"]

    static func offenders() -> [String] {
        let repo = AgentsDocSizeGuardTests.repoRoot
        var found: [String] = []
        for root in roots {
            // Hidden dirs (`.build`, `.swiftpm`) and bundles hold no sources; walking them made a slow runner exceed the limit.
            guard let walker = FileManager.default.enumerator(
                at: repo.appending(path: root), includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles, .skipsPackageDescendants]
            ) else { continue }
            for case let url as URL in walker {
                if skipped.contains(url.lastPathComponent) {
                    walker.skipDescendants()
                    continue
                }
                guard url.pathExtension == "swift", let source = try? String(contentsOf: url, encoding: .utf8),
                      importsEngine(source), !isEngineFile(url.path)
                else { continue }
                found.append(String(url.path.dropFirst(repo.path.count + 1)))
            }
        }
        return found
    }

    /// Build output, dependencies and tests (engine tests may import it).
    static let skipped: Set<String> = [".build", "node_modules", "DerivedData", "Tests", "UITests"]

    /// Any import of the module or one of its declarations, attributes and comments allowed.
    static func importsEngine(_ source: String) -> Bool {
        // Swift Regex over every line of every file is slow in debug (it blew the time limit on CI): only lines naming the module.
        guard source.contains("SwiftTerm") else { return false }
        return source.split(separator: "\n").contains { line in
            line.contains("SwiftTerm") &&
            // A lookahead, not `\b`: Swift Regex's Unicode word boundary doesn't break inside `SwiftTerm.Position`.
            line.contains(/^\s*(@\w+\s+)*import\s+(\w+\s+)?SwiftTerm(?!\w)/)
        }
    }

    static func isEngineFile(_ path: String) -> Bool {
        path.contains("/packages/PercolatorUI/Sources/PercolatorUI/Terminal/")
            && (path as NSString).lastPathComponent.hasPrefix("SwiftTerm")
    }

    @Test func onlyTheEngineFilesImportSwiftTerm() {
        #expect(Self.offenders() == [])
    }

    @Test func theScanSeesAnImportAndTheEngineFiles() {
        #expect(Self.importsEngine("import Foundation\n@preconcurrency import SwiftTerm\n"))
        #expect(Self.importsEngine("import SwiftTerm // for Position\n"))
        #expect(Self.importsEngine("import\tSwiftTerm\n"))
        #expect(Self.importsEngine("import struct SwiftTerm.Position\n"))
        #expect(!Self.importsEngine("import SwiftTermish\n// import SwiftTerm\n"))
        #expect(Self.isEngineFile("/r/packages/PercolatorUI/Sources/PercolatorUI/Terminal/SwiftTermRenderer.swift"))
        #expect(!Self.isEngineFile("/r/packages/PercolatorUI/Sources/PercolatorUI/Terminal/NerdFontGlyphFallback.swift"))
    }
}
