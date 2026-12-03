#if os(macOS)
import AppKit
import Foundation
import PDFKit
import PercolatorClient
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

/// The preview tab's body hosted off screen (#476): each kind draws its renderer, a PDF keeps its page across reloads.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1))) struct FilePreviewSurfaceTests {
    static let session = SessionID(host: HostID(rawValue: "h"), local: "s")

    /// Answers every read with `content`; follows forever.
    final class Source: FilePreviewSource, @unchecked Sendable {
        private let lock = NSLock()
        private var _content: FileContent
        init(_ content: FileContent) { _content = content }
        var content: FileContent {
            get { lock.withLock { _content } }
            set { lock.withLock { _content = newValue } }
        }
        func follow(file path: String, in session: SessionID) async throws -> AsyncStream<FileChange> { AsyncStream { _ in } }
        func unwatch(file path: String, in session: SessionID) async throws {}
        func readFile(session: SessionID, path: String) async throws -> FileContent { content }
        func readFileRange(session: SessionID, path: String, offset: Int, length: Int) async throws -> FileChunk {
            throw ClientError.connectionClosed
        }
    }

    /// A PDF of `pages` letter pages.
    static func pdf(pages: Int) -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let consumer = CGDataConsumer(data: data as CFMutableData), let context = CGContext(consumer: consumer, mediaBox: &box, nil) else {
            return Data()
        }
        for _ in 0 ..< pages {
            context.beginPDFPage(nil)
            context.endPDFPage()
        }
        context.closePDF()
        return data as Data
    }

    static func png() -> Data {
        let image = NSImage(size: NSSize(width: 40, height: 20), flipped: false) { rect in
            NSColor.systemRed.setFill()
            rect.fill()
            return true
        }
        guard let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff) else { return Data() }
        return bitmap.representation(using: .png, properties: [:]) ?? Data()
    }

    private func views<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
        ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { views(type, in: $0) }
    }

    /// Hosts the surface for `path` showing `content` until `condition` holds over the hosting view.
    private func host(
        _ path: String, _ content: FileContent, onThisMac: Bool = true, until condition: @escaping (NSView, FilePreviewSession) -> Bool
    ) async -> (NSView, FilePreviewSession, NSWindow) {
        let source = Source(content)
        let preview = FilePreviewSession(key: FilePreviewKey(session: Self.session, path: path), source: { source })
        preview.start()
        let surface = FilePreviewSurface(
            preview: preview, onThisMac: onThisMac,
            actions: .init(copyPath: {}, openInDefaultApp: onThisMac ? {} : nil, save: onThisMac ? nil : {}, revealInFiles: {})
        )
        let hosting = NSHostingView(rootView: surface.frame(width: 700, height: 500))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 500), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        while !condition(hosting, preview), !Task.isCancelled {
            hosting.layoutSubtreeIfNeeded()
            await runMainLoop(for: 0.02)
        }
        return (hosting, preview, window)
    }

    @Test func markdownRendersInAScrollView() async {
        let (hosting, preview, window) = await host("a.md", .text("# Title\n\nBody", truncated: true, size: 13)) { view, preview in
            preview.content != nil && !self.views(NSScrollView.self, in: view).isEmpty
        }
        #expect(preview.revision == 1)
        _ = hosting
        window.close()
        await preview.stop()
    }

    @Test func codeRendersAsLines() async {
        let (_, preview, window) = await host("a.swift", .text("let a = 1\n", truncated: false, size: 10)) { view, preview in
            preview.content != nil && !self.views(NSScrollView.self, in: view).isEmpty
        }
        window.close()
        await preview.stop()
    }

    @Test func aPDFShowsInPDFKit() async {
        let data = Self.pdf(pages: 3)
        let (hosting, preview, window) = await host("cv.pdf", .image(data, type: "application/pdf", size: Int64(data.count))) { view, _ in
            self.views(PDFView.self, in: view).first?.document != nil
        }
        #expect(views(PDFView.self, in: hosting).first?.document?.pageCount == 3)
        window.close()
        await preview.stop()
    }

    @Test func anImageIsDrawnAndAPlaceholderIsShownForBinaries() async {
        let png = Self.png()
        let (_, image, imageWindow) = await host("shot.png", .image(png, type: "image/png", size: Int64(png.count)), onThisMac: false) { _, preview in
            preview.content != nil
        }
        await runMainLoop(for: 0.2)
        imageWindow.close()
        await image.stop()
        let (_, binary, binaryWindow) = await host("a.zip", .binary(size: 4)) { _, preview in preview.content != nil }
        binaryWindow.close()
        await binary.stop()
    }

    @Test func aDeletedFileShowsItsBanner() async {
        let source = Source(.text("one", truncated: false, size: 3))
        let (changes, feed) = AsyncStream.makeStream(of: FileChange.self)
        final class Once: FilePreviewSource, @unchecked Sendable {
            let base: Source
            let changes: AsyncStream<FileChange>
            init(_ base: Source, _ changes: AsyncStream<FileChange>) { self.base = base; self.changes = changes }
            func follow(file path: String, in session: SessionID) async throws -> AsyncStream<FileChange> { changes }
            func unwatch(file path: String, in session: SessionID) async throws {}
            func readFile(session: SessionID, path: String) async throws -> FileContent { try await base.readFile(session: session, path: path) }
            func readFileRange(session: SessionID, path: String, offset: Int, length: Int) async throws -> FileChunk { throw ClientError.connectionClosed }
        }
        let once = Once(source, changes)
        let preview = FilePreviewSession(key: FilePreviewKey(session: Self.session, path: "a.txt"), source: { once })
        preview.start()
        let hosting = NSHostingView(rootView: FilePreviewSurface(
            preview: preview, onThisMac: true, actions: .init(copyPath: {}, openInDefaultApp: {}, save: nil, revealInFiles: nil)
        ).frame(width: 500, height: 400))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        while preview.content == nil, !Task.isCancelled { await runMainLoop(for: 0.02) }
        feed.yield(.deleted)
        while !preview.isDeleted, !Task.isCancelled { await runMainLoop(for: 0.02) }
        hosting.layoutSubtreeIfNeeded()
        await runMainLoop(for: 0.1)
        #expect(preview.isDeleted)
        feed.finish()
        window.close()
        await preview.stop()
    }

    /// A diff listing `files`; records each `load`.
    final class Diff: DiffSource {
        var summary: DiffSummary?
        let phase = DiffPhase.live
        let files: [String: DiffFile] = [:]
        let failure: String? = nil
        var loads: [String] = []
        var blobs: [String] = []

        init(_ files: [DiffFileSummary]) {
            summary = DiffSummary(sessionID: FilePreviewSurfaceTests.session, revision: 1, base: "HEAD", files: files, truncated: false)
        }

        func load(_ path: String) async { loads.append(path) }
        func blob(_ path: String, side: DiffBlobSide, sizeOnly: Bool) async throws -> DiffBlob? {
            blobs.append(path)
            return nil
        }
    }

    /// Changes (#1158) draws the file's diff card, which loads its hunks; File, or a file the diff doesn't list, loads none.
    @Test(arguments: [
        (FilePreviewPresentation.Mode.changes, "a.swift", ["a.swift"]),
        (.file, "a.swift", []),
        (.changes, "other.swift", []),
    ])
    func changesLoadTheFilesHunks(mode: FilePreviewPresentation.Mode, path: String, loads: [String]) async {
        let diff = Diff([DiffFileSummary(path: "a.swift", status: .modified, additions: 1, deletions: 0, hash: "h1")])
        let source = Source(.text("let a = 1\n", truncated: false, size: 10))
        let preview = FilePreviewSession(key: FilePreviewKey(session: Self.session, path: path), source: { source })
        preview.start()
        let hosting = NSHostingView(rootView: FilePreviewSurface(
            preview: preview, onThisMac: true, actions: .init(copyPath: {}, openInDefaultApp: nil, save: nil, revealInFiles: nil),
            diff: diff, mode: .constant(mode)
        ).frame(width: 600, height: 400))
        let window = TestWindow(width: 600, height: 400)
        window.contentView = hosting
        window.show()
        defer { window.close() }
        #expect(await waitFor { hosting.layoutSubtreeIfNeeded(); return preview.content != nil })
        if loads.isEmpty {
            #expect(await staysFalse(for: .milliseconds(200)) { hosting.layoutSubtreeIfNeeded(); return !diff.loads.isEmpty })
        } else {
            #expect(await waitFor { hosting.layoutSubtreeIfNeeded(); return diff.loads == loads })
        }
        await preview.stop()
    }

    /// Changes of a file the daemon sent no hunks for (#1158): a non-image binary asks only its sizes, a too large file
    /// asks nothing; neither loads hunks.
    @Test(arguments: [
        (DiffFileSummary(path: "data.bin", status: .modified, additions: 0, deletions: 0, isBinary: true, hash: "h1"), ["data.bin"]),
        (DiffFileSummary(path: "huge.txt", status: .modified, additions: 9, deletions: 9, tooLarge: true, hash: "h2"), []),
    ])
    func changesWithoutHunksSayWhy(file: DiffFileSummary, blobs: [String]) async {
        let diff = Diff([file])
        let source = Source(.binary(size: 4))
        let preview = FilePreviewSession(key: FilePreviewKey(session: Self.session, path: file.path), source: { source })
        preview.start()
        let hosting = NSHostingView(rootView: FilePreviewSurface(
            preview: preview, onThisMac: true, actions: .init(copyPath: {}, openInDefaultApp: nil, save: nil, revealInFiles: nil),
            diff: diff, mode: .constant(.changes)
        ).frame(width: 600, height: 400))
        let window = TestWindow(width: 600, height: 400)
        window.contentView = hosting
        window.show()
        defer { window.close() }
        if blobs.isEmpty {
            #expect(await staysFalse(for: .milliseconds(200)) { hosting.layoutSubtreeIfNeeded(); return !diff.blobs.isEmpty })
        } else {
            #expect(await waitFor { hosting.layoutSubtreeIfNeeded(); return Set(diff.blobs) == Set(blobs) })
        }
        #expect(diff.loads.isEmpty)
        await preview.stop()
    }

    /// The mode a host holds, as `PreviewTab`'s `@State` would. Read and written on the main thread only (the hosted view's).
    final class ModeBox: @unchecked Sendable {
        var mode: FilePreviewPresentation.Mode
        init(_ mode: FilePreviewPresentation.Mode) { self.mode = mode }
        var binding: Binding<FilePreviewPresentation.Mode> { Binding(get: { self.mode }, set: { self.mode = $0 }) }
    }

    /// File -> Changes -> File keeps the file's view (#1158): a PDF stays the same view, on its page.
    @Test func switchingToChangesAndBackKeepsTheFilesView() async {
        let data = Self.pdf(pages: 3)
        let diff = Diff([DiffFileSummary(path: "cv.pdf", status: .modified, additions: 0, deletions: 0, isBinary: true, hash: "h1")])
        let source = Source(.image(data, type: "application/pdf", size: Int64(data.count)))
        let preview = FilePreviewSession(key: FilePreviewKey(session: Self.session, path: "cv.pdf"), source: { source })
        preview.start()
        func surface(_ mode: FilePreviewPresentation.Mode) -> AnyView {
            AnyView(FilePreviewSurface(
                preview: preview, onThisMac: true, actions: .init(copyPath: {}, openInDefaultApp: nil, save: nil, revealInFiles: nil),
                diff: diff, mode: .constant(mode)
            ).frame(width: 600, height: 400))
        }
        let hosting = NSHostingView(rootView: surface(.file))
        let window = TestWindow(width: 600, height: 400)
        window.contentView = hosting
        window.show()
        defer { window.close() }
        #expect(await waitFor { hosting.layoutSubtreeIfNeeded(); return self.views(PDFView.self, in: hosting).first?.document != nil })
        let shown = views(PDFView.self, in: hosting).first
        hosting.rootView = surface(.changes)
        hosting.layoutSubtreeIfNeeded()
        await runMainLoop(for: 0.05)
        hosting.rootView = surface(.file)
        hosting.layoutSubtreeIfNeeded()
        await runMainLoop(for: 0.05)
        #expect(views(PDFView.self, in: hosting).first === shown)
        await preview.stop()
    }

    /// A file that stops changing goes back to File for good (#1158): changing again later doesn't jump to its diff.
    @Test func aFileThatStopsChangingReturnsToFile() async {
        let summary = DiffFileSummary(path: "a.swift", status: .modified, additions: 1, deletions: 0, hash: "h1")
        let diff = Diff([summary])
        let box = ModeBox(.changes)
        let source = Source(.text("let a = 1\n", truncated: false, size: 10))
        let preview = FilePreviewSession(key: FilePreviewKey(session: Self.session, path: "a.swift"), source: { source })
        preview.start()
        func surface() -> AnyView {
            AnyView(FilePreviewSurface(
                preview: preview, onThisMac: true, actions: .init(copyPath: {}, openInDefaultApp: nil, save: nil, revealInFiles: nil),
                diff: diff, mode: box.binding
            ).frame(width: 600, height: 400))
        }
        let hosting = NSHostingView(rootView: surface())
        let window = TestWindow(width: 600, height: 400)
        window.contentView = hosting
        window.show()
        defer { window.close() }
        #expect(await waitFor { hosting.layoutSubtreeIfNeeded(); return diff.loads == ["a.swift"] })
        diff.summary?.files = []
        hosting.rootView = surface()
        #expect(await waitFor { hosting.layoutSubtreeIfNeeded(); return box.mode == .file })
        await preview.stop()
    }

    /// #1175: a held file without write permission draws its notice with Save a Copy (the host passes the action), and
    /// the sheet draws the workspace's folders once listed. Clicks: `PreviewTabUITests` (no AX tree hosted).
    @Test func aReadOnlyFilesNoticeAndTheSaveCopySheetDraw() async {
        let key = FilePreviewKey(session: Self.session, path: "a.txt")
        let source = Source(.text("locked\n", truncated: false, size: 7))
        let preview = FilePreviewSession(key: key, source: { source })
        let editorSource = FakeEditorSource(text: "locked\n", editable: false, reason: .noWritePermission)
        let session = EditorSession(key: key, source: { editorSource })
        let editor = EditorDocument(session: session, language: nil)
        preview.start()
        session.start()
        let model = SaveCopyModel(
            sourcePath: "a.txt", list: { _ in FileListing(entries: [FileEntry(name: "docs", kind: .dir)]) }, save: { _, _ in }
        )
        let hosting = NSHostingView(rootView: VStack {
            FilePreviewSurface(
                preview: preview, onThisMac: true,
                actions: .init(copyPath: {}, openInDefaultApp: nil, save: nil, revealInFiles: nil, saveCopy: {}), editor: editor
            )
            .frame(width: 600, height: 300)
            SaveCopySheet(model: model, saved: { _ in }, cancel: {})
        })
        let window = TestWindow(width: 600, height: 800)
        window.contentView = hosting
        window.showKey()
        #expect(await waitFor { session.canSaveCopy })
        #expect(await waitFor { hosting.layoutSubtreeIfNeeded(); return model.folders == ["docs"] })
        editor.close()
        await session.stop()
        await preview.stop()
        window.close()
    }

    /// A tab shown again with the window's focus (another session, then back, #1222) puts the caret in its editor; one
    /// without it leaves focus alone.
    @Test(arguments: [true, false]) func theEditorTakesFocusOnlyWhenTheTabHoldsIt(wantsFocus: Bool) async {
        let key = FilePreviewKey(session: Self.session, path: "a.swift")
        let source = Source(.text("let a = 1\n", truncated: false, size: 10))
        let preview = FilePreviewSession(key: key, source: { source })
        let editorSource = FakeEditorSource(text: "let a = 1\n")
        let session = EditorSession(key: key, source: { editorSource })
        let editor = EditorDocument(session: session, language: "swift")
        preview.start()
        session.start()
        let hosting = NSHostingView(rootView: FilePreviewSurface(
            preview: preview, onThisMac: true, actions: .init(copyPath: {}, openInDefaultApp: nil, save: nil, revealInFiles: nil),
            editor: editor, wantsFocus: wantsFocus
        ).frame(width: 600, height: 400))
        let window = TestWindow(width: 600, height: 400)
        window.contentView = hosting
        window.showKey()
        #expect(await waitFor { hosting.layoutSubtreeIfNeeded(); return self.views(EditorNSTextView.self, in: hosting).first?.string == "let a = 1\n" })
        if wantsFocus {
            #expect(await waitFor { window.firstResponder is EditorNSTextView })
        } else {
            #expect(await staysFalse(for: .milliseconds(200)) { window.firstResponder is EditorNSTextView })
        }
        editor.close()
        await session.stop()
        await preview.stop()
        window.close()
    }

    /// A tab shown again (another session, then back, #1222): its editor opens at the kept place, the restored line at
    /// the top, in the real SwiftUI surface (sized after the view is made).
    @Test(arguments: [false, true]) func theEditorOpensAtTheKeptPlace(loadedFirst: Bool) async {
        let text = (1 ... 400).map { "line \($0)" }.joined(separator: "\n")
        let top = (text as NSString).range(of: "line 250\n").location
        let key = FilePreviewKey(session: Self.session, path: "a.swift")
        let source = Source(.text(text, truncated: false, size: Int64(text.utf8.count)))
        let preview = FilePreviewSession(key: key, source: { source })
        let editorSource = FakeEditorSource(text: text)
        let session = EditorSession(key: key, source: { editorSource })
        preview.start()
        if loadedFirst {
            session.start()
            #expect(await waitFor { session.phase == .open })
        }
        let editor = EditorDocument(session: session, language: "swift")
        editor.restore(EditorViewPlace(selection: EditorSelection(location: top + 2), topLocation: top))
        if !loadedFirst { session.start() }
        let hosting = NSHostingView(rootView: FilePreviewSurface(
            preview: preview, onThisMac: true, actions: .init(copyPath: {}, openInDefaultApp: nil, save: nil, revealInFiles: nil),
            editor: editor
        ).frame(width: 600, height: 400))
        let window = TestWindow(width: 600, height: 400)
        window.contentView = hosting
        window.showKey()
        #expect(await waitFor { hosting.layoutSubtreeIfNeeded(); return self.views(EditorNSTextView.self, in: hosting).first?.string == text })
        for _ in 0 ..< 10 {
            hosting.layoutSubtreeIfNeeded()
            hosting.display()
            await runMainLoop(for: 0.02)
        }
        #expect(editor.place.topLocation == top, "line 250 at the top: \(editor.place.topLocation)")
        // What the view laid out to draw starts at or above the line at the top: no blank lines over it.
        let textView = views(EditorNSTextView.self, in: hosting).first
        let viewport = textView?.textLayoutManager?.textViewportLayoutController.viewportRange
        let content = textView?.textLayoutManager?.textContentManager
        let drawnFrom = viewport.flatMap { range in content.map { $0.offset(from: $0.documentRange.location, to: range.location) } }
        #expect(drawnFrom.map { $0 <= top } == true, "drawn from \(String(describing: drawnFrom)), top \(top)")
        // And the line at the clip's top really is line 250 (the place itself holds the restored top until the person acts).
        var shownTop: Int?
        if let textView, let layout = textView.textLayoutManager, let content, let clip = textView.enclosingScrollView?.contentView {
            let y = clip.bounds.minY - textView.textContainerOrigin.y + 1
            shownTop = layout.textLayoutFragment(for: CGPoint(x: 0, y: y)).map {
                content.offset(from: content.documentRange.location, to: $0.rangeInElement.location)
            }
        }
        #expect(shownTop == top, "shown from \(String(describing: shownTop))")
        editor.close()
        await session.stop()
        await preview.stop()
        window.close()
    }

    @Test func aReloadedPDFKeepsItsPageClampedToTheNewOne() {
        let view = PDFView(frame: NSRect(x: 0, y: 0, width: 400, height: 500))
        let coordinator = PDFPreviewCoordinator()
        coordinator.show(Self.pdf(pages: 5), in: view)
        if let page = view.document?.page(at: 3) { view.go(to: page) }
        let six = Self.pdf(pages: 6)
        coordinator.show(six, in: view)
        #expect(view.currentPage.flatMap { view.document?.index(for: $0) } == 3)
        // The same bytes again replace nothing.
        let shown = view.document
        coordinator.show(six, in: view)
        #expect(view.document === shown)
        coordinator.show(Self.pdf(pages: 2), in: view)
        #expect(view.currentPage.flatMap { view.document?.index(for: $0) } == 1)
        coordinator.show(Data("not a pdf".utf8), in: view)
        #expect(view.document == nil)
    }
}
#endif
