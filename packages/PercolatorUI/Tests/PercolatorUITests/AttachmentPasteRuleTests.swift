import Foundation
import PercolatorClient
import Testing
import UniformTypeIdentifiers

@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct AttachmentPasteRuleTests {
    @Test(arguments: [
        (["public.png"], "public.png"),
        (["public.heic", "public.jpeg"], "public.heic"),
        // A picture offered with its text (a web page's image): first the image, so it is the content.
        (["public.jpeg", "public.utf8-plain-text"], "public.jpeg"),
        (["public.url", "public.png"], "public.png"),
        (["com.adobe.pdf"], "com.adobe.pdf"),
        (["public.zip-archive"], "public.zip-archive"),
        (["public.mpeg-4"], "public.mpeg-4"),
        // A file copied in Files, even a text file.
        (["public.file-url", "public.plain-text"], "public.plain-text"),
        (["public.plain-text", "public.file-url"], "public.plain-text"),
    ])
    func filesAndImagesAttach(types: [String], expected: String) {
        #expect(AttachmentPasteRule.attachableType(types)?.identifier == expected)
    }

    @Test(arguments: [
        [],
        ["public.utf8-plain-text"],
        // Rich text carrying a picture of itself.
        ["public.rtf", "public.png"],
        ["public.html", "public.utf8-plain-text", "public.png"],
        ["public.url"],
        ["public.url", "public.utf8-plain-text"],
        ["com.example.private-selection"],
    ])
    func textAndLinksArePastedAsText(types: [String]) {
        #expect(AttachmentPasteRule.attachableType(types) == nil)
    }

    @Test func theImageCountsOnlyWhenItIsTheContent() {
        #expect(AttachmentPasteRule.imageIsTheContent(["public.tiff", "public.utf8-plain-text"]))
        #expect(AttachmentPasteRule.imageIsTheContent(["com.example.x", "public.png"]))
        #expect(!AttachmentPasteRule.imageIsTheContent(["public.utf8-plain-text", "public.png"]))
        #expect(!AttachmentPasteRule.imageIsTheContent([]))
    }
}

@MainActor @Suite(.timeLimit(.minutes(1))) struct AttachmentItemProvidersTests {
    static func provider(_ type: UTType, _ data: Data?, name: String? = nil) -> NSItemProvider {
        let provider = NSItemProvider()
        provider.suggestedName = name
        provider.registerDataRepresentation(forTypeIdentifier: type.identifier, visibility: .all) { done in
            done(data, data == nil ? CocoaError(.fileReadUnknown) : nil)
            return nil
        }
        return provider
    }

    static func files() -> ImportedFiles {
        ImportedFiles(root: FileManager.default.temporaryDirectory.appending(path: "imports-\(UUID().uuidString)"))
    }

    @Test func imagesBecomeBytesAndOtherFilesCopies() async throws {
        let files = Self.files()
        defer { try? FileManager.default.removeItem(at: files.root) }
        let loaded = await AttachmentItemProviders.load(
            [Self.provider(.png, Data([1])), Self.provider(.pdf, Data([2]), name: "report"), Self.provider(.png, Data([3]))], into: files)
        #expect(loaded.failed == 0)
        guard loaded.sources.count == 3 else {
            Issue.record("\(loaded.sources)")
            return
        }
        #expect(loaded.sources[0] == .data(Data([1]), name: "Pasted Image.png", mimeType: "image/png"))
        #expect(loaded.sources[2] == .data(Data([3]), name: "Pasted Image.png", mimeType: "image/png"))
        guard case .file(let url) = loaded.sources[1] else {
            Issue.record("\(loaded.sources[1])")
            return
        }
        #expect(url.path.hasPrefix(files.root.path))
        #expect(url.lastPathComponent == "report.pdf")
        #expect((try? Data(contentsOf: url)) == Data([2]))
    }

    @Test func anUnreadableProviderIsCountedAndTextSkipped() async {
        let files = Self.files()
        let loaded = await AttachmentItemProviders.load(
            [Self.provider(.png, nil), Self.provider(.pdf, nil), Self.provider(.plainText, Data([1]))], into: files)
        #expect(loaded.sources.isEmpty)
        #expect(loaded.failed == 2)
    }

    /// iOS drop (#909): a drop is taken only when it carries an attachable item; text stays with the field.
    @Test func aDropTakesOnlyItsAttachableItemsInOrder() {
        let png = Self.provider(.png, Data([1])), text = Self.provider(.plainText, Data([2])), pdf = Self.provider(.pdf, Data([3]))
        #expect(AttachmentItemProviders.attachable([png, text, pdf]) == [png, pdf])
        #expect(AttachmentItemProviders.attachable([text]).isEmpty)
        #expect(AttachmentItemProviders.attachable([]).isEmpty)
    }

    @Test func droppedImagesAreNamedAsDropped() async {
        let files = Self.files()
        defer { try? FileManager.default.removeItem(at: files.root) }
        let loaded = await AttachmentItemProviders.load([Self.provider(.png, Data([1]))], into: files, as: .dropped)
        #expect(loaded.sources == [.data(Data([1]), name: "Dropped Image.png", mimeType: "image/png")])
    }

    @Test func photosAreNamedByTypeAndNumbered() {
        #expect(AttachmentItemProviders.photo(Data([1]), type: .heic, index: 0)
            == .data(Data([1]), name: "Photo.heic", mimeType: "image/heic"))
        #expect(AttachmentItemProviders.photo(Data([1]), type: .jpeg, index: 1)
            == .data(Data([1]), name: "Photo 2.jpeg", mimeType: "image/jpeg"))
        #expect(AttachmentItemProviders.photo(Data([1]), type: nil, index: 0)
            == .data(Data([1]), name: "Photo.jpeg", mimeType: "image/jpeg"))
    }

    @Test func failuresHaveANotice() {
        #expect(AttachmentItemProviders.failureNotice(0) == nil)
        #expect(AttachmentItemProviders.failureNotice(1) == "An attachment couldn't be read")
        #expect(AttachmentItemProviders.failureNotice(3) == "3 attachments couldn't be read")
    }
}

