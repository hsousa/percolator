import Foundation
import Testing

/// Every tracked `AGENTS.md` is paid in tokens each time an agent touches its directory (#382, AGENTS.md doc rules):
/// no file over `maxFileBytes`, all files together under `maxTotalBytes`. Scans the repo via `#filePath`.
@Suite(.timeLimit(.minutes(1))) struct AgentsDocSizeGuardTests {
    static let maxFileBytes = 20 * 1024
    static let maxTotalBytes = 250 * 1024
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

    @Test func finderSeesTheRootDocument() {
        let docs = Self.agentsDocs(under: Self.repoRoot)
        #expect(docs.contains { $0.path == "AGENTS.md" })
    }

    @Test func noFileExceedsTheBudget() {
        let over = Self.agentsDocs(under: Self.repoRoot).filter { $0.bytes > Self.maxFileBytes }
        #expect(over.isEmpty, "AGENTS.md over \(Self.maxFileBytes) bytes: \(over.map { "\($0.path) \($0.bytes)" })")
    }

    @Test func totalStaysUnderTheBudget() {
        let docs = Self.agentsDocs(under: Self.repoRoot)
        let total = docs.reduce(0) { $0 + $1.bytes }
        #expect(total <= Self.maxTotalBytes, "AGENTS.md total \(total) bytes exceeds \(Self.maxTotalBytes)")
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
