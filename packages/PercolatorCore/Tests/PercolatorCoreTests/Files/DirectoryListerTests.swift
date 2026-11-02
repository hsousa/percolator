import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

@Suite struct DirectoryListerTests {
    private func makeTree() throws -> TempDir {
        let temp = try TempDir()
        let fm = FileManager.default
        try fm.createDirectory(at: temp.url.appending(path: "beta"), withIntermediateDirectories: true)
        try fm.createDirectory(at: temp.url.appending(path: "Alpha"), withIntermediateDirectories: true)
        try fm.createDirectory(at: temp.url.appending(path: ".hidden"), withIntermediateDirectories: true)
        try "x".write(to: temp.url.appending(path: "file.txt"), atomically: true, encoding: .utf8)
        try fm.createSymbolicLink(atPath: temp.url.appending(path: "link").path, withDestinationPath: temp.url.appending(path: "beta").path)
        try fm.createSymbolicLink(atPath: temp.url.appending(path: "broken").path, withDestinationPath: "/nonexistent/percolator")
        return temp
    }

    @Test func foldersOnlySkipsFilesHiddenAndBrokenLinksAndSortsLikeFinder() throws {
        let temp = try makeTree()
        defer { temp.remove() }
        let entries = try DirectoryLister().list(temp.url, foldersOnly: true, includeHidden: false)
        #expect(entries.map(\.name) == ["Alpha", "beta", "link"])
        #expect(entries.allSatisfy { $0.isDirectory })
        #expect(entries.first { $0.name == "link" }?.isSymlink == true)
        #expect(entries.allSatisfy { $0.isReadable })
    }

    @Test func everythingListsFilesWithSizesAndHiddenNames() throws {
        let temp = try makeTree()
        defer { temp.remove() }
        let entries = try DirectoryLister().list(temp.url, foldersOnly: false, includeHidden: true)
        #expect(entries.map(\.name) == [".hidden", "Alpha", "beta", "broken", "file.txt", "link"])
        #expect(entries.first { $0.name == "file.txt" }?.size == 1)
        let broken = try #require(entries.first { $0.name == "broken" })
        #expect(broken.isSymlink && !broken.isDirectory && !broken.isReadable)
    }

    @Test func anUnreadableFolderIsFlaggedAndListingItIsPermissionDenied() throws {
        let temp = try makeTree()
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: temp.url.appending(path: "beta").path)
            temp.remove()
        }
        let beta = temp.url.appending(path: "beta")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: beta.path)
        let entries = try DirectoryLister().list(temp.url, foldersOnly: true, includeHidden: false)
        #expect(entries.first { $0.name == "beta" }?.isReadable == false)
        let error = #expect(throws: ProtocolError.self) { try DirectoryLister().list(beta, foldersOnly: true, includeHidden: false) }
        #expect(error?.code == .permissionDenied)
    }

    @Test func aMissingFolderIsNotFound() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let error = #expect(throws: ProtocolError.self) {
            try DirectoryLister().list(temp.url.appending(path: "nope"), foldersOnly: true, includeHidden: false)
        }
        #expect(error?.code == .notFound)
    }

    @Test func deadlineReturnsFastWork() async throws {
        let value = try await Deadline.run(seconds: 5, timeoutMessage: "slow") { 42 }
        #expect(value == 42)
    }

    @Test func aFileIsNotAFolder() throws {
        let temp = try makeTree()
        defer { temp.remove() }
        let error = #expect(throws: ProtocolError.self) {
            try DirectoryLister().list(temp.url.appending(path: "file.txt"), foldersOnly: true, includeHidden: false)
        }
        #expect(error?.code == .invalidRequest)
        #expect(error?.message.hasPrefix("Not a folder: ") == true)
    }

    @Test func deadlineGivesUpOnStalledWork() async {
        let gate = DispatchSemaphore(value: 0)
        defer { gate.signal() }
        do {
            _ = try await Deadline.run(seconds: 0.2, timeoutMessage: "slow") { gate.wait(); return 1 }
            Issue.record("expected a timeout")
        } catch let error as ProtocolError {
            #expect(error.code == .internalError)
            #expect(error.message == "slow")
        } catch {
            Issue.record("unexpected \(error)")
        }
    }
}
