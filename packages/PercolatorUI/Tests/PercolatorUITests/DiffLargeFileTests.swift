#if os(macOS)
import AppKit
import PercolatorClient
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

/// What a card with many lines builds (#1653): only the blocks of lines near the visible part, at the whole file's size.
@Suite(.timeLimit(.minutes(1))) struct DiffLineBlocksTests {
    @Test func blocksCoverEveryRowOnce() {
        for count in [0, 1, 16, 17, 100] {
            let rows = (0 ..< DiffLineBlocks.count(rows: count)).flatMap { Array(DiffLineBlocks.rows(of: $0, count: count)) }
            #expect(rows == Array(0 ..< count))
        }
    }

    @Test func onlyBlocksNearTheVisiblePartAreBuilt() {
        // 10 pt lines: a block is 160 pt, the margin 240.
        func near(_ minY: CGFloat, _ height: CGFloat = 800) -> Range<Int> {
            DiffLineBlocks.near(CGRect(x: 0, y: minY, width: 500, height: height), rows: 1_000, lineHeight: 10)
        }
        #expect(near(0) == 0 ..< 7)
        #expect(near(1_600) == 8 ..< 17)
        // The end: 1 000 rows are 63 blocks.
        #expect(near(9_900) == 60 ..< 63)
    }

    @Test func aFileFarFromTheVisiblePartBuildsNothing() {
        for minY: CGFloat in [-5_000, 50_000] {
            #expect(DiffLineBlocks.near(CGRect(x: 0, y: minY, width: 500, height: 800), rows: 100, lineHeight: 10).isEmpty)
        }
    }

    @Test func withoutAScrollViewEveryBlockIsBuilt() {
        #expect(DiffLineBlocks.near(nil, rows: 100, lineHeight: 10) == 0 ..< 7)
    }

    @Test func theEstimateCountsChangedLinesAndAHunksContext() {
        func rows(_ status: DiffFileStatus, _ additions: Int, _ deletions: Int, binary: Bool = false) -> Int? {
            DiffPresentation.estimatedRows(DiffFileSummary(
                path: "a", status: status, additions: additions, deletions: deletions, isBinary: binary, hash: "h"))
        }
        #expect(rows(.untracked, 40, 0) == 41)
        #expect(rows(.modified, 3, 2) == 12)
        #expect(rows(.renamed, 0, 0) == nil)
        #expect(rows(.modified, 0, 0, binary: true) == nil)
    }

    private static func rows(_ texts: [String]) -> [DiffPresentation.Row] {
        DiffPresentation.rows(for: DiffFile(sessionID: SessionID(host: HostID(rawValue: "h"), local: "s"), path: "a", hash: "h", isBinary: false, tooLarge: false, hunks: [
            DiffHunk(header: "@@", oldStart: 1, oldCount: texts.count, newStart: 1, newCount: texts.count, lines: texts.enumerated().map {
                DiffHunkLine(kind: .context, oldNumber: $0.offset + 1, newNumber: $0.offset + 1, text: $0.element)
            }),
        ]))
    }

    /// The size the code takes when it measures itself.
    @MainActor private static func drawn(_ rows: [DiffPresentation.Row]) -> CGSize {
        NSHostingView(rootView: Text(DiffFileView.code(rows, styled: nil)).font(.callout.monospaced())
            .lineHeight(.exact(points: DiffFileView.lineHeight)).fixedSize()).fittingSize
    }

    /// The column has a fixed width: a line drawn wider would lose its end, out of the sideways scroll's reach.
    @MainActor @Test(arguments: [
        "let a = 1", "\t\tx", String(repeating: "a", count: 35) + "\tx", String(repeating: "ab\t", count: 30) + "x", String(repeating: "🎉", count: 40),
        String(repeating: "日本語", count: 20), "é — “quoted” … नमस्ते สวัสดี", "", String(repeating: "x", count: 400),
    ])
    func theCodeColumnIsAsWideAsItsLongestLine(text: String) {
        let rows = Self.rows(["short", text])
        let width = DiffFileView.codeWidth(rows)
        let drawn = Self.drawn(rows).width
        #expect(width >= drawn - 0.5, "\(width) cuts \(drawn)")
        #expect(width <= drawn + 8, "\(width) for \(drawn)")
    }

    /// Every row is one line: a break inside a row's text (a form feed, a CRLF file's `\r`) would push the rows below it
    /// down, over the next block's.
    @MainActor @Test(arguments: ["a\u{0C}b", "a\rb", "a\r", "a\u{2028}b", "a\u{2029}b", "a\u{0B}b", "a\u{85}b", String(repeating: "ab\t", count: 30)])
    func aBreakInsideARowsTextStaysOnItsLine(text: String) {
        let rows = Self.rows([text, "next"])
        #expect(Self.drawn(rows).height == CGFloat(rows.count) * DiffFileView.lineHeight)
        let code = String(DiffFileView.code(rows, styled: nil).characters).components(separatedBy: "\n")
        #expect(code.count == rows.count)
    }

    @Test func tabsKeepTheirStopsAndTheLinesColours() throws {
        var column = 0
        #expect(DiffFileView.oneLine("\ta\tb", column: &column) == "    a   b")
        #expect(column == 9)
        let rows = Self.rows(["a\tb"])
        var styled = AttributedString("a\tb")
        let last = try #require(styled.range(of: "b"))
        styled[last].foregroundColor = .red
        let code = DiffFileView.code(rows, styled: [rows[1].id: styled])
        let red = code.runs.filter { $0.foregroundColor == .red }.map { String(code[$0.range].characters) }
        #expect(red == ["b"])
        #expect(String(code.characters) == "@@\na   b")
    }
}

