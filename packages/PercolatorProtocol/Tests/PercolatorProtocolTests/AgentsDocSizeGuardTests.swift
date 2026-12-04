import Foundation
import Testing

/// Every tracked `AGENTS.md` is paid in tokens each time an agent touches its directory (#382, #498, AGENTS.md doc
/// rules). What loads together is the root plus every `AGENTS.md` on the path to the touched directory, so the
/// budget bounds that chain, not the sum over all areas (which only grows with the number of areas):
/// no file over `maxFileBytes`, the root under `maxRootBytes`, no root-to-file chain over `maxChainBytes`.
/// `docs/internals/*.md` is read on demand, never auto-loaded, and not budgeted. Scans the repo via `#filePath`.
// 3 minutes: a repo scan grows with the repo (71 s on the 3-core CI runner, #1234).
@Suite(.timeLimit(.minutes(3)), .offThePool) struct AgentsDocSizeGuardTests {
    static let maxFileBytes = 20 * 1024
    static let maxRootBytes = 12 * 1024
    static let maxChainBytes = 32 * 1024
    /// Directories never scanned (build output, checkouts of dependencies, worktrees of other sessions).
    static let skippedDirectories: Set<String> = [
        ".build", ".git", ".claude", ".superpowers", "node_modules", "DerivedData", "build", "Pods",
    ]

    static var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    /// Repo-relative path and byte size of every `AGENTS.md` under `root`.
    static func agentsDocs(under unresolvedRoot: URL) -> [(path: String, bytes: Int)] {
        let root = unresolvedRoot.resolvingSymlinksInPath()
        guard let walker = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey]
        ) else { return [] }
        var found: [(String, Int)] = []
        for case let url as URL in walker {
            let name = url.lastPathComponent
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
            if values?.isDirectory == true {
                if skippedDirectories.contains(name) { walker.skipDescendants() }
                continue
            }
            guard name == "AGENTS.md" else { continue }
            let relative = String(url.resolvingSymlinksInPath().path.dropFirst(root.path.count + 1))
            found.append((relative, values?.fileSize ?? 0))
        }
        return found.sorted { $0.0 < $1.0 }
    }

    /// For each doc, the bytes loaded when an agent works in its directory: itself plus every doc in an
    /// ancestor directory (the root included).
    static func loadedChains(_ docs: [(path: String, bytes: Int)]) -> [(path: String, bytes: Int)] {
        func directory(_ path: String) -> String {
            let parts = path.split(separator: "/").dropLast()
            return parts.isEmpty ? "" : parts.joined(separator: "/") + "/"
        }
        return docs.map { doc in
            let dir = directory(doc.path)
            let total = docs.filter { dir.hasPrefix(directory($0.path)) }.reduce(0) { $0 + $1.bytes }
            return (doc.path, total)
        }
    }

    @Test func finderSeesTheRootDocument() {
        let docs = Self.agentsDocs(under: Self.repoRoot)
        #expect(docs.contains { $0.path == "AGENTS.md" })
    }

    @Test func noFileExceedsTheBudget() {
        let over = Self.agentsDocs(under: Self.repoRoot).filter { $0.bytes > Self.maxFileBytes }
        #expect(over.isEmpty, "AGENTS.md over \(Self.maxFileBytes) bytes: \(over.map { "\($0.path) \($0.bytes)" })")
    }

    @Test func rootStaysUnderItsBudget() {
        let root = Self.agentsDocs(under: Self.repoRoot).first { $0.path == "AGENTS.md" }
        #expect((root?.bytes ?? 0) <= Self.maxRootBytes, "root AGENTS.md \(root?.bytes ?? 0) > \(Self.maxRootBytes)")
    }

    @Test func noLoadedChainExceedsTheBudget() {
        let over = Self.loadedChains(Self.agentsDocs(under: Self.repoRoot)).filter { $0.bytes > Self.maxChainBytes }
        #expect(
            over.isEmpty,
            "root + ancestors + file over \(Self.maxChainBytes) bytes: \(over.map { "\($0.path) \($0.bytes)" })"
        )
    }

    /// Docs within `headroomFraction` of a limit: not a failure, but the next change there will have to cut (#790).
    static let headroomFraction = 0.9

    /// One line per root, file or chain above `headroomFraction` of its limit.
    static func headroomWarnings(_ docs: [(path: String, bytes: Int)]) -> [String] {
        func near(_ bytes: Int, _ limit: Int) -> Bool { Double(bytes) > Double(limit) * headroomFraction }
        func line(_ kind: String, _ doc: (path: String, bytes: Int), _ limit: Int) -> String {
            "\(kind) \(doc.path) \(doc.bytes) of \(limit) bytes: move how-it-works to docs/internals before adding"
        }
        var warnings: [String] = []
        if let root = docs.first(where: { $0.path == "AGENTS.md" }), near(root.bytes, maxRootBytes) {
            warnings.append(line("root", root, maxRootBytes))
        }
        warnings += docs.filter { $0.path != "AGENTS.md" && near($0.bytes, maxFileBytes) }
            .map { line("file", $0, maxFileBytes) }
        warnings += loadedChains(docs).filter { near($0.bytes, maxChainBytes) }.map { line("chain", $0, maxChainBytes) }
        return warnings
    }

    @Test func warnsWhenADocNearsItsBudget() {
        for warning in Self.headroomWarnings(Self.agentsDocs(under: Self.repoRoot)) {
            Issue.record(Comment(rawValue: warning), severity: .warning)
        }
    }

    @Test func headroomWarningsNameRootFilesAndChainsPastNinetyPercent() {
        let root = Int(Double(Self.maxRootBytes) * Self.headroomFraction)
        let file = Int(Double(Self.maxFileBytes) * Self.headroomFraction)
        let docs: [(path: String, bytes: Int)] = [
            ("AGENTS.md", root + 1), ("a/AGENTS.md", file + 1), ("b/AGENTS.md", 10),
            ("c/AGENTS.md", Self.maxChainBytes - root - 10),
        ]
        let warnings = Self.headroomWarnings(docs)
        // root; a/ as file and chain (root + file past 90% of the chain limit); c/ as file and chain.
        #expect(warnings.count == 5)
        #expect(warnings.contains { $0.hasPrefix("root AGENTS.md") })
        #expect(warnings.contains { $0.hasPrefix("file a/AGENTS.md") })
        #expect(warnings.contains { $0.hasPrefix("chain c/AGENTS.md") })
        #expect(!warnings.contains { $0.contains("b/AGENTS.md") })
        #expect(Self.headroomWarnings([("AGENTS.md", root), ("a/AGENTS.md", file - root)]).isEmpty)
    }

    @Test func chainsSumTheFileAndItsAncestorsOnly() {
        let docs: [(path: String, bytes: Int)] = [
            ("AGENTS.md", 10), ("a/AGENTS.md", 5), ("a/b/AGENTS.md", 3), ("ab/AGENTS.md", 7), ("c/d/AGENTS.md", 2),
        ]
        let chains = Self.loadedChains(docs)
        #expect(chains.map(\.path) == docs.map(\.path))
        // `ab/` is not under `a/`; `c/d/` has no `c/AGENTS.md` between it and the root.
        #expect(chains.map(\.bytes) == [10, 15, 18, 17, 12])
    }

    @Test func finderSkipsExcludedDirectoriesAndReportsSizes() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("agents-guard-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let fm = FileManager.default
        try fm.createDirectory(at: root.appendingPathComponent("a"), withIntermediateDirectories: true)
        try fm.createDirectory(at: root.appendingPathComponent(".build/x"), withIntermediateDirectories: true)
        try Data(count: 10).write(to: root.appendingPathComponent("AGENTS.md"))
        try Data(count: 7).write(to: root.appendingPathComponent("a/AGENTS.md"))
        try Data(count: 99).write(to: root.appendingPathComponent(".build/x/AGENTS.md"))
        let docs = Self.agentsDocs(under: root)
        #expect(docs.map(\.path) == ["AGENTS.md", "a/AGENTS.md"])
        #expect(docs.map(\.bytes) == [10, 7])
    }
}
