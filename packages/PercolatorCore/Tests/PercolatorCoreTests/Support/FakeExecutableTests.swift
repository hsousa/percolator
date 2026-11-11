import Darwin
import Foundation
import Testing

@testable import PercolatorCore

/// Fake executables are hard links to one master per content (#460): every new executable file costs a Gatekeeper scan,
/// so a test run writes each script once, not once per test.
@Suite(.timeLimit(.minutes(1)))
struct FakeExecutableTests {
    private static func inode(_ url: URL) -> ino_t? {
        var info = stat()
        return lstat(url.path, &info) == 0 ? info.st_ino : nil
    }

    @Test func theSameScriptAtTwoPathsIsOneFileThatRuns() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let script = "#!/bin/sh\necho \"ran $0\"\n"
        let first = temp.url.appending(path: "a/tool")
        let second = temp.url.appending(path: "b/tool")
        try FakeExecutable.install(script, at: first)
        try FakeExecutable.install(script, at: second)
        #expect(Self.inode(first) != nil)
        #expect(Self.inode(first) == Self.inode(second))
        let result = try await ProcessRunner().run(second, arguments: [], currentDirectory: nil, environment: [:], timeout: .seconds(30))
        #expect(result.stdout.hasPrefix("ran /") && result.stdout.hasSuffix("/b/tool\n"), "$0 is the test's own path: \(result.stdout)")
    }

    @Test func anotherScriptIsAnotherFile() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let first = temp.url.appending(path: "one")
        let second = temp.url.appending(path: "two")
        try FakeExecutable.install("#!/bin/sh\nexit 1\n", at: first)
        try FakeExecutable.install("#!/bin/sh\nexit 2\n", at: second)
        #expect(Self.inode(first) != Self.inode(second))
    }

    @Test func reinstallingReplacesTheFileAndNeverWritesTheShared() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let tool = temp.url.appending(path: "tool")
        let other = temp.url.appending(path: "other")
        try FakeExecutable.install("#!/bin/sh\nexit 3\n", at: tool)
        try FakeExecutable.install("#!/bin/sh\nexit 3\n", at: other)
        try FakeExecutable.install("#!/bin/sh\nexit 4\n", at: tool)
        #expect(try String(contentsOf: tool, encoding: .utf8) == "#!/bin/sh\nexit 4\n")
        #expect(try String(contentsOf: other, encoding: .utf8) == "#!/bin/sh\nexit 3\n", "the other link still has the old script")
    }

    @Test func theSharedFileIsReadOnlyExecutable() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let tool = temp.url.appending(path: "tool")
        try FakeExecutable.install("#!/bin/sh\nexit 5\n", at: tool)
        var info = stat()
        #expect(lstat(tool.path, &info) == 0)
        #expect(info.st_mode & 0o777 == 0o555)
        #expect(FileManager.default.isExecutableFile(atPath: tool.path))
        #expect(open(tool.path, O_WRONLY) == -1, "an in-place write would change every test's copy")
    }

    /// A symlink to the same master `install` links (#507): one file to scan, run under the link's own path.
    @Test func aSymlinkInstallPointsAtTheSharedMasterAndRunsAsItsOwnPath() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let script = "#!/bin/sh\necho \"ran $0\"\n"
        let linked = temp.url.appending(path: "a/tool")
        let symlinked = temp.url.appending(path: "B.app/Contents/MacOS/tool")
        try FakeExecutable.install(script, at: linked)
        try FakeExecutable.installSymlink(script, at: symlinked)
        try FakeExecutable.installSymlink(script, at: symlinked) // replaces its own link
        var info = stat()
        #expect(lstat(symlinked.path, &info) == 0 && info.st_mode & S_IFMT == S_IFLNK)
        var target = stat()
        #expect(stat(symlinked.path, &target) == 0 && target.st_ino == Self.inode(linked))
        let result = try await ProcessRunner().run(symlinked, arguments: [], currentDirectory: nil, environment: [:], timeout: .seconds(30))
        #expect(result.stdout.hasPrefix("ran /") && result.stdout.hasSuffix("/B.app/Contents/MacOS/tool\n"), "$0 is the link, not the master: \(result.stdout)")
    }

    /// A failure names the call and the path (#507): a bare `POSIXError` said only "Operation not permitted".
    @Test func aFailureNamesTheCallAndThePath() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let directory = temp.url.appending(path: "tool")
        try FileManager.default.createDirectory(at: directory.appending(path: "inside"), withIntermediateDirectories: true)
        do {
            try FakeExecutable.install("#!/bin/sh\nexit 6\n", at: directory)
            Issue.record("installing over a directory should throw")
        } catch {
            let text = String(describing: error)
            #expect(text.contains("unlink") && text.contains(directory.path), "\(text)")
        }
    }

    /// Test files make executables only through `FakeExecutable` (a file mode with an execute bit next to a script).
    /// A line that sets such a mode on a directory says so with `not-an-executable`.
    @Test func testSourcesMakeExecutablesOnlyThroughFakeExecutable() throws {
        let tests = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let mode = try Regex(#"(posixPermissions: |chmod\([^)]*, )0o[0-7]*[1357]\b"#)
        var offenders: [String] = []
        let files = FileManager.default.enumerator(at: tests, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
        for file in files where file.pathExtension == "swift" && file.lastPathComponent != "FakeExecutable.swift" {
            let text = try String(contentsOf: file, encoding: .utf8)
            guard text.contains("#!/") else { continue }
            for (number, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated()
            where line.contains(mode) && !line.contains("not-an-executable") && !line.contains("createDirectory") {
                offenders.append("\(file.lastPathComponent):\(number + 1)")
            }
        }
        #expect(offenders.isEmpty, "use FakeExecutable.install: \(offenders)")
    }

    /// A copy or clone of an executable or app bundle is a new file with its own scan: hard-link it instead
    /// (`linkItem`, `FakeExecutable.install`). A copy that is never run says so with `not-an-executable`.
    @Test func testSourcesNeverCopyOrCloneAnExecutable() throws {
        let tests = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let copy = try Regex(#"copyItem\(at: [^,]*(executable|[aA]pp\b|builtApp|fake)|"/bin/cp", \["-c""#)
        var offenders: [String] = []
        let files = FileManager.default.enumerator(at: tests, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
        for file in files where file.pathExtension == "swift" && file.lastPathComponent != "FakeExecutableTests.swift" {
            let text = try String(contentsOf: file, encoding: .utf8)
            for (number, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated()
            where line.contains(copy) && !line.contains("not-an-executable") {
                offenders.append("\(file.lastPathComponent):\(number + 1)")
            }
        }
        #expect(offenders.isEmpty, "hard-link instead: \(offenders)")
    }
}
