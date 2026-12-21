#if os(macOS)
import AppKit
import Foundation
import PercolatorClient
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

/// The Diff tab laid out off screen (#1152): cards in one vertical scroll, a long line scrolling sideways inside its card
/// beside a pinned gutter, the navigator by width, hunks loaded as cards near the screen, scroll targets.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1))) struct DiffLayoutTests {
    static let session = SessionID(host: HostID(rawValue: "h"), local: "s")
    nonisolated static let longLine = String(repeating: "\"setup\": { \"key\": \"value\" }, ", count: 12)

    /// A connection serving `summaries` (path, status) with a small hunk per file; `longLine` in `package.json`.
    final class Connection: DiffConnection, @unchecked Sendable {
        let files: [DiffFileSummary]
        init(_ files: [DiffFileSummary]) { self.files = files }
        func follow(diff: SessionID, scope: DiffScope) async throws -> (summary: DiffSummary, events: AsyncStream<DiffSummary>) {
            (DiffSummary(sessionID: diff, revision: 1, base: "HEAD", files: files, truncated: false), AsyncStream { _ in })
        }
        func diffFile(session: SessionID, path: String, target: DiffTarget) async throws -> DiffFile {
            let hash = files.first { $0.path == path }?.hash ?? ""
            let text = path == "package.json" ? DiffLayoutTests.longLine : "line"
            return DiffFile(sessionID: session, path: path, hash: hash, isBinary: false, tooLarge: false, hunks: [
                DiffHunk(header: "@@ -1,2 +1,3 @@", oldStart: 1, oldCount: 2, newStart: 1, newCount: 3, lines: [
                    DiffHunkLine(kind: .context, oldNumber: 1, newNumber: 1, text: "{"),
                    DiffHunkLine(kind: .removed, oldNumber: 2, newNumber: nil, text: "  \"setup\": {}"),
                    DiffHunkLine(kind: .added, oldNumber: nil, newNumber: 2, text: "  \"setup\": {"),
                    DiffHunkLine(kind: .added, oldNumber: nil, newNumber: 3, text: text),
                ]),
            ])
        }
        func diffBlob(session: SessionID, path: String, side: DiffBlobSide, sizeOnly: Bool, target: DiffTarget) async throws -> DiffBlob {
            throw ProtocolError(code: .notFound, message: "No such side")
        }
        func unsubscribe(diff: SessionID, scope: DiffScope) async throws {}
        func diffCommit(session: SessionID, sha: String) async throws -> DiffSummary {
            throw ProtocolError(code: .notFound, message: "No commit")
        }
    }

    static func summary(_ path: String, status: DiffFileStatus = .modified) -> DiffFileSummary {
        DiffFileSummary(path: path, status: status, additions: 2, deletions: 1, hash: "h-\(path)")
    }

    private func scrollViews(in view: NSView) -> [NSScrollView] {
        (view as? NSScrollView).map { [$0] + $0.subviews.flatMap(scrollViews(in:)) } ?? view.subviews.flatMap(scrollViews(in:))
    }

    /// Lays `view` out in a `width` x `height` window until `settled`.
    private func render(
        _ view: some View, width: CGFloat, height: CGFloat, key: Bool = false, until settled: @MainActor (NSView) -> Bool
    ) async -> (NSHostingView<AnyView>, TestWindow) {
        let host = NSHostingView(rootView: AnyView(view.frame(width: width, height: height)))
        let window = TestWindow(width: width, height: height)
        window.contentView = host
        // Ordered in (off screen): SwiftUI applies a change made from outside the view only to a shown window.
        if key { window.showKey() } else { window.show() }
        #expect(await waitFor { host.layoutSubtreeIfNeeded(); return settled(host) })
        // A look at what was laid out, when asked (`PERCOLATOR_SNAPSHOT=<png>`, one test filtered).
        if let path = ProcessInfo.processInfo.environment["PERCOLATOR_SNAPSHOT"], let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        }
        return (host, window)
    }

    private func start(_ files: [DiffFileSummary]) -> DiffSession {
        let connection = Connection(files)
        let session = DiffSession(session: Self.session, source: { connection })
        session.start()
        return session
    }

    @Observable @MainActor final class FocusRequests { var count = 0 }

    private struct Requested<Content: View>: View {
        let requests: FocusRequests
        let content: Content
        var body: some View { content.environment(\.surfaceFocusRequest, requests.count) }
    }

    /// #1502: a host's focus request gives the cards the keyboard; showing the tab alone doesn't.
    @Test func aFocusRequestFocusesTheCards() async {
        let session = start([Self.summary("a.txt")])
        defer { Task { await session.stop() } }
        let requests = FocusRequests()
        var gained = 0
        let view = Requested(requests: requests, content: DiffSurfaceView(source: session, onFocusGained: { gained += 1 }))
        let (_, window) = await render(view, width: 700, height: 500, key: true) { _ in session.files["a.txt"] != nil }
        defer { window.close() }
        window.makeFirstResponder(nil)
        gained = 0
        requests.count += 1
        #expect(await waitFor { gained > 0 })
    }

    @Test func aLongLineScrollsSidewaysInsideItsCard() async throws {
        let session = start([Self.summary("package.json")])
        defer { Task { await session.stop() } }
        let (host, window) = await render(DiffSurfaceView(source: session), width: 700, height: 500) { host in
            session.files["package.json"] != nil
                && scrollViews(in: host).contains { ($0.documentView?.frame.width ?? 0) > $0.bounds.width + 1 }
        }
        defer { window.close() }
        let sideways = try #require(scrollViews(in: host).first { ($0.documentView?.frame.width ?? 0) > $0.bounds.width + 1 })
        let frame = sideways.convert(sideways.bounds, to: host)
        // The code column starts right of the gutter and stays inside the card; its rows are as wide as the long line.
        #expect(frame.minX > 40)
        #expect(frame.maxX <= 700)
        #expect(try #require(sideways.documentView).frame.width >= CGFloat(Self.longLine.count) * 6)
    }

    @Test func aWideTabShowsTheNavigatorBesideTheCards() async throws {
        let session = start([
            Self.summary("a.txt"), Self.summary("Sources/b.txt"), Self.summary("Sources/Old.swift", status: .deleted),
            Self.summary("Package.resolved"),
        ])
        defer { Task { await session.stop() } }
        let (host, window) = await render(DiffSurfaceView(source: session), width: 1_200, height: 500) { host in
            session.files["a.txt"] != nil && session.files["Sources/b.txt"] != nil && scrollViews(in: host).count >= 2
        }
        defer { window.close() }
        let frames = scrollViews(in: host).map { $0.convert($0.bounds, to: host) }
        let navigator = try #require(frames.min { $0.minX < $1.minX })
        #expect(navigator.minX < 1)
        #expect(navigator.width >= 200 && navigator.width <= 320)
        // The cards take the rest.
        #expect(frames.contains { $0.minX >= navigator.maxX && $0.maxX >= 1_199 })
    }

    @Test func aNarrowTabShowsOnlyTheCards() async throws {
        let session = start([Self.summary("a.txt"), Self.summary("Sources/b.txt")])
        defer { Task { await session.stop() } }
        let (host, window) = await render(DiffSurfaceView(source: session), width: 600, height: 500) { _ in
            session.files["a.txt"] != nil
        }
        defer { window.close() }
        // One outer scroll view, from the left edge (plus the cards' own sideways scrollers inside it).
        let outer = scrollViews(in: host).map { $0.convert($0.bounds, to: host) }.filter { $0.height >= 400 }
        #expect(outer.count == 1)
        #expect((outer.first?.minX ?? 99) < 1)
    }

    @Test func aNavigatorShownByHandInANarrowTabLiesOverTheCards() async throws {
        let session = start([Self.summary("a.txt"), Self.summary("Sources/b.txt")])
        defer { Task { await session.stop() } }
        var review = DiffReviewState()
        review.toggleNavigator(width: 600)
        let (host, window) = await render(DiffSurfaceView(source: session, state: .constant(review)), width: 600, height: 500) { host in
            session.files["a.txt"] != nil && scrollViews(in: host).filter { $0.bounds.height >= 400 }.count == 2
        }
        defer { window.close() }
        let frames = scrollViews(in: host).map { $0.convert($0.bounds, to: host) }.filter { $0.height >= 400 }
        let navigator = try #require(frames.min { $0.width < $1.width })
        let cards = try #require(frames.max { $0.width < $1.width })
        // The cards keep the whole width; the navigator covers their leading edge.
        #expect(cards.minX < 1 && cards.width >= 599)
        #expect(navigator.minX < 1 && navigator.width >= 200 && navigator.width <= 320)
    }

    /// The side region at its 220 pt minimum (#1358): a navigator wider than the pane spills over the main column.
    @Test(arguments: [220.0, 240.0, 320.0])
    func aNavigatorOverANarrowPaneStaysInsideIt(width: Double) async throws {
        let session = start([Self.summary("a.txt"), Self.summary("Sources/b.txt")])
        defer { Task { await session.stop() } }
        var review = DiffReviewState()
        review.toggleNavigator(width: width)
        let (host, window) = await render(DiffSurfaceView(source: session, state: .constant(review)), width: width, height: 500) { host in
            session.files["a.txt"] != nil && scrollViews(in: host).filter { $0.bounds.height >= 400 }.count == 2
        }
        defer { window.close() }
        let frames = scrollViews(in: host).map { $0.convert($0.bounds, to: host) }.filter { $0.height >= 400 }
        #expect(frames.count == 2)
        for frame in frames {
            #expect(frame.minX >= -0.5, "\(frame) starts left of the pane")
            #expect(frame.maxX <= width + 0.5, "\(frame) ends right of the \(width) pt pane")
        }
        let navigator = try #require(frames.min { $0.width < $1.width })
        #expect(navigator.width >= 200, "the navigator \(navigator) is squeezed")
    }

    /// Compact width (#441): the navigator is a sheet, so even shown by hand in a wide surface only the cards are laid out,
    /// across the whole width.
    @Test func aCompactSurfaceLaysOutOnlyTheCards() async throws {
        let session = start([Self.summary("a.txt"), Self.summary("Sources/b.txt")])
        defer { Task { await session.stop() } }
        var review = DiffReviewState(layout: .compact)
        review.navigatorShown = true
        let view = DiffSurfaceView(source: session, state: .constant(review), layout: .compact)
        let (host, window) = await render(view, width: 1_000, height: 500) { _ in session.files["a.txt"] != nil }
        defer { window.close() }
        let outer = scrollViews(in: host).map { $0.convert($0.bounds, to: host) }.filter { $0.height >= 400 }
        #expect(outer.count == 1)
        #expect((outer.first?.minX ?? 99) < 1 && (outer.first?.width ?? 0) >= 999)
    }

    @MainActor final class Targets {
        var asked: [String] = []
    }

    /// Opened with focus (⌘D), the cards take the keyboard: ⌥↓ asks for the next card.
    @Test func optionDownInASurfaceOpenedWithFocusStepsToTheNextCard() async throws {
        let session = start([Self.summary("a.txt"), Self.summary("b.txt"), Self.summary("c.txt")])
        defer { Task { await session.stop() } }
        let box = ReviewBox()
        let targets = Targets()
        let binding = Binding(get: { box.review }, set: { box.review = $0; if let target = $0.scrollTarget { targets.asked.append(target) } })
        let view = DiffSurfaceView(source: session, state: binding, wantsFocus: true)
        let (host, window) = await render(view, width: 600, height: 400, key: true) { _ in session.files["a.txt"] != nil }
        defer { window.close() }
        let down = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.option, .numericPad, .function], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: "\u{F701}", charactersIgnoringModifiers: "\u{F701}",
            isARepeat: false, keyCode: 125))
        let stepped = await waitFor {
            host.layoutSubtreeIfNeeded()
            window.sendEvent(down)
            return targets.asked.contains("b.txt")
        }
        #expect(stepped, "asked \(targets.asked), responder \(String(describing: window.firstResponder))")
    }

    @Test func cardsLoadTheirHunksOnlyAsTheyNearTheScreen() async throws {
        let paths = (0 ..< 80).map { String(format: "file%02d.txt", $0) }
        let session = start(paths.map { Self.summary($0) })
        defer { Task { await session.stop() } }
        let (host, window) = await render(DiffSurfaceView(source: session), width: 600, height: 400) { _ in
            session.files["file00.txt"] != nil
        }
        defer { window.close() }
        #expect(await staysFalse(for: .milliseconds(200)) { host.layoutSubtreeIfNeeded(); return session.files["file79.txt"] != nil })
        #expect(session.files.count < 40)
    }

    @Test func collapsedCardsLoadNothing() async throws {
        let session = start([Self.summary("gone.txt", status: .deleted), Self.summary("kept.txt")])
        defer { Task { await session.stop() } }
        let (host, window) = await render(DiffSurfaceView(source: session), width: 600, height: 400) { _ in
            session.files["kept.txt"] != nil
        }
        defer { window.close() }
        #expect(await staysFalse(for: .milliseconds(200)) { host.layoutSubtreeIfNeeded(); return session.files["gone.txt"] != nil })
    }

    @Test func aScrollTargetBringsItsCardOnScreenAndIsSpent() async throws {
        let paths = (0 ..< 60).map { String(format: "file%02d.txt", $0) }
        let session = start(paths.map { Self.summary($0) })
        defer { Task { await session.stop() } }
        var review = DiffReviewState()
        review.scrollTarget = "file50.txt"
        let binding = Binding(get: { review }, set: { review = $0 })
        let (_, window) = await render(DiffSurfaceView(source: session, state: binding), width: 600, height: 400) { _ in
            session.files["file50.txt"] != nil
        }
        defer { window.close() }
        #expect(review.scrollTarget == nil)
    }

    @Test func aScrollTargetAmongNoChangedFilesIsDropped() async throws {
        let session = start([Self.summary("a.txt")])
        defer { Task { await session.stop() } }
        var review = DiffReviewState()
        review.scrollTarget = "clean.txt"
        let binding = Binding(get: { review }, set: { review = $0 })
        let (_, window) = await render(DiffSurfaceView(source: session, state: binding), width: 600, height: 400) { _ in
            session.files["a.txt"] != nil && review.scrollTarget == nil
        }
        defer { window.close() }
        #expect(review.scrollTarget == nil)
    }

    @MainActor @Observable final class ReviewBox {
        var review = DiffReviewState()
    }

    /// The host's shape (the Mac `DiffTab`): its body reads the review, so a change made outside the surface (Open in
    /// Diff on a tab already open) reaches it.
    struct Hosted: View {
        let source: DiffSession
        let box: ReviewBox
        var body: some View {
            _ = box.review
            return DiffSurfaceView(source: source, state: Binding(get: { [box] in box.review }, set: { [box] in box.review = $0 }))
        }
    }

    /// The cards are one view whatever the navigator does: hiding it (or a pick closing its overlay) keeps the place.
    @Test func theNavigatorComingOrGoingKeepsTheCardsScrollPosition() async throws {
        let paths = (0 ..< 40).map { String(format: "file%02d.txt", $0) }
        let session = start(paths.map { Self.summary($0) })
        defer { Task { await session.stop() } }
        let box = ReviewBox()
        let (host, window) = await render(Hosted(source: session, box: box), width: 1_200, height: 400) { host in
            session.files["file00.txt"] != nil && scrollViews(in: host).count >= 2
        }
        defer { window.close() }
        func cards() -> NSScrollView? {
            scrollViews(in: host).filter { $0.bounds.height >= 300 }.max { $0.bounds.width < $1.bounds.width }
        }
        let scroller = try #require(cards())
        scroller.contentView.scroll(to: NSPoint(x: 0, y: 1_500))
        scroller.reflectScrolledClipView(scroller.contentView)
        #expect(await waitFor { host.layoutSubtreeIfNeeded(); return scroller.contentView.bounds.origin.y >= 1_400 })

        box.review.toggleNavigator(width: 1_200)
        #expect(await waitFor { host.layoutSubtreeIfNeeded(); return (cards()?.bounds.width ?? 0) >= 1_150 })
        #expect(cards() === scroller)
        #expect(scroller.contentView.bounds.origin.y >= 1_400)
    }

    /// Open in Diff on a tab already showing: the host sets the target from outside; the cards go there.
    @Test func aScrollTargetSetWhileShownIsFollowed() async throws {
        let paths = (0 ..< 60).map { String(format: "file%02d.txt", $0) }
        let session = start(paths.map { Self.summary($0) })
        defer { Task { await session.stop() } }
        let box = ReviewBox()
        let (host, window) = await render(Hosted(source: session, box: box), width: 600, height: 400) { _ in
            session.files["file00.txt"] != nil
        }
        defer { window.close() }
        #expect(session.files["file55.txt"] == nil)
        box.review.scrollTarget = "file55.txt"
        #expect(await waitFor { host.layoutSubtreeIfNeeded(); return box.review.scrollTarget == nil && session.files["file55.txt"] != nil })
    }

    @Test func wrappedLinesScrollNothingSideways() async throws {
        let session = start([Self.summary("package.json")])
        defer { Task { await session.stop() } }
        let review = DiffReviewState(wrapLines: true)
        let (host, window) = await render(DiffSurfaceView(source: session, state: .constant(review)), width: 600, height: 400) { _ in
            session.files["package.json"] != nil
        }
        defer { window.close() }
        #expect(await staysFalse(for: .milliseconds(200)) {
            host.layoutSubtreeIfNeeded()
            return scrollViews(in: host).contains { ($0.documentView?.frame.width ?? 0) > $0.bounds.width + 1 }
        })
    }

    // MARK: Scope menu (#1154)

    @Test func aChosenCommitThatLeftTheListSendsTheTabBackToTheSession() async throws {
        let session = start([Self.summary("a.txt")])
        defer { Task { await session.stop() } }
        let box = ReviewBox()
        box.review.scope = .commit(String(repeating: "f", count: 40))
        let commit = DiffCommit(sha: String(repeating: "a", count: 40), subject: "Add a")
        let view = DiffSurfaceView(source: session, scopes: .init(commits: [commit], truncated: true), state: Binding(get: { [box] in box.review }, set: { [box] in box.review = $0 }))
        let (_, window) = await render(view, width: 900, height: 400) { _ in session.files["a.txt"] != nil }
        defer { window.close() }
        #expect(box.review.scope == .session)
    }

    @Test func anEmptyOrUnavailableDiffStillLaysOutTheMenu() async throws {
        let empty = start([])
        defer { Task { await empty.stop() } }
        let box = ReviewBox()
        box.review.scope = .uncommitted
        let scopes = DiffSurfaceView.Scopes(commits: [DiffCommit(sha: String(repeating: "a", count: 40), subject: "Add a")], truncated: false)
        let (host, window) = await render(DiffSurfaceView(source: empty, scopes: scopes, state: Binding(get: { [box] in box.review }, set: { [box] in box.review = $0 })), width: 700, height: 400) { _ in
            empty.phase == .live
        }
        defer { window.close() }
        #expect(host.fittingSize.height > 0)
        // A listed choice is kept.
        #expect(box.review.scope == .uncommitted)

        let gone = CommitDiffSource(session: Self.session, sha: String(repeating: "b", count: 40), source: { Connection([]) })
        gone.start()
        defer { Task { await gone.stop() } }
        let (_, other) = await render(DiffSurfaceView(source: gone, scopes: scopes), width: 700, height: 400) { _ in
            if case .unavailable = gone.phase { true } else { false }
        }
        other.close()
    }
}
#endif
