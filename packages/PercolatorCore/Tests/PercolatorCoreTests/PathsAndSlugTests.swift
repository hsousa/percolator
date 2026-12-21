import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct PathsAndSlugTests {
    @Test func defaultPathsHonorPercolatorHome() {
        let paths = PercolatorPaths.default(environment: ["PERCOLATOR_HOME": "/tmp/custom-percolator"])
        #expect(paths.root.path == "/tmp/custom-percolator")
        #expect(paths.socket.path == "/tmp/custom-percolator/daemon.sock")
        #expect(paths.configFile.path == "/tmp/custom-percolator/config.json")
    }

    @Test func defaultPathsFallBackToHomeDotPercolatorDev() {
        // Tests run a Debug build, which keeps its files apart from a stable install's `~/.percolator`.
        let paths = PercolatorPaths.default(environment: [:])
        #expect(paths.root.lastPathComponent == ".percolator-dev")
    }

    @Test func projectDirectoryUsesLocalID() {
        let paths = PercolatorPaths(root: URL(fileURLWithPath: "/x", isDirectory: true))
        let id = ProjectID(host: HostID(rawValue: "studio"), local: "p1")
        #expect(paths.projectDirectory(id).path == "/x/projects/p1")
    }

    @Test(arguments: ["../x", "a/b", ".hidden", "", "..", "sp ace", "nul\u{0}x", String(repeating: "a", count: 129)])
    func anUnsafeProjectIDNeverEscapesTheProjectsRoot(local: String) {
        let paths = PercolatorPaths(root: URL(fileURLWithPath: "/x", isDirectory: true))
        #expect(!PercolatorPaths.isSafeFileName(local))
        let directory = paths.projectDirectory(ProjectID(host: HostID(rawValue: "studio"), local: local))
        #expect(directory.deletingLastPathComponent().path == "/x/projects")
    }

    @Test(arguments: ["p1", "3f2b8c1e-0a52-4b9d-9d1e-5a7c0e6f1b44", "a.b_c-d", String(repeating: "a", count: 128)])
    func safeFileNamesAreAccepted(name: String) {
        #expect(PercolatorPaths.isSafeFileName(name))
    }

    @Test(arguments: [
        ("Fix Sync!", "fix-sync"),
        ("  --Hello__World-- ", "hello-world"),
        ("CloudKit v2", "cloudkit-v2"),
        ("🔥", "session"),
    ])
    func slugs(_ input: String, _ expected: String) {
        #expect(Slug.make(input) == expected)
    }

    /// A Debug and a Release daemon on one Mac get different ids; an id already stored is kept by both.
    @Test(arguments: [(false, "hugos-mac-studio"), (true, "hugos-mac-studio-dev")])
    func hostIdentityIsCreatedOnceAndPersisted(debug: Bool, expected: String) throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let paths = PercolatorPaths(root: temp.url)
        try paths.createDirectories()
        let first = try HostIdentity.loadOrCreate(paths: paths, hostName: "Hugos-Mac-Studio.local", debug: debug)
        #expect(first == HostID(rawValue: expected))
        let second = try HostIdentity.loadOrCreate(paths: paths, hostName: "Renamed.local", debug: !debug)
        #expect(second == first)
    }
}
