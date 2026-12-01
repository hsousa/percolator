import Foundation
import PercolatorProtocol

/// The changed files as a folder tree for the Diff navigator (#1152): one level per folder (a single-child chain is never
/// merged), folders before files, names in natural order ignoring case, folders carrying the rolled-up counts of
/// everything under them (a binary file adds none). Cards follow `filePaths`, so they read in the navigator's order. Pure.
public struct DiffTree: Equatable, Sendable {
    public struct Row: Equatable, Identifiable, Sendable {
        public enum Kind: Equatable, Sendable {
            case folder(path: String)
            case file(DiffFileSummary)
        }

        public let kind: Kind
        public let name: String
        public let depth: Int
        public let additions: Int
        public let deletions: Int
        /// A folder whose children are hidden; always false for a file.
        public let isCollapsed: Bool

        public var id: String {
            switch kind {
            case .folder(let path): "folder:\(path)"
            case .file(let file): "file:\(file.path)"
            }
        }
    }

    private struct Folder: Equatable {
        var name: String
        var path: String
        var folders: [Folder] = []
        var files: [DiffFileSummary] = []
        var additions = 0
        var deletions = 0
    }

    private let root: Folder

    public init(files: [DiffFileSummary]) {
        var root = Folder(name: "", path: "")
        for file in files {
            Self.insert(file, components: file.path.split(separator: "/").dropLast().map(String.init), into: &root)
        }
        self.root = Self.sorted(root)
    }

    /// Every file's path in tree order.
    public var filePaths: [String] {
        var paths: [String] = []
        Self.collect(root, into: &paths)
        return paths
    }

    /// The rows on screen: folders in `collapsed` (by path) hide everything under them.
    public func rows(collapsed: Set<String>) -> [Row] {
        var rows: [Row] = []
        Self.append(root, depth: 0, collapsed: collapsed, into: &rows)
        return rows
    }

    private static func insert(_ file: DiffFileSummary, components: [String], into folder: inout Folder) {
        let lines = file.isBinary ? (0, 0) : (file.additions, file.deletions)
        guard let first = components.first else {
            folder.files.append(file)
            return
        }
        let path = folder.path.isEmpty ? first : "\(folder.path)/\(first)"
        let index: Int
        if let found = folder.folders.firstIndex(where: { $0.name == first }) {
            index = found
        } else {
            folder.folders.append(Folder(name: first, path: path))
            index = folder.folders.count - 1
        }
        folder.folders[index].additions += lines.0
        folder.folders[index].deletions += lines.1
        insert(file, components: Array(components.dropFirst()), into: &folder.folders[index])
    }

    private static func sorted(_ folder: Folder) -> Folder {
        var folder = folder
        folder.folders = folder.folders.map(sorted).sorted { ordered($0.name, $1.name) }
        folder.files.sort { ordered(name(of: $0.path), name(of: $1.path)) }
        return folder
    }

    private static func ordered(_ lhs: String, _ rhs: String) -> Bool {
        let order = lhs.compare(rhs, options: [.caseInsensitive, .numeric])
        return order == .orderedSame ? lhs < rhs : order == .orderedAscending
    }

    private static func name(of path: String) -> String {
        path.split(separator: "/").last.map(String.init) ?? path
    }

    private static func collect(_ folder: Folder, into paths: inout [String]) {
        for child in folder.folders { collect(child, into: &paths) }
        paths.append(contentsOf: folder.files.map(\.path))
    }

    private static func append(_ folder: Folder, depth: Int, collapsed: Set<String>, into rows: inout [Row]) {
        for child in folder.folders {
            let isCollapsed = collapsed.contains(child.path)
            rows.append(Row(
                kind: .folder(path: child.path), name: child.name, depth: depth, additions: child.additions, deletions: child.deletions,
                isCollapsed: isCollapsed
            ))
            if !isCollapsed { append(child, depth: depth + 1, collapsed: collapsed, into: &rows) }
        }
        for file in folder.files {
            rows.append(Row(
                kind: .file(file), name: name(of: file.path), depth: depth, additions: file.additions, deletions: file.deletions,
                isCollapsed: false
            ))
        }
    }
}
