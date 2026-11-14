import Foundation
import Synchronization
import Testing
import PercolatorProtocol
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct DirectoryListerTests {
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

    // MARK: listConfined (Files tab, #226)

    @Test func listConfinedListsEverythingAndKeepsSymlinksAsUnfollowedLeaves() throws {
        let temp = try makeTree()
        defer { temp.remove() }
        let entries = try DirectoryLister().listConfined(temp.url)
        #expect(entries.map(\.name) == [".hidden", "Alpha", "beta", "broken", "file.txt", "link"])
        #expect(entries.first { $0.name == "file.txt" } == .init(name: "file.txt", isDirectory: false, isSymlink: false, size: 1, isReadable: true))
        #expect(entries.first { $0.name == "beta" } == .init(name: "beta", isDirectory: true, isSymlink: false, size: nil, isReadable: true))
        // A link to a folder is a leaf: never followed, so no size and nothing read through it.
        #expect(entries.first { $0.name == "link" } == .init(name: "link", isDirectory: false, isSymlink: true, size: nil, isReadable: false))
        #expect(entries.first { $0.name == "broken" }?.isSymlink == true)
    }

    @Test func listConfinedRefusesASymlinkInAnyComponent() throws {
        let temp = try makeTree()
        defer { temp.remove() }
        let outside = try TempDir()
        defer { outside.remove() }
        try FileManager.default.createDirectory(at: outside.url.appending(path: "inner"), withIntermediateDirectories: true)
        try "secret".write(to: outside.url.appending(path: "inner/secret.txt"), atomically: true, encoding: .utf8)
        // As if swapped in after `Confinement` resolved the path: an intermediate component, and the folder itself.
        let swapped = temp.url.appending(path: "swapped")
        try FileManager.default.createSymbolicLink(atPath: swapped.path, withDestinationPath: outside.url.path)
        for url in [swapped.appending(path: "inner"), swapped] {
            let error = #expect(throws: ProtocolError.self) { try DirectoryLister().listConfined(url) }
            #expect(error?.code == .notFound)
            #expect(error?.message.contains("secret") == false)
        }
        // The unconfined `host.browse` lister still follows it.
        #expect(try DirectoryLister().list(swapped.appending(path: "inner"), foldersOnly: false, includeHidden: true).map(\.name) == ["secret.txt"])
    }

    @Test func listConfinedMapsMissingFileAndLockedFolders() throws {
        let temp = try makeTree()
        let beta = temp.url.appending(path: "beta")
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: beta.path)
            temp.remove()
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: beta.path)
        let cases: [(URL, ProtocolError.Code)] = [
            (temp.url.appending(path: "nope"), .notFound), (temp.url.appending(path: "file.txt"), .invalidRequest), (beta, .permissionDenied),
        ]
        for (url, code) in cases {
            let error = #expect(throws: ProtocolError.self) { try DirectoryLister().listConfined(url) }
            #expect(error?.code == code)
        }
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

    /// A cancelled caller (a test's time limit, a dropped request) stops waiting at once, even when the work is stuck and
    /// the deadline's clock never moves (#599: a hung read kept a whole mass-failed Core run open).
    @Test func aCancelledCallerStopsWaitingOnStalledWork() async {
        let gate = DispatchSemaphore(value: 0)
        let freed = Atomic<Bool>(false)
        let free: @Sendable () -> Void = { if !freed.exchange(true, ordering: .relaxed) { gate.signal() } }
        defer { free() }
        let waiting = Task {
            try await Deadline.run(seconds: 5, timeoutMessage: "slow", clock: ManualClock()) { gate.wait(); return 1 }
        }
        waiting.cancel()
        // Backstop, not logic: frees the work after 5 s so a caller that ignores cancellation fails below, not on the limit.
        DispatchQueue.global().asyncAfter(deadline: .now() + 5) { free() }
        var thrown: (any Error)?
        do { _ = try await untilCancelled(waiting) } catch { thrown = error }
        let freedFirst = freed.load(ordering: .relaxed)
        #expect(!freedFirst, "the caller waited for the stuck work")
        #expect(thrown is CancellationError)
    }
}
