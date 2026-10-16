import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

@Suite struct PathsAndSlugTests {
    @Test func defaultPathsHonorPercolatorHome() {
        let paths = PercolatorPaths.default(environment: ["PERCOLATOR_HOME": "/tmp/custom-percolator"])
        #expect(paths.root.path == "/tmp/custom-percolator")
        #expect(paths.socket.path == "/tmp/custom-percolator/daemon.sock")
        #expect(paths.configFile.path == "/tmp/custom-percolator/config.json")
    }

    @Test func defaultPathsFallBackToHomeDotPercolator() {
        let paths = PercolatorPaths.default(environment: [:])
        #expect(paths.root.lastPathComponent == ".percolator")
    }

    @Test func projectDirectoryUsesLocalID() {
        let paths = PercolatorPaths(root: URL(fileURLWithPath: "/x", isDirectory: true))
        let id = ProjectID(host: HostID(rawValue: "studio"), local: "p1")
        #expect(paths.projectDirectory(id).path == "/x/projects/p1")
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

    @Test func hostIdentityIsCreatedOnceAndPersisted() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let paths = PercolatorPaths(root: temp.url)
        try paths.createDirectories()
        let first = try HostIdentity.loadOrCreate(paths: paths, hostName: "Hugos-Mac-Studio.local")
        #expect(first == HostID(rawValue: "hugos-mac-studio"))
        let second = try HostIdentity.loadOrCreate(paths: paths, hostName: "Renamed.local")
        #expect(second == first)
    }
}
