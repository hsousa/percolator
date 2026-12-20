#if os(macOS)
import AppKit
import Foundation
import PercolatorClient
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

/// The Files surface laid out off screen: the tree is a sidebar of 260 pt (half the pane when that is less), the preview
/// fills the rest, and a long line widens the text (scrolled horizontally, not wrapped) up to the `maxLineLength` cut.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1))) struct FilesLayoutTests {
    static let session = SessionID(host: HostID(rawValue: "h"), local: "s")
    static let longLine = String(repeating: "let value = compute(input) ", count: 12)

    final class Source: FilesSource {
        let text: String
        init(text: String) { self.text = text }
        func follow(files session: SessionID) async throws -> AsyncStream<FilesChanged> { AsyncStream { _ in } }
        func unsubscribe(files session: SessionID) async throws {}
        func listFiles(session: SessionID, path: String) async throws -> FileListing {
            FileListing(entries: path.isEmpty ? [FileEntry(name: "Sources", kind: .dir), FileEntry(name: "a.swift", kind: .file, size: 400)] : [])
        }
        func readFile(session: SessionID, path: String) async throws -> FileContent {
            .text(text, truncated: false, size: Int64(text.utf8.count))
        }
        func searchFiles(session: SessionID, query: String) async throws -> FileSearchResult { FileSearchResult(paths: [], truncated: false) }
    }

    private struct Laidout {
        let tree: CGRect
        let preview: CGRect
        let frameCount: Int
        let documentWidth: CGFloat
    }

    private func scrollViews(in view: NSView) -> [NSScrollView] {
        (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap(scrollViews(in:))
    }

    /// Shows `a.swift` holding `text` in a surface `paneWidth` wide and measures the tree, the preview and the preview's
    /// document. `changed`: the diff marks the file, so the header offers Open in Diff.
    private func layOut(_ text: String, paneWidth: CGFloat = 1000, changed: Bool = false) async throws -> Laidout {
        let source = Source(text: text)
        let files = FilesSession(session: Self.session, source: { source })
        files.start()
        let model = FileTreeModel(files: files, state: FilesViewState(selected: "a.swift"))
        await model.start()
        if changed {
            model.apply(diff: DiffSummary(sessionID: Self.session, revision: 1, base: "HEAD", files: [
                DiffFileSummary(path: "a.swift", status: .modified, additions: 1, deletions: 0, hash: "a")
            ], truncated: false))
        }
        defer {
            model.stop()
            Task { await files.stop() }
        }
        let view = FilesSurfaceView(model: model, actions: .init(openInDiff: { _ in }, copyPath: { _ in }, reveal: { _ in }))
        let host = NSHostingView(rootView: view.frame(width: paneWidth, height: 600))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: paneWidth, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        // Settled: both scroll views, the tree and preview loaded, and the long line widened the preview's document past
        // its visible width (every input here holds a line far wider than the preview).
        _ = await waitFor {
            host.layoutSubtreeIfNeeded()
            let views = scrollViews(in: host).sorted { $0.convert($0.bounds, to: host).minX < $1.convert($1.bounds, to: host).minX }
            guard views.count >= 2, model.rows.map(\.path) == ["Sources", "a.swift"], case .content(path: "a.swift", _) = model.preview,
                  let preview = views.last, let document = preview.documentView else { return false }
            return document.frame.width > preview.bounds.width
        }
        #expect(model.rows.map(\.path) == ["Sources", "a.swift"])
        if case .content(path: "a.swift", _) = model.preview {} else { Issue.record("no preview: \(model.preview)") }

        let views = scrollViews(in: host).sorted { $0.convert($0.bounds, to: host).minX < $1.convert($1.bounds, to: host).minX }
        let tree = try #require(views.first)
        let preview = try #require(views.last)
        return Laidout(
            tree: tree.convert(tree.bounds, to: host), preview: preview.convert(preview.bounds, to: host), frameCount: views.count,
            documentWidth: try #require(preview.documentView).frame.width
        )
    }

    @Test func thePreviewFillsTheSpaceRightOfTheTree() async throws {
        let laidout = try await layOut("import Foundation\n\(Self.longLine)\n")
        #expect(laidout.frameCount == 2)
        #expect(laidout.tree.width >= 200 && laidout.tree.width <= 270)
        #expect(laidout.preview.minX >= laidout.tree.maxX)
        #expect(laidout.preview.maxX >= 999)
        #expect(laidout.preview.width >= 1000 - laidout.tree.width - 2)
        #expect(laidout.documentWidth >= CGFloat(Self.longLine.count) * 6)
        #expect(laidout.documentWidth >= laidout.preview.width)
    }

    /// The side region at its minimum (#784): a tree or header wider than the pane spills over the main column.
    @Test(arguments: [220.0, 320.0, 400.0])
    func aNarrowPaneHoldsTheTreeAndThePreview(width: Double) async throws {
        let laidout = try await layOut("\(Self.longLine)\n", paneWidth: width, changed: true)
        #expect(laidout.tree.minX >= -0.5)
        #expect(laidout.tree.width >= 100)
        #expect(laidout.preview.minX >= laidout.tree.maxX)
        #expect(laidout.preview.maxX <= width + 0.5)
        #expect(laidout.preview.width >= 90)
    }

    @Test func aOneMebibyteLineIsDrawnOnlyUpToTheCut() async throws {
        let laidout = try await layOut(String(repeating: "x", count: 1 << 20))
        let cap = CGFloat(FilePreviewLines.maxLineLength)
        // As wide as the cut line (and its "…"), never the whole megabyte.
        #expect(laidout.documentWidth >= cap * 6)
        #expect(laidout.documentWidth <= (cap + 1) * DiffFileView.codeAdvance + 200)
    }
}
#endif
