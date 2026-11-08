#if os(macOS)
import AppKit
import Foundation
import PercolatorClient
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

/// The diff surface laid out off screen: the file list stays a sidebar and the selected file's diff fills the rest.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1))) struct DiffLayoutTests {
    static let session = SessionID(host: HostID(rawValue: "h"), local: "s")
    static let longLine = String(repeating: "\"setup\": { \"key\": \"value\" }, ", count: 12)

    final class Source: DiffSource, @unchecked Sendable {
        let file: DiffFile
        init(file: DiffFile) { self.file = file }
        func follow(diff: SessionID) async throws -> (summary: DiffSummary, events: AsyncStream<DiffSummary>) {
            let summary = DiffSummary(
                sessionID: diff, revision: 1, base: "HEAD",
                files: [DiffFileSummary(path: file.path, status: .modified, additions: 2, deletions: 1, hash: file.hash)], truncated: false
            )
            return (summary, AsyncStream { _ in })
        }
        func diffFile(session: SessionID, path: String) async throws -> DiffFile { file }
        func unsubscribe(diff: SessionID) async throws {}
    }

    static let file = DiffFile(
        sessionID: session, path: "package.json", hash: "h1", isBinary: false, tooLarge: false,
        hunks: [DiffHunk(header: "@@ -1,2 +1,3 @@", oldStart: 1, oldCount: 2, newStart: 1, newCount: 3, lines: [
            DiffHunkLine(kind: .context, oldNumber: 1, newNumber: 1, text: "{"),
            DiffHunkLine(kind: .removed, oldNumber: 2, newNumber: nil, text: "  \"setup\": {}"),
            DiffHunkLine(kind: .added, oldNumber: nil, newNumber: 2, text: "  \"setup\": {"),
            DiffHunkLine(kind: .added, oldNumber: nil, newNumber: 3, text: longLine),
        ])]
    )

    private func scrollViews(in view: NSView) -> [NSScrollView] {
        (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap(scrollViews(in:))
    }

    @Test func theSelectedFileFillsTheSpaceRightOfTheList() async throws {
        let source = Source(file: Self.file)
        let session = DiffSession(session: Self.session, source: { source })
        session.start()
        defer { Task { await session.stop() } }
        let host = NSHostingView(rootView: DiffSurfaceView(session: session).frame(width: 1000, height: 600))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        for _ in 0 ..< 100 where session.files[Self.file.path] == nil {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
        }
        for _ in 0 ..< 10 { host.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(20)) }
        #expect(session.files[Self.file.path] != nil)

        let frames = scrollViews(in: host).map { $0.convert($0.bounds, to: host) }.sorted { $0.minX < $1.minX }
        if let path = ProcessInfo.processInfo.environment["PERCOLATOR_SNAPSHOT"], let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        }
        let list = try #require(frames.first)
        let detail = try #require(frames.last)
        #expect(frames.count == 2)
        #expect(list.width >= 200 && list.width <= 320)
        // The diff takes everything right of the list (and its divider), top to bottom.
        #expect(detail.minX >= list.maxX)
        #expect(detail.maxX >= 999)
        #expect(detail.width >= 1000 - list.width - 2)
        #expect(detail.height >= 599)
        // The rows are as wide as the longest line (scrolled horizontally, not wrapped), so its background spans it.
        let document = try #require(scrollViews(in: host).max { $0.convert($0.bounds, to: host).minX < $1.convert($1.bounds, to: host).minX }?.documentView)
        #expect(document.frame.width >= CGFloat(Self.longLine.count) * 6)
        #expect(document.frame.width >= detail.width)
    }

    // MARK: Selection (#226)

    @Test func aSelectionAmongTheChangedFilesIsKeptElseTheFirst() {
        #expect(DiffSurfaceView.keptSelection("b", among: ["a", "b"]) == "b")
        #expect(DiffSurfaceView.keptSelection("gone", among: ["a", "b"]) == "a")
        #expect(DiffSurfaceView.keptSelection(nil, among: ["a", "b"]) == "a")
        #expect(DiffSurfaceView.keptSelection("a", among: []) == nil)
    }

    final class TwoFiles: DiffSource, @unchecked Sendable {
        func follow(diff: SessionID) async throws -> (summary: DiffSummary, events: AsyncStream<DiffSummary>) {
            let files = ["a.txt", "b.txt"].map { DiffFileSummary(path: $0, status: .modified, additions: 1, deletions: 0, hash: $0) }
            return (DiffSummary(sessionID: diff, revision: 1, base: "HEAD", files: files, truncated: false), AsyncStream { _ in })
        }
        func diffFile(session: SessionID, path: String) async throws -> DiffFile {
            DiffFile(sessionID: session, path: path, hash: path, isBinary: false, tooLarge: false, hunks: [])
        }
        func unsubscribe(diff: SessionID) async throws {}
    }

    /// Lays the surface out until its summary arrived and the selection rule ran.
    private func render(_ view: DiffSurfaceView, session: DiffSession) async throws {
        let host = NSHostingView(rootView: view.frame(width: 800, height: 400))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        for _ in 0 ..< 100 where session.summary == nil {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
        }
        for _ in 0 ..< 10 { host.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(20)) }
        #expect(session.summary != nil)
    }

    @Test func aPreselectedChangedFileSurvivesTheFirstLayout() async throws {
        let source = TwoFiles()
        let session = DiffSession(session: Self.session, source: { source })
        session.start()
        defer { Task { await session.stop() } }
        var selected: String? = "b.txt"
        let binding = Binding(get: { selected }, set: { selected = $0 })
        try await render(DiffSurfaceView(session: session, selection: binding), session: session)
        #expect(selected == "b.txt")
        #expect(session.files["b.txt"] != nil)
        #expect(session.files["a.txt"] == nil)
    }

    @Test func aSelectionNotAmongTheChangedFilesFallsBackToTheFirst() async throws {
        let source = TwoFiles()
        let session = DiffSession(session: Self.session, source: { source })
        session.start()
        defer { Task { await session.stop() } }
        var selected: String? = "elsewhere.txt"
        let binding = Binding(get: { selected }, set: { selected = $0 })
        try await render(DiffSurfaceView(session: session, selection: binding), session: session)
        #expect(selected == "a.txt")
    }

    @Test func withoutABindingTheSurfaceSelectsTheFirstFileItself() async throws {
        let source = TwoFiles()
        let session = DiffSession(session: Self.session, source: { source })
        session.start()
        defer { Task { await session.stop() } }
        try await render(DiffSurfaceView(session: session), session: session)
        #expect(session.files["a.txt"] != nil)
        #expect(session.files["b.txt"] == nil)
    }
}
#endif
