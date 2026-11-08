import CryptoKit
import Foundation
import Testing
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct HostKeyStoreTests {
    private func mode(_ url: URL) throws -> Int {
        ((try FileManager.default.attributesOfItem(atPath: url.path))[.posixPermissions] as? NSNumber)?.intValue ?? -1
    }

    @Test func createsA0600KeyInA0700Directory() throws {
        let temp = try TempDir()
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        try paths.createRemoteRoot()
        _ = try HostKeyStore.loadOrCreate(at: paths.hostKeyFile)
        #expect(try mode(paths.hostKeyFile) == 0o600)
        #expect(try mode(paths.remoteRoot) == 0o700)
        #expect(try Data(contentsOf: paths.hostKeyFile).count == 32)
    }

    @Test func createRemoteRootCreates0700AndTightensALooseDirectory() throws {
        let temp = try TempDir()
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        try paths.createRemoteRoot()
        #expect(try mode(paths.remoteRoot) == 0o700)
        chmod(paths.remoteRoot.path, 0o755)
        try paths.createRemoteRoot()
        #expect(try mode(paths.remoteRoot) == 0o700)
    }

    @Test func leavesNoTemporaryFileBehind() throws {
        let temp = try TempDir()
        let url = temp.url.appending(path: "remote/host.key")
        _ = try HostKeyStore.loadOrCreate(at: url)
        #expect(try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path) == ["host.key"])
    }

    @Test func createsMissingDirectoryWith0700() throws {
        let temp = try TempDir()
        let url = temp.url.appending(path: "remote/host.key")
        _ = try HostKeyStore.loadOrCreate(at: url)
        #expect(try mode(url.deletingLastPathComponent()) == 0o700)
    }

    @Test func reloadReturnsTheSameKey() throws {
        let temp = try TempDir()
        let url = temp.url.appending(path: "host.key")
        let first = try HostKeyStore.loadOrCreate(at: url)
        let second = try HostKeyStore.loadOrCreate(at: url)
        #expect(first.rawRepresentation == second.rawRepresentation)
    }

    @Test func reloadTightensALooseMode() throws {
        let temp = try TempDir()
        let url = temp.url.appending(path: "host.key")
        _ = try HostKeyStore.loadOrCreate(at: url)
        chmod(url.path, 0o644)
        _ = try HostKeyStore.loadOrCreate(at: url)
        #expect(try mode(url) == 0o600)
    }

    @Test(arguments: [0, 16, 31, 33, 64]) func corruptFileThrowsAndIsNeverOverwritten(size: Int) throws {
        let temp = try TempDir()
        let url = temp.url.appending(path: "host.key")
        let junk = Data(repeating: 7, count: size)
        try junk.write(to: url)
        #expect(throws: HostKeyError.corrupt) { try HostKeyStore.loadOrCreate(at: url) }
        #expect(try Data(contentsOf: url) == junk)
    }
}
