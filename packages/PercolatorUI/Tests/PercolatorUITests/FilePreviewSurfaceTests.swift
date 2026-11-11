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
