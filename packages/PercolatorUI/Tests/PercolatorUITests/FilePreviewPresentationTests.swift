import CoreGraphics
import Foundation
import Testing
import PercolatorClient
import PercolatorProtocol
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct FilePreviewPresentationTests {
    typealias P = FilePreviewPresentation

    static let pdf = Data("%PDF-1.7\n".utf8)
    static let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    static let jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0])
    static let gif = Data("GIF89a".utf8)
    static let webp = Data("RIFF\u{0}\u{0}\u{0}\u{0}WEBPVP8 ".utf8)
    static let heic = Data("\u{0}\u{0}\u{0}\u{18}ftypheic".utf8)

    static func bytes(_ data: Data, _ type: String) -> FilePreviewSession.Content { .bytes(data, type: type, size: Int64(data.count)) }
    static func text(_ text: String, truncated: Bool = false) -> FilePreviewSession.Content {
        .text(text, truncated: truncated, size: Int64(text.utf8.count))
    }

    /// Extension × magic: bytes decide over the extension; text goes by extension.
    @Test(arguments: [
        ("spec.md", text("# Hi"), P.Kind.markdown),
        ("README.MARKDOWN", text("# Hi"), .markdown),
        ("notes.mdx", text("x"), .markdown),
        ("main.swift", text("let a = 1"), .text),
        ("Makefile", text("all:"), .text),
        ("spec.md.txt", text("# Hi"), .text),
        ("cv.pdf", bytes(pdf, "application/pdf"), .pdf),
        ("shot.png", bytes(png, "image/png"), .image),
        ("photo.jpg", bytes(jpeg, "image/jpeg"), .image),
        ("anim.gif", bytes(gif, "image/gif"), .image),
        ("pic.webp", bytes(webp, "image/webp"), .image),
        ("pic.heic", bytes(heic, "image/heic"), .image),
        // A PDF named .png renders as a PDF; a PNG named .pdf as an image.
        ("misnamed.png", bytes(pdf, "image/png"), .pdf),
        ("misnamed.pdf", bytes(png, "application/pdf"), .image),
        // No signature (SVG is text): the daemon's type decides.
        ("icon.svg", bytes(Data("<svg/>".utf8), "image/svg+xml"), .image),
        ("odd.bin", bytes(Data([1, 2, 3]), "application/octet-stream"), .other),
        ("odd.pdf", bytes(Data([1, 2, 3]), "application/pdf"), .pdf),
        ("blob.md", .binary(size: 3), .other),
        ("huge.png", .tooLarge(size: 1 << 30), .other),
        ("clip.mp4", .media(MediaFile(type: "video/mp4", size: 9, version: "v")), .media),
    ] as [(String, FilePreviewSession.Content, P.Kind)])
    func kindDetection(path: String, content: FilePreviewSession.Content, expected: P.Kind) {
        #expect(P.kind(path: path, content: content) == expected)
    }

    /// #1170: a held buffer is text; Markdown keeps its rendered view (source edited behind the toggle).
    @Test func anEditedFileIsMarkdownOrText() {
        #expect(P.editedKind(path: "docs/README.md") == .markdown)
        #expect(P.editedKind(path: "Sources/a.swift") == .text)
        #expect(P.editedKind(path: "Makefile") == .text)
        #expect(P.toolbar(path: "a.md", kind: P.editedKind(path: "a.md"), onThisMac: true).sourceToggle)
        #expect(P.opensEditor(path: "notes.txt"))
        #expect(!P.opensEditor(path: "shot.PNG"))
        #expect(!P.opensEditor(path: "doc.pdf"))
        #expect(!P.opensEditor(path: "clip.MP4"))
        #expect(!P.opensEditor(path: "song.mp3"))
        #expect(P.opensEditor(path: "index.ts"))
    }

    @Test func bodyFollowsTheKind() {
        #expect(P.body(path: "a.md", content: Self.text("# A", truncated: true), failure: nil) == .markdown("# A", truncated: true))
        #expect(P.body(path: "a.swift", content: Self.text("x"), failure: nil) == .text("x", truncated: false))
        #expect(P.body(path: "a.pdf", content: Self.bytes(Self.pdf, "application/pdf"), failure: nil) == .pdf(Self.pdf))
        #expect(P.body(path: "a.png", content: Self.bytes(Self.png, "image/png"), failure: nil) == .image(Self.png, size: 8))
        #expect(P.body(path: "a.png", content: nil, failure: nil) == .loading)
    }

    /// Placeholder reasons: binary, over 64 MiB (an image the daemon answered `binary` past the chunk limit too), not
    /// found, refused, other failures.
    @Test func placeholderReasons() {
        func reason(_ path: String, _ content: FilePreviewSession.Content?, _ failure: ProtocolError? = nil) -> P.Placeholder.Reason? {
            if case .placeholder(let placeholder) = P.body(path: path, content: content, failure: failure) { return placeholder.reason }
            return nil
        }
        #expect(reason("a.zip", .binary(size: 10)) == .binary)
        #expect(reason("a.png", .binary(size: 10)) == .binary)
        #expect(reason("a.png", .binary(size: Int64(FileChunk.maxFileBytes) + 1)) == .tooLarge)
        #expect(reason("a.zip", .binary(size: Int64(FileChunk.maxFileBytes) + 1)) == .binary)
        #expect(reason("a.pdf", .tooLarge(size: 1 << 30)) == .tooLarge)
        #expect(reason("a.bin", Self.bytes(Data([1]), "application/octet-stream")) == .binary)
        #expect(reason("a.md", nil, ProtocolError(code: .notFound, message: "x")) == .notFound)
        #expect(reason("a.md", Self.text("old"), ProtocolError(code: .outsideWorkspace, message: "x")) == .refused)
        #expect(reason("a.md", nil, ProtocolError(code: .permissionDenied, message: "x")) == .refused)
        #expect(reason("a.md", nil, ProtocolError(code: .internalError, message: "timed out")) == .failed)
    }

    /// #1572: media plays whatever its size; an unplayable one says so.
    @Test func mediaPlaysOrSaysItCant() {
        let video = MediaFile(type: "video/mp4", size: 1 << 40, version: "v")
        #expect(P.body(path: "a.mp4", content: .media(video), failure: nil) == .media(video))
        #expect(P.unplayable(video).id == "preview-placeholder-unplayable")
        #expect(P.unplayable(video).retry)
        #expect(P.unplayable(video).symbol == "video.slash")
        #expect(P.unplayable(MediaFile(type: "audio/ogg", size: 1, version: "v")).symbol == "waveform.slash")
        #expect(P.symbol(forPath: "a.MOV") == "film")
        #expect(P.symbol(forPath: "a.flac") == "waveform")
    }

    @Test func aReloadedFileKeepsItsTimeWhileItHasIt() {
        #expect(P.keptTime(3, duration: 10) == 3)
        #expect(P.keptTime(10, duration: 10) == 0)
        #expect(P.keptTime(12, duration: 10) == 0)
        #expect(P.keptTime(.nan, duration: 10) == 0)
        #expect(P.keptTime(3, duration: .nan) == 0)
        #expect(P.keptTime(-1, duration: 10) == 0)
    }

    @Test func retryIsOfferedOnlyWhereReadingAgainCanHelp() {
        #expect(P.placeholder(for: ProtocolError(code: .notFound, message: "")).retry)
        #expect(!P.placeholder(for: ProtocolError(code: .outsideWorkspace, message: "")).retry)
        #expect(P.placeholder(for: ProtocolError(code: .permissionDenied, message: "")).retry)
        #expect(P.placeholder(for: ProtocolError(code: .internalError, message: "timed out")).description == "timed out")
        #expect(!P.binary(size: 1).retry)
        #expect(P.tooLarge(size: 1).id == "preview-placeholder-too-large")
    }

    @Test func openInDefaultAppIsForThisMacAndSaveForRemote() {
        let local = P.toolbar(path: "docs/spec.md", kind: .markdown, onThisMac: true)
        #expect(local.openInDefaultApp)
        #expect(!local.save)
        let remote = P.toolbar(path: "docs/spec.md", kind: .markdown, onThisMac: false)
        #expect(!remote.openInDefaultApp)
        #expect(remote.save)
    }

    /// #479: a host that shares files (iOS) offers Share instead of Save…, never for a preview that failed or is gone.
    @Test func aHostThatSharesOffersShareInsteadOfSave() {
        let shared = P.toolbar(path: "docs/spec.md", kind: .markdown, onThisMac: false, sharesFiles: true)
        #expect(shared.share)
        #expect(!shared.save)
        #expect(!shared.openInDefaultApp)
        #expect(!P.toolbar(path: "docs/spec.md", kind: nil, onThisMac: false, unavailable: true, sharesFiles: true).share)
        #expect(!P.toolbar(path: "docs/spec.md", kind: .markdown, onThisMac: false).share)
        #expect(!P.toolbar(path: "docs/spec.md", kind: .markdown, onThisMac: true).share)
    }

    /// #522: a preview that failed (refused, not found, unreadable) or whose file is gone offers no Open in Default App.
    @Test func anUnavailablePreviewOffersNoOpenInDefaultApp() {
        #expect(!P.toolbar(path: "docs/spec.md", kind: nil, onThisMac: true, unavailable: true).openInDefaultApp)
        #expect(P.toolbar(path: "docs/spec.md", kind: nil, onThisMac: true, unavailable: false).openInDefaultApp)
    }

    @Test func sourceToggleIsForMarkdownAndRevealForWorkspaceFiles() {
        #expect(P.toolbar(path: "a.md", kind: .markdown, onThisMac: true).sourceToggle)
        #expect(!P.toolbar(path: "a.md", kind: nil, onThisMac: true).sourceToggle)
        #expect(!P.toolbar(path: "a.swift", kind: .text, onThisMac: true).sourceToggle)
        #expect(P.toolbar(path: "docs/a.md", kind: .markdown, onThisMac: true).revealInFiles)
        #expect(!P.toolbar(path: "/tmp/a.md", kind: .markdown, onThisMac: true).revealInFiles)
        #expect(!P.toolbar(path: "~/Downloads/a.md", kind: .markdown, onThisMac: true).revealInFiles)
        #expect(P.toolbar(path: "~draft.md", kind: .markdown, onThisMac: true).revealInFiles)
        #expect(P.absolutePath(stored: "~draft.md", workspaceRoot: "/p") == "/p/~draft.md")
        #expect(P.toolbar(path: "/tmp/out/cv.pdf", kind: .pdf, onThisMac: true).name == "cv.pdf")
    }

    @Test func absolutePathJoinsWorkspaceFilesToTheRoot() {
        #expect(P.absolutePath(stored: "docs/a b.md", workspaceRoot: "/Users/me/p") == "/Users/me/p/docs/a b.md")
        #expect(P.absolutePath(stored: "/tmp/cv.pdf", workspaceRoot: "/Users/me/p") == "/tmp/cv.pdf")
        #expect(P.absolutePath(stored: "/tmp/cv.pdf", workspaceRoot: nil) == "/tmp/cv.pdf")
        #expect(P.absolutePath(stored: "a.md", workspaceRoot: nil) == nil)
    }

    @Test func aReloadKeepsTheScrollPositionClampedToTheNewContent() {
        #expect(P.keptOffset(300, contentHeight: 2000, viewportHeight: 500) == 300)
        #expect(P.keptOffset(1800, contentHeight: 1000, viewportHeight: 500) == 500)
        #expect(P.keptOffset(300, contentHeight: 200, viewportHeight: 500) == 0)
        #expect(P.keptOffset(-20, contentHeight: 2000, viewportHeight: 500) == 0)
        #expect(P.keptPage(4, pageCount: 10) == 4)
        #expect(P.keptPage(9, pageCount: 3) == 2)
        #expect(P.keptPage(nil, pageCount: 3) == 0)
        #expect(P.keptPage(2, pageCount: 0) == 0)
    }

    @Test func anImageFitsItsAreaWithoutGrowingPastItsPixels() {
        #expect(P.fittedRect(imageSize: CGSize(width: 400, height: 200), area: CGSize(width: 220, height: 220), inset: 10) == CGRect(x: 10, y: 60, width: 200, height: 100))
        #expect(P.fittedRect(imageSize: CGSize(width: 50, height: 50), area: CGSize(width: 500, height: 300), inset: 10) == CGRect(x: 225, y: 125, width: 50, height: 50))
        #expect(P.fittedRect(imageSize: .zero, area: CGSize(width: 500, height: 300), inset: 10) == .zero)
        #expect(P.fittedRect(imageSize: CGSize(width: 50, height: 50), area: CGSize(width: 10, height: 10), inset: 10) == .zero)
    }

    @Test func tabSymbolsByExtension() {
        #expect(P.symbol(forPath: "a.md") == "doc.richtext")
        #expect(P.symbol(forPath: "/tmp/cv.PDF") == "doc.text.image")
        #expect(P.symbol(forPath: "shot.png") == "photo")
        #expect(P.symbol(forPath: "main.swift") == "chevron.left.forwardslash.chevron.right")
        #expect(P.symbol(forPath: "notes.txt") == "doc.text")
        #expect(P.symbol(forPath: ".env") == "doc.text")
    }

    @Test func notLiveTextOnlyWhileNotFollowing() {
        #expect(P.notLiveText(.live) == nil)
        #expect(P.notLiveText(.loading) == nil)
        #expect(P.notLiveText(.reconnecting) != nil)
        #expect(P.notLiveText(.notLive("Too many files followed at once"))?.contains("Too many files followed at once") == true)
    }

    // MARK: File | Changes (#1158)

    static let session = SessionID(host: HostID(rawValue: "h"), local: "s")

    static func diff(_ files: DiffFileSummary...) -> DiffSummary {
        DiffSummary(sessionID: session, revision: 1, base: "HEAD", files: files, truncated: false)
    }

    static func changed(_ path: String, binary: Bool = false, tooLarge: Bool = false) -> DiffFileSummary {
        DiffFileSummary(path: path, status: .modified, additions: 1, deletions: 1, isBinary: binary, tooLarge: tooLarge, hash: "h")
    }

    /// Only a workspace file the session's diff lists can switch to its changes.
    @Test func changesAreOfferedOnlyForAWorkspaceFileTheDiffLists() {
        let summary = Self.diff(Self.changed("Sources/a.swift"), Self.changed("b.png", binary: true))
        #expect(P.changes(path: "Sources/a.swift", summary: summary) == Self.changed("Sources/a.swift"))
        #expect(P.changes(path: "b.png", summary: summary)?.isBinary == true)
        #expect(P.changes(path: "Sources/other.swift", summary: summary) == nil)
        #expect(P.changes(path: "Sources/a.swift", summary: nil) == nil)
        #expect(P.changes(path: "Sources/a.swift", summary: Self.diff()) == nil)
        // Absolute and home paths are outside the workspace: never in its diff, even under the same relative name.
        #expect(P.changes(path: "/Sources/a.swift", summary: Self.diff(Self.changed("/Sources/a.swift"))) == nil)
        #expect(P.changes(path: "~/Sources/a.swift", summary: Self.diff(Self.changed("~/Sources/a.swift"))) == nil)
    }

    /// Changes shows only while the file has changes; a file that stops changing shows itself.
    @Test func changesFallBackToTheFileOnceItHasNone() {
        let file = Self.changed("a.swift")
        #expect(P.shownMode(.changes, changes: file) == .changes)
        #expect(P.shownMode(.changes, changes: nil) == .file)
        #expect(P.shownMode(.file, changes: file) == .file)
        #expect(P.shownMode(.file, changes: nil) == .file)
    }

    /// The Changes body: hunks (or an image's before/after) unless the daemon sent none for the file.
    @Test func theChangesBodyFollowsTheDiffCardRules() {
        #expect(P.changesBody(Self.changed("a.swift")) == .card)
        #expect(P.changesBody(Self.changed("a.png", binary: true)) == .card)
        #expect(P.changesBody(Self.changed("a.zip", binary: true)) == .binarySize)
        #expect(P.changesBody(Self.changed("a.swift", tooLarge: true)) == .tooLarge)
        // Too large wins over binary, as on the Diff tab.
        #expect(P.changesBody(Self.changed("a.png", binary: true, tooLarge: true)) == .tooLarge)
    }
}
