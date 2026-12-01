import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// The navigator's folder tree (#1152): one level per folder, never merged chains, folders before files, rolled-up counts.
@Suite(.timeLimit(.minutes(1))) struct DiffTreeTests {
    static func file(_ path: String, _ additions: Int = 1, _ deletions: Int = 0, binary: Bool = false) -> DiffFileSummary {
        DiffFileSummary(path: path, status: .modified, additions: additions, deletions: deletions, isBinary: binary, hash: "h-\(path)")
    }

    static let files = [
        file("README.md", 2, 0),
        file("packages/UI/Sources/Diff/Card.swift", 10, 3),
        file("packages/UI/Sources/Diff/Tree.swift", 4, 0),
        file("packages/UI/Sources/Tokens.swift", 1, 1),
        file("apps/mac/AGENTS.md", 2, 0),
        file("apps/mac/icon.png", 0, 0, binary: true),
    ]

    @Test func everyFolderIsItsOwnLevelEvenWithOneChild() {
        let rows = DiffTree(files: Self.files).rows(collapsed: [])
        #expect(rows.map(\.depth) == [0, 1, 2, 2, 0, 1, 2, 3, 4, 4, 3, 0])
        #expect(rows.map(\.name) == [
            "apps", "mac", "AGENTS.md", "icon.png",
            "packages", "UI", "Sources", "Diff", "Card.swift", "Tree.swift", "Tokens.swift",
            "README.md",
        ])
    }

    @Test func foldersRollUpTheCountsOfEverythingUnderThem() {
        let rows = DiffTree(files: Self.files).rows(collapsed: [])
        let folders = Dictionary(uniqueKeysWithValues: rows.compactMap { row -> (String, DiffPresentation.Totals)? in
            guard case .folder(let path) = row.kind else { return nil }
            return (path, DiffPresentation.Totals(additions: row.additions, deletions: row.deletions))
        })
        #expect(folders["packages"] == DiffPresentation.Totals(additions: 15, deletions: 4))
        #expect(folders["packages/UI/Sources"] == DiffPresentation.Totals(additions: 15, deletions: 4))
        #expect(folders["packages/UI/Sources/Diff"] == DiffPresentation.Totals(additions: 14, deletions: 3))
        // A binary file adds nothing to its folder's line counts.
        #expect(folders["apps/mac"] == DiffPresentation.Totals(additions: 2, deletions: 0))
    }

    @Test func aCollapsedFolderHidesEverythingUnderIt() {
        let rows = DiffTree(files: Self.files).rows(collapsed: ["packages/UI/Sources"])
        #expect(rows.map(\.name) == ["apps", "mac", "AGENTS.md", "icon.png", "packages", "UI", "Sources", "README.md"])
        #expect(rows.first { $0.name == "Sources" }?.isCollapsed == true)
        #expect(rows.first { $0.name == "UI" }?.isCollapsed == false)
    }

    @Test func filePathsFollowTheTreeOrderSoCardsMatchTheNavigator() {
        #expect(DiffTree(files: Self.files).filePaths == [
            "apps/mac/AGENTS.md", "apps/mac/icon.png",
            "packages/UI/Sources/Diff/Card.swift", "packages/UI/Sources/Diff/Tree.swift", "packages/UI/Sources/Tokens.swift",
            "README.md",
        ])
    }

    @Test func namesSortNaturallyAndIgnoringCase() {
        let tree = DiffTree(files: [Self.file("b10.txt"), Self.file("B2.txt"), Self.file("a.txt")])
        #expect(tree.filePaths == ["a.txt", "B2.txt", "b10.txt"])
    }

    @Test func anEmptyDiffHasNoRows() {
        #expect(DiffTree(files: []).rows(collapsed: []).isEmpty)
        #expect(DiffTree(files: []).filePaths.isEmpty)
    }

    @Test func fileRowsCarryTheirSummaryAndAFolderRowItsPath() throws {
        let rows = DiffTree(files: Self.files).rows(collapsed: [])
        let card = try #require(rows.first { $0.name == "Card.swift" })
        #expect(card.kind == .file(Self.files[1]))
        #expect(card.id == "file:packages/UI/Sources/Diff/Card.swift")
        let folder = try #require(rows.first { $0.name == "Diff" })
        #expect(folder.id == "folder:packages/UI/Sources/Diff")
    }
}
