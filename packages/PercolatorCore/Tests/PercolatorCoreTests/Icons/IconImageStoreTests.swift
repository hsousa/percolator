import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// `IconImageStore`: `project.iconImage` reads and `project.importIcon` writes (#133).
@Suite(.timeLimit(.minutes(1))) struct IconImageStoreTests {
    static let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3])
    static let jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3])
    static let heic = Data([0, 0, 0, 0x18]) + Data("ftypheic".utf8) + Data([0, 0])
    static let pdf = Data("%PDF-1.4 x".utf8)
    static let svg = Data("<?xml version=\"1.0\"?><svg xmlns=\"http://www.w3.org/2000/svg\"/>".utf8)

    private func expect(_ code: ProtocolError.Code, sourceLocation: SourceLocation = #_sourceLocation, _ body: () throws -> some Any) {
        do {
            _ = try body()
            Issue.record("expected \(code)", sourceLocation: sourceLocation)
        } catch let error as ProtocolError {
            #expect(error.code == code, sourceLocation: sourceLocation)
        } catch {
            Issue.record("unexpected \(error)", sourceLocation: sourceLocation)
        }
    }

    // MARK: read

    @Test func readsAPNGWithItsTokenAndType() throws {
        let f = try IconFixture()
        defer { f.remove() }
        try Self.png.write(to: f.root.appending(path: "logo.png"))
        let image = try IconImageStore().read(root: f.root, resolved: .image(path: "logo.png", token: "stale"))
        #expect(image.data == Self.png)
        #expect(image.type == "png")
        #expect(image.token.hasPrefix("logo.png:"))
        #expect(image.token.hasSuffix(":\(Self.png.count)"))
    }

    @Test func aJPGReadsAsJPEG() throws {
        let f = try IconFixture()
        defer { f.remove() }
        try Self.jpeg.write(to: f.root.appending(path: "a.jpg"))
        #expect(try IconImageStore().read(root: f.root, resolved: .image(path: "a.jpg", token: "")).type == "jpeg")
    }

    @Test func readRefusesASymlinkEscape() throws {
        let f = try IconFixture()
        defer { f.remove() }
        let outside = try IconFixture()
        defer { outside.remove() }
        try Self.png.write(to: outside.root.appending(path: "secret.png"))
        try FileManager.default.createSymbolicLink(
            at: f.root.appending(path: "link.png"), withDestinationURL: outside.root.appending(path: "secret.png"))
        expect(.notFound) { try IconImageStore().read(root: f.root, resolved: .image(path: "link.png", token: "")) }
    }

    @Test func readRefusesOversizedNonRegularMissingAndSymbols() throws {
        let f = try IconFixture()
        defer { f.remove() }
        try Data(repeating: 0x41, count: ConfigLoader.maxIconImageBytes + 1).write(to: f.root.appending(path: "big.png"))
        try FileManager.default.createDirectory(at: f.root.appending(path: "dir.png"), withIntermediateDirectories: true)
        expect(.notFound) { try IconImageStore().read(root: f.root, resolved: .image(path: "big.png", token: "")) }
        expect(.notFound) { try IconImageStore().read(root: f.root, resolved: .image(path: "dir.png", token: "")) }
        expect(.notFound) { try IconImageStore().read(root: f.root, resolved: .image(path: "missing.png", token: "")) }
        expect(.notFound) { try IconImageStore().read(root: f.root, resolved: .symbol("star")) }
    }

    // MARK: import

    @Test(arguments: [("png", png), ("PNG", png), ("jpg", jpeg), ("jpeg", jpeg), ("heic", heic), ("pdf", pdf), ("svg", svg)])
    func importAcceptsEachType(ext: String, data: Data) throws {
        let f = try IconFixture()
        defer { f.remove() }
        let path = try IconImageStore().importImage(root: f.root, data: data, ext: ext)
        #expect(path == ".percolator/icon.\(ext.lowercased())")
        #expect(try Data(contentsOf: f.root.appending(path: path)) == data)
    }

    @Test func importRefusesMismatchedMagicAndUnknownTypes() throws {
        let f = try IconFixture()
        defer { f.remove() }
        expect(.invalidRequest) { try IconImageStore().importImage(root: f.root, data: Self.jpeg, ext: "png") }
        expect(.invalidRequest) { try IconImageStore().importImage(root: f.root, data: Self.png, ext: "gif") }
        expect(.invalidRequest) { try IconImageStore().importImage(root: f.root, data: Data("hello".utf8), ext: "svg") }
        expect(.invalidRequest) {
            try IconImageStore().importImage(root: f.root, data: Data([0, 0, 0, 0x18]) + Data("ftypmp42".utf8), ext: "heic")
        }
        #expect(!FileManager.default.fileExists(atPath: f.root.appending(path: ".percolator").path))
    }

    @Test func importRefusesMoreThanOneMiB() throws {
        let f = try IconFixture()
        defer { f.remove() }
        let limit = ConfigLoader.maxIconImageBytes
        let over = Self.png + Data(repeating: 0, count: limit - Self.png.count + 1)
        expect(.invalidRequest) { try IconImageStore().importImage(root: f.root, data: over, ext: "png") }
        let exact = Self.png + Data(repeating: 0, count: limit - Self.png.count)
        #expect(try IconImageStore().importImage(root: f.root, data: exact, ext: "png") == ".percolator/icon.png")
    }

    @Test func importReplacesAnOtherIconAndKeepsOtherFiles() throws {
        let f = try IconFixture()
        defer { f.remove() }
        _ = try IconImageStore().importImage(root: f.root, data: Self.png, ext: "png")
        try f.write(".percolator/notes.txt", text: "keep")
        _ = try IconImageStore().importImage(root: f.root, data: Self.jpeg, ext: "jpg")
        let manager = FileManager.default
        #expect(!manager.fileExists(atPath: f.root.appending(path: ".percolator/icon.png").path))
        #expect(manager.fileExists(atPath: f.root.appending(path: ".percolator/icon.jpg").path))
        #expect(manager.fileExists(atPath: f.root.appending(path: ".percolator/notes.txt").path))
    }

    /// The old icon that can't be removed (here a locked folder named like one) is logged: the new icon is written,
    /// so the import still succeeds.
    @Test func aFailedCleanupAfterTheWriteStillSucceeds() throws {
        let f = try IconFixture()
        defer { f.remove() }
        let locked = f.root.appending(path: ".percolator/icon.jpg", directoryHint: .isDirectory)
        try f.write(".percolator/icon.jpg/inner.txt", text: "x")
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }
        #expect(try IconImageStore().importImage(root: f.root, data: Self.png, ext: "png") == ".percolator/icon.png")
        #expect(try Data(contentsOf: f.root.appending(path: ".percolator/icon.png")) == Self.png)
        #expect(FileManager.default.fileExists(atPath: locked.path))
    }

    /// Names in `keeping` (git-tracked, or the Shared layer's) are never removed nor overwritten.
    @Test func importKeepsProtectedNamesAndWritesTheLocalName() throws {
        let f = try IconFixture()
        defer { f.remove() }
        _ = try IconImageStore().importImage(root: f.root, data: Self.png, ext: "png")
        let path = try IconImageStore().importImage(root: f.root, data: Self.jpeg, ext: "jpg", keeping: ["icon.png"])
        #expect(path == ".percolator/icon.local.jpg")
        #expect(try Data(contentsOf: f.root.appending(path: ".percolator/icon.png")) == Self.png)
        // Back to a plain import once nothing is protected: the local one is an older icon and goes.
        #expect(try IconImageStore().importImage(root: f.root, data: Self.svg, ext: "svg") == ".percolator/icon.svg")
        #expect(!FileManager.default.fileExists(atPath: f.root.appending(path: ".percolator/icon.local.jpg").path))
        #expect(!FileManager.default.fileExists(atPath: f.root.appending(path: ".percolator/icon.png").path))
    }

    @Test func importRefusesASymlinkedDirectoryAndTarget() throws {
        let f = try IconFixture()
        defer { f.remove() }
        let outside = try IconFixture()
        defer { outside.remove() }
        let manager = FileManager.default
        try manager.createSymbolicLink(at: f.root.appending(path: ".percolator"), withDestinationURL: outside.root)
        expect(.invalidRequest) { try IconImageStore().importImage(root: f.root, data: Self.png, ext: "png") }
        #expect(try manager.contentsOfDirectory(atPath: outside.root.path).isEmpty)
        try manager.removeItem(at: f.root.appending(path: ".percolator"))

        try manager.createDirectory(at: f.root.appending(path: ".percolator"), withIntermediateDirectories: true)
        try Self.png.write(to: outside.root.appending(path: "x.png"))
        try manager.createSymbolicLink(
            at: f.root.appending(path: ".percolator/icon.png"), withDestinationURL: outside.root.appending(path: "x.png"))
        expect(.invalidRequest) { try IconImageStore().importImage(root: f.root, data: Self.png + Data([9]), ext: "png") }
        #expect(try Data(contentsOf: outside.root.appending(path: "x.png")) == Self.png)
    }
}