@MainActor
@Suite(.serialized, .timeLimit(.minutes(1))) struct DiffLargeFileTests {
    final class Connection: DiffConnection, @unchecked Sendable {
        let sizes: [Int]
        let files: [DiffFileSummary]
        init(_ sizes: [Int]) {
            self.sizes = sizes
            files = sizes.enumerated().map { index, size in
                DiffFileSummary(path: String(format: "File%03d.swift", index), status: .modified, additions: size / 2, deletions: size / 2, hash: "h\(index)")
            }
        }
        func follow(diff: SessionID, scope: DiffScope) async throws -> (summary: DiffSummary, events: AsyncStream<DiffSummary>) {
            (DiffSummary(sessionID: diff, revision: 1, base: "HEAD", files: files, truncated: false), AsyncStream { _ in })
        }
        func diffFile(session: SessionID, path: String, target: DiffTarget) async throws -> DiffFile {
            let index = files.firstIndex { $0.path == path } ?? 0
            return DiffScrollBenchmark.file(session: session, path: path, hash: files[index].hash, changed: sizes[index])
        }
        func diffBlob(session: SessionID, path: String, side: DiffBlobSide, sizeOnly: Bool, target: DiffTarget) async throws -> DiffBlob {
            throw ProtocolError(code: .notFound, message: "No such side")
        }
        func unsubscribe(diff: SessionID, scope: DiffScope) async throws {}
        func diffCommit(session: SessionID, sha: String) async throws -> DiffSummary {
            throw ProtocolError(code: .notFound, message: "No commit")
        }
    }

    private func start(_ sizes: [Int]) -> DiffSession {
        let connection = Connection(sizes)
        let session = DiffSession(session: DiffScrollBenchmark.session, source: { connection })
        session.start()
        return session
    }

    private func show(_ view: some View, width: CGFloat = 700, height: CGFloat = 500) -> (NSHostingView<AnyView>, TestWindow) {
        let host = NSHostingView(rootView: AnyView(view.frame(width: width, height: height)))
        let window = TestWindow(width: width, height: height)
        window.contentView = host
        window.show()
        return (host, window)
    }

    private func scrollViews(in view: NSView) -> [NSScrollView] {
        ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap(scrollViews(in:))
    }

    private func scroll(_ view: NSScrollView, to y: CGFloat) {
        view.contentView.scroll(to: NSPoint(x: 0, y: y))
        view.reflectScrolledClipView(view.contentView)
    }

    @Test func aLongFileBuildsOnlyTheLinesNearTheScreenAndFollowsTheScroll() async throws {
        let session = start([380])
        defer { Task { await session.stop() } }
        let probe = DiffBlockProbe()
        let (host, window) = show(DiffSurfaceView(source: session).environment(\.diffBlockProbe, probe))
        defer { window.close() }
        #expect(await waitFor { host.layoutSubtreeIfNeeded(); return !probe.shown.isEmpty })
        let file = try #require(session.files["File000.swift"])
        let rows = DiffPresentation.rows(for: file).count
        #expect(probe.shown.lowerBound == 0)
        #expect(probe.shown.count < 8, "\(probe.shown) of \(DiffLineBlocks.count(rows: rows))")
        // The card is as tall as all its lines from the start, and as wide sideways as its longest.
        let sideways = try #require(scrollViews(in: host).first { ($0.documentView?.frame.width ?? 0) > $0.bounds.width + 1 })
        let height = CGFloat(rows) * DiffFileView.lineHeight
        #expect(abs((sideways.documentView?.frame.height ?? 0) - height) < 1)

        let cards = try #require(scrollViews(in: host).first { $0.bounds.height >= 400 && $0 !== sideways })
        scroll(cards, to: height - 500)
        #expect(await waitFor {
            host.layoutSubtreeIfNeeded()
            return probe.shown.upperBound == DiffLineBlocks.count(rows: rows) && probe.shown.lowerBound > 0
        }, "\(probe.shown)")
        #expect(probe.shown.count < 10)
    }

    /// Cards a spinner high would all be on screen at once: opening the tab then loaded and built a dozen large files.
    @Test func openingADiffOfLargeFilesLoadsOnlyTheFirst() async {
        let session = start(Array(repeating: 300, count: 40))
        defer { Task { await session.stop() } }
        let (host, window) = show(DiffSurfaceView(source: session))
        defer { window.close() }
        #expect(await waitFor { host.layoutSubtreeIfNeeded(); return !session.files.isEmpty })
        #expect(await staysFalse(for: .milliseconds(200)) { host.layoutSubtreeIfNeeded(); return session.files.count > 3 })
    }

    /// A block coming or going must not touch the cards' layout: the lazy stack would estimate every card anew from the
    /// few on screen (a list three times too tall, its scroll bar jumping).
    @Test func scrollingThroughLongFilesKeepsTheListsHeight() async throws {
        let sizes = DiffHangBenchmark.sizes
        let session = start(sizes)
        defer { Task { await session.stop() } }
        let (host, window) = show(DiffSurfaceView(source: session))
        defer { window.close() }
        #expect(await waitFor { host.layoutSubtreeIfNeeded(); return !session.files.isEmpty })
        let cards = try #require(scrollViews(in: host).max { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) })
        for y: CGFloat in stride(from: 0, through: 24_000, by: 150) {
            scroll(cards, to: y)
            host.layoutSubtreeIfNeeded()
            await runMainLoop(for: 0.004)
        }
        let rows = sizes.reduce(0) { total, size in
            total + DiffPresentation.rows(for: DiffScrollBenchmark.file(session: DiffScrollBenchmark.session, path: "a", hash: "h", changed: size)).count
        }
        let real = CGFloat(rows) * DiffFileView.lineHeight
        let height = cards.documentView?.frame.height ?? 0
        #expect(height < real * 1.7, "\(height) for about \(real)")
    }
}
#endif
