import Foundation
import PercolatorProtocol
import Testing
@testable import Percolator_Dev

@MainActor @Suite(.timeLimit(.minutes(1))) struct AttachmentPreviewFilesTests {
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

    @Test func theSharedCacheLivesUnderItsBaseInTheTempDirectory() {
        #expect(AttachmentPreviewFiles.shared.root.deletingLastPathComponent() == AttachmentPreviewFiles.base)
        // Per app (Debug and Release run side by side: launching one never clears the other's).
        #expect(AttachmentPreviewFiles.base.deletingLastPathComponent().lastPathComponent == "PercolatorAttachmentPreviews")
        #expect(AttachmentPreviewFiles.base.lastPathComponent == Bundle.main.bundleIdentifier)
    }
}
