import Foundation
import Testing
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct CanonicalPathTests {
    /// `<temp>/root` (real dir) with `link` → `<temp>/elsewhere/sub`; returns temp, canonical root, canonical elsewhere.
    private func makeTree() throws -> (TempDir, root: String, elsewhere: String) {
        let temp = try TempDir()
        let fm = FileManager.default
        let root = temp.url.appending(path: "root", directoryHint: .isDirectory)
        let sub = temp.url.appending(path: "elsewhere/sub", directoryHint: .isDirectory)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        try fm.createDirectory(at: sub, withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: root.appending(path: "link").path, withDestinationPath: sub.path)
        return (temp, root.canonicalized.path, temp.url.appending(path: "elsewhere").canonicalized.path)
    }

    private func canonical(_ path: String) -> String {
        URL(fileURLWithPath: path).canonicalized.path
    }

    @Test func dotDotAfterASymlinkResolvesThroughTheLink() throws {
        let (temp, root, elsewhere) = try makeTree()
        defer { temp.remove() }
        #expect(canonical(root + "/link/..") == elsewhere)
        #expect(canonical(root + "/link/../sub") == elsewhere + "/sub")
        #expect(canonical(root + "/link/../..") == temp.url.canonicalized.path)
    }

    /// #476: an existing regular file canonicalizes without a directory hint (`spec.md`, never `spec.md/`): `files.watch` keyed a
    /// follow by it and no FSEvents path ever matched.
    @Test func anExistingFileHasNoDirectoryHint() throws {
        let (temp, root, _) = try makeTree()
        defer { temp.remove() }
        let file = URL(fileURLWithPath: root + "/spec.md")
        try Data("a".utf8).write(to: file)
        #expect(!file.canonicalized.hasDirectoryPath)
        #expect(file.canonicalized.path(percentEncoded: false) == root + "/spec.md")
        #expect(URL(fileURLWithPath: root + "/link").canonicalized.hasDirectoryPath)
    }

    @Test func existingPathsResolveAsBefore() throws {
        let (temp, root, elsewhere) = try makeTree()
        defer { temp.remove() }
        #expect(canonical(root) == root)
        #expect(canonical(root + "/") == root)
        #expect(canonical(root + "/./") == root)
        #expect(canonical(root + "//link") == elsewhere + "/sub")
        #expect(canonical("/tmp") == "/private/tmp")
        #expect(URL(fileURLWithPath: root).canonicalized.hasDirectoryPath)
    }

    @Test func missingPathUnderASymlinkedAncestorResolvesThroughIt() throws {
        let (temp, root, elsewhere) = try makeTree()
        defer { temp.remove() }
        #expect(canonical(root + "/link/missing/file.txt") == elsewhere + "/sub/missing/file.txt")
    }

    @Test func dotDotInsideTheMissingTailCollapsesTextually() throws {
        let (temp, root, elsewhere) = try makeTree()
        defer { temp.remove() }
        #expect(canonical(root + "/missing/../other/file") == root + "/other/file")
        #expect(canonical(root + "/link/missing/../file") == elsewhere + "/sub/file")
        #expect(canonical(root + "/missing/./deeper/../file") == root + "/missing/file")
    }

    @Test func dotDotAboveAMissingComponentLeadsBackToAnExistingDirectory() throws {
        let (temp, root, elsewhere) = try makeTree()
        defer { temp.remove() }
        #expect(canonical(root + "/missing/..") == root)
        #expect(canonical(root + "/link/missing/../..") == elsewhere)
        #expect(canonical(root + "/a/b/../../link") == elsewhere + "/sub")
    }

    @Test func danglingSymlinkKeepsItsNameUnderTheResolvedParent() throws {
        let (temp, root, _) = try makeTree()
        defer { temp.remove() }
        try FileManager.default.createSymbolicLink(atPath: root + "/dangling", withDestinationPath: root + "/nowhere")
        #expect(canonical(root + "/dangling") == root + "/dangling")
        #expect(canonical(root + "/dangling/../x") == root + "/x")
    }

    @Test func relativeInputResolvesAgainstTheWorkingDirectory() {
        let name = "canonical-missing-\(UUID().uuidString)"
        let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).canonicalized.path
        #expect(URL(fileURLWithPath: name).canonicalized.path == cwd + "/" + name)
    }

    /// The kernel-order walk from `/` over every component, as `canonicalized` did before it started at the deepest
    /// existing ancestor: the shortcut must only save realpath calls, never change a result.
    private func fullWalk(_ path: String) -> String {
        func realpath(_ path: String) -> String? {
            guard let resolved = Darwin.realpath(path, nil) else { return nil }
            defer { free(resolved) }
            return String(cString: resolved)
        }
        if let whole = realpath(path) { return whole }
        var resolved = realpath("/") ?? "/"
        var missing: [String] = []
        for component in path.split(separator: "/").map(String.init) {
            switch component {
            case ".":
                continue
            case "..":
                if missing.popLast() == nil { resolved = (resolved as NSString).deletingLastPathComponent }
            default:
                if missing.isEmpty, let next = realpath(resolved == "/" ? "/" + component : resolved + "/" + component) {
                    resolved = next
                } else {
                    missing.append(component)
                }
            }
        }
        return missing.reduce(resolved) { ($0 as NSString).appendingPathComponent($1) }
    }

    @Test func missingPathsMatchTheFullWalk() throws {
        let (temp, root, _) = try makeTree()
        defer { temp.remove() }
        try Data().write(to: URL(fileURLWithPath: root + "/file"))
        let raw = temp.url.path + "/root"
        let shapes = [
            "/a/b/c/d/e/f/g/h/i/j",
            "/link/a/b/c/d/e/f/g/h/i/j",
            "/a/b/../c",
            "/link/missing/../../x/y",
            "/missing/../link/../sub/z",
            "/link/../sub/missing/../../q",
            "/./missing/./deeper",
            "/file/x",
            "/file/./x",
            "/file/../x",
            "/link/./missing/..",
        ]
        for shape in shapes {
            for base in [root, raw] {
                let path = base + shape
                #expect(canonical(path) == fullWalk(path), "\(path)")
            }
        }
        let underRoot = "/nonexistent-\(UUID().uuidString)/x/../y"
        #expect(canonical(underRoot) == fullWalk(underRoot))
    }

    @Test func caseInsensitivityFollowsTheDeepestExistingAncestor() throws {
        let (temp, root, _) = try makeTree()
        defer { temp.remove() }
        let expected = URL(fileURLWithPath: root).isOnCaseInsensitiveVolume
        #expect(URL(fileURLWithPath: root + "/link/..").isOnCaseInsensitiveVolume == expected)
        #expect(URL(fileURLWithPath: root + "/link/missing/../x").isOnCaseInsensitiveVolume == expected)
    }
}
