import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorUI

@MainActor @Suite(.timeLimit(.minutes(1))) struct AttachmentPreviewFilesTests {
    static func isQuarantined(_ url: URL) -> Bool { getxattr(url.path(percentEncoded: false), "com.apple.quarantine", nil, 0, 0, 0) >= 0 }

    static func root() -> URL { FileManager.default.temporaryDirectory.appending(path: "preview-test-\(UUID().uuidString)") }

    @Test func writesOneFilePerIdAndRemovesAll() async throws {
        let root = Self.root()
        let files = AttachmentPreviewFiles(root: root)
        let info = AttachmentInfo(id: AttachmentID(hashing: Data([1])), name: "../evil name.png", kind: .image, mimeType: "image/png", size: 1)
        let url = try await files.file(for: AttachmentData(info: info, data: Data([1])))
        #expect(url.deletingLastPathComponent().deletingLastPathComponent().path == root.path)
        #expect(url.lastPathComponent == "evil name.png")
        #expect(try Data(contentsOf: url) == Data([1]))
        #expect(try await files.file(for: AttachmentData(info: info, data: Data([1]))) == url)
        files.removeAll()
        #expect(!FileManager.default.fileExists(atPath: root.path))
    }

    @Test func namesThatAreNoNameBecomeAttachment() async throws {
        let root = Self.root()
        let files = AttachmentPreviewFiles(root: root)
        defer { files.removeAll() }
        for (index, name) in ["", "/", ".hidden", "..", "a/"].enumerated() {
            let info = AttachmentInfo(id: AttachmentID(hashing: Data([UInt8(index)])), name: name, kind: .file, mimeType: "text/plain", size: 1)
            let url = try await files.file(for: AttachmentData(info: info, data: Data([1])))
            #expect(url.deletingLastPathComponent().deletingLastPathComponent().path == root.path)
            #expect(url.lastPathComponent == (name == "a/" ? "a" : "attachment"))
        }
    }

    /// Quitting removes this launch's files; launching removes what an earlier launch (that crashed) left.
    @Test func quitAndLaunchClearTheCache() async throws {
        let base = Self.root()
        let earlier = AttachmentPreviewFiles(root: base.appending(path: "earlier"))
        let current = AttachmentPreviewFiles(root: base.appending(path: "current"))
        let info = AttachmentInfo(id: AttachmentID(hashing: Data([9])), name: "a.png", kind: .image, mimeType: "image/png", size: 1)
        _ = try await earlier.file(for: AttachmentData(info: info, data: Data([1])))
        let url = try await current.file(for: AttachmentData(info: info, data: Data([1])))
        current.removeAll()
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(FileManager.default.fileExists(atPath: earlier.root.path))
        AttachmentPreviewFiles.removeStale(base: base)
        #expect(!FileManager.default.fileExists(atPath: base.path))
    }

    /// #536: a remote host's copy is quarantined, also when This Mac wrote the same bytes first (the cache is shared).
    @Test func aRemoteHostsCopyIsQuarantinedEvenWhenAlreadyCached() async throws {
        let root = Self.root()
        let files = AttachmentPreviewFiles(root: root)
        defer { files.removeAll() }
        let info = AttachmentInfo(id: AttachmentID(hashing: Data([7])), name: "run.command", kind: .file, mimeType: "text/plain", size: 1)
        let data = AttachmentData(info: info, data: Data([1]))
        let local = try await files.file(for: data)
        #expect(!Self.isQuarantined(local))
        let remote = try await files.file(for: data, quarantine: FileQuarantine(origin: URL(string: "wss://studio.example.com")!))
        #expect(remote == local)
        #expect(Self.isQuarantined(remote))
    }

    @Test func aCopyThatCantBeQuarantinedIsRemovedAndThrows() async throws {
        let root = Self.root()
        let files = AttachmentPreviewFiles(root: root)
        defer { files.removeAll() }
        struct Refused: Error {}
        let info = AttachmentInfo(id: AttachmentID(hashing: Data([8])), name: "a.png", kind: .image, mimeType: "image/png", size: 1)
        let refusing = FileQuarantine(origin: URL(string: "wss://studio.example.com")!) { _, _ in throw Refused() }
        await #expect(throws: FileQuarantine.Failure.self) {
            try await files.file(for: AttachmentData(info: info, data: Data([1])), quarantine: refusing)
        }
        let path = root.appending(path: info.id.rawValue).appending(path: "a.png").path
        #expect(!FileManager.default.fileExists(atPath: path))
    }

    /// An unsent photo or paste has only its bytes: Quick Look gets a file of them, one per key.
    @Test func unsentBytesBecomeOneFilePerKey() async throws {
        let root = Self.root()
        let files = AttachmentPreviewFiles(root: root)
        defer { files.removeAll() }
        let first = try await files.file(for: Data([1]), name: "Photo.heic", key: "a")
        let second = try await files.file(for: Data([2]), name: "Photo.heic", key: "b")
        #expect(first != second)
        #expect(first.lastPathComponent == "Photo.heic")
        #expect(first.path.hasPrefix(root.path))
        #expect((try? Data(contentsOf: first)) == Data([1]))
        #expect(try await files.file(for: Data([1]), name: "../.x", key: "c").lastPathComponent == "attachment")
    }

    @Test func theSharedCacheLivesUnderItsBaseInTheTempDirectory() {
        #expect(AttachmentPreviewFiles.shared.root.deletingLastPathComponent() == AttachmentPreviewFiles.base)
        // Per app (Debug and Release run side by side: launching one never clears the other's).
        #expect(AttachmentPreviewFiles.base.deletingLastPathComponent().lastPathComponent == "PercolatorAttachmentPreviews")
        #expect(AttachmentPreviewFiles.base.lastPathComponent == (Bundle.main.bundleIdentifier ?? "Percolator"))
    }
}