@Suite(.timeLimit(.minutes(1))) struct ImportedFilesTests {
    static func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "imported-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func copiesOutliveTheirOriginalsAndKeepTheirNames() async throws {
        let folder = try Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let original = folder.appending(path: "notes.txt")
        try Data([1]).write(to: original)
        let files = ImportedFiles(root: folder.appending(path: "root"))
        let staged = await files.stage([original, original])
        #expect(staged.failed == 0)
        #expect(Set(staged.copies).count == 2)
        try FileManager.default.removeItem(at: original)
        #expect(staged.copies.map(\.lastPathComponent) == ["notes.txt", "notes.txt"])
        #expect(staged.copies.allSatisfy { (try? Data(contentsOf: $0)) == Data([1]) })
        #expect(staged.copies.allSatisfy { $0.path.hasPrefix(files.root.path) })
    }

    @Test func foldersAndMissingFilesFail() async throws {
        let folder = try Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let good = folder.appending(path: "a")
        try Data([1]).write(to: good)
        let files = ImportedFiles(root: folder.appending(path: "root"))
        let staged = await files.stage([folder.appending(path: "missing"), folder, good])
        #expect(staged.failed == 2)
        #expect(staged.copies.map(\.lastPathComponent) == ["a"])
    }

    @Test func aFailedCopyLeavesNoDirectory() async throws {
        let folder = try Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let locked = folder.appending(path: "locked")
        try Data([1]).write(to: locked)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
        let files = ImportedFiles(root: folder.appending(path: "root"))
        #expect(await files.stage([locked]).failed == 1)
        #expect((try? FileManager.default.contentsOfDirectory(atPath: files.root.path)) == [])
    }

    @Test func aLaunchRemovesEarlierLaunchesCopies() throws {
        let folder = try Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let base = folder.appending(path: "base")
        try FileManager.default.createDirectory(at: base.appending(path: "earlier"), withIntermediateDirectories: true)
        ImportedFiles.removeStale(base: base)
        #expect(!FileManager.default.fileExists(atPath: base.path))
    }
}

@Suite(.timeLimit(.minutes(1))) struct ComposerAttachSourceTests {
    @Test func theCameraIsOfferedOnlyWhereThereIsOne() {
        #expect(ComposerAttachSource.offered(hasCamera: true) == [.photos, .camera, .files])
        #expect(ComposerAttachSource.offered(hasCamera: false) == [.photos, .files])
        #expect(ComposerAttachSource.allCases.map(\.id)
            == ["composer-add-photos", "composer-add-camera", "composer-add-files"])
    }

    @Test func eachSourceHasItsTitleAndSymbol() {
        #expect(ComposerAttachSource.allCases.map { String(localized: $0.title) } == ["Photos", "Camera", "Files"])
        #expect(ComposerAttachSource.allCases.map(\.symbol) == ["photo.on.rectangle", "camera", "folder"])
    }
}
