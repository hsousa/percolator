import PercolatorClient
import PercolatorProtocol
import SwiftUI
import Synchronization
import Testing
@testable import PercolatorUI

/// #1682: the agent's cursor lands where it acts, however the page is drawn.
@MainActor @Suite(.timeLimit(.minutes(1))) struct BrowserAgentCursorLayerTests {
    private static func pointer(_ x: Double, _ y: Double) throws -> BrowserAgentPointer {
        try #require(BrowserAgentPointer(kind: .move, x: x, y: y))
    }

    @Test func aPlaceFollowsLetterboxAndZoom() throws {
        #expect(try PageNotesGeometry(filling: CGSize(width: 200, height: 100)).point(of: Self.pointer(0.25, 0.5)) == CGPoint(x: 50, y: 50))
        let viewport = BrowserRemoteViewport()
        #expect(viewport.pageGeometry == nil, "no picture yet")
        // A 2:1 page in a square view: 50 points of letterbox above and below.
        viewport.mapping = BrowserVideoMapping(viewSize: CGSize(width: 200, height: 200), videoSize: CGSize(width: 1000, height: 500))
        #expect(try viewport.pageGeometry?.point(of: Self.pointer(0.25, 0.5)) == CGPoint(x: 50, y: 100))
        #expect(try viewport.pageGeometry?.point(of: Self.pointer(1, 1)) == CGPoint(x: 200, y: 150))
        viewport.mapping.magnify(by: 2, at: CGPoint(x: 100, y: 100))
        let zoomed = try #require(viewport.pageGeometry)
        #expect(try zoomed.point(of: Self.pointer(0.5, 0.5)) == CGPoint(x: 100, y: 100))
        #expect(try zoomed.point(of: Self.pointer(0.25, 0.5)) == CGPoint(x: 0, y: 100))
        #expect(zoomed.clip == CGRect(x: 0, y: 50, width: 200, height: 100), "what is zoomed out of sight is cut off")
    }

    @Test func itGlidesOnlyWhenShownElsewhereAndWithMotion() throws {
        let cursor = BrowserAgentCursor()
        let (from, to) = (try Self.pointer(0.1, 0.1), try Self.pointer(0.9, 0.9))
        #expect(BrowserAgentCursorLayer.glide(cursor, to: from, reduceMotion: false) == nil)
        cursor.show(from, animated: true)
        #expect(BrowserAgentCursorLayer.glide(cursor, to: from, reduceMotion: false) == nil)
        #expect(BrowserAgentCursorLayer.glide(cursor, to: to, reduceMotion: false) == .easeInOut(duration: 0.25))
        #expect(BrowserAgentCursorLayer.glide(cursor, to: to, reduceMotion: true) == nil)
    }

    #if os(macOS)
    private static func isDrawn(_ view: NSView, x: Int, y: Int) -> Bool {
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return false }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let scale = bitmap.pixelsWide / Int(view.bounds.width)
        return (bitmap.colorAt(x: x * scale, y: y * scale)?.alphaComponent ?? 0) > 0.5
    }

    /// The tip is on the place; the page under it keeps every click.
    @Test func theArrowIsDrawnAtThePlaceAndTakesNoClick() async throws {
        let cursor = BrowserAgentCursor(clock: ManualClock())
        let geometry = PageNotesGeometry(display: CGRect(x: 0, y: 25, width: 100, height: 50), clip: CGRect(x: 0, y: 25, width: 100, height: 50))
        let window = TestWindow(width: 100, height: 100, styleMask: [.borderless])
        defer { window.close() }
        window.isOpaque = false
        window.backgroundColor = .clear
        let host = NSHostingView(rootView: BrowserAgentCursorMark(cursor: cursor, geometry: geometry, reduceMotion: true).frame(width: 100, height: 100))
        window.contentView = host
        await runMainLoop(for: 0.05)
        #expect(!Self.isDrawn(host, x: 53, y: 58))
        cursor.show(try Self.pointer(0.5, 0.5), animated: false)
        while !Self.isDrawn(host, x: 53, y: 58), !Task.isCancelled { await runMainLoop(for: 0.02) }
        #expect(!Self.isDrawn(host, x: 45, y: 45))
        #expect(host.hitTest(CGPoint(x: 53, y: 42)).map { $0 === host } ?? true)
        cursor.show(try Self.pointer(0.5, 1), animated: false)
        await runMainLoop(for: 0.3)
        #expect(!Self.isDrawn(host, x: 53, y: 83), "never outside the page")
    }

    private final class Link: DaemonLink, Sendable {
        let welcome: Welcome
        let events: AsyncStream<SequencedEvent>
        private let continuation: AsyncStream<SequencedEvent>.Continuation
        private let seq = Mutex<UInt64>(0)

        init(session: Session) {
            welcome = Welcome(
                protocolVersion: ProtocolVersion.current, daemonVersion: "test", hostID: session.id.host,
                snapshot: Snapshot(projects: [], sessions: [session]), seq: 0)
            (events, continuation) = AsyncStream.makeStream(of: SequencedEvent.self)
        }

        func emit(_ event: Event) {
            seq.withLock {
                $0 += 1
                continuation.yield(SequencedEvent(seq: $0, event: event))
            }
        }

        func request(_ request: Request) async throws -> Response { .accepted }
        func close() async { continuation.finish() }
    }

    private struct Connector: DaemonConnecting {
        let link: Link
        func connect() async throws -> any DaemonLink { link }
    }

    /// The daemon's events move it; the agent's turn ending, or the person's Take Over, hides it at once.
    @Test(arguments: [false, true]) func theDaemonsEventsShowItUntilTheAgentIsDone(taken: Bool) async throws {
        var session = SessionControlsTests.session("s")
        let id = BrowserTabID(host: session.id.host, local: "b")
        session.browserTabs = [BrowserTab(id: id, url: "u")]
        let link = Link(session: session)
        let store = DaemonStore(connector: Connector(link: link))
        store.start()
        #expect(await waitUntil { store.session(session.id) != nil })
        let cursor = BrowserAgentCursor(clock: ManualClock())
        let window = TestWindow(width: 100, height: 100, styleMask: [.borderless])
        defer { window.close() }
        let layer = BrowserAgentCursorLayer(
            key: BrowserTabKey(session: session.id, tab: id), store: store,
            geometry: PageNotesGeometry(filling: CGSize(width: 100, height: 100)), cursor: cursor)
        window.contentView = NSHostingView(rootView: layer.frame(width: 100, height: 100))
        await runMainLoop(for: 0.05)
        func tab(_ driver: BrowserDriver?, held: Bool? = nil) -> Event {
            .browserTabState(BrowserTabState(sessionID: session.id, tab: BrowserTab(id: id, url: "u", driver: driver, held: held)))
        }
        let click = try #require(BrowserAgentPointer(kind: .click, x: 0.5, y: 0.5))
        // Nothing is replayed: again until the layer listens.
        while !cursor.isShown, !Task.isCancelled {
            link.emit(.browserAgentPointer(BrowserAgentPointerEvent(sessionID: session.id, tabID: id, pointer: click)))
            await runMainLoop(for: 0.02)
        }
        #expect(cursor.pointer == click && cursor.ripple?.pointer == click)
        link.emit(tab(BrowserDriver()))
        #expect(await waitUntil { store.session(session.id)?.browserTabs?.first?.driver != nil })
        await runMainLoop(for: 0.1)
        #expect(cursor.isShown, "its driver comes after the first action")
        link.emit(taken ? tab(BrowserDriver(), held: true) : tab(nil))
        while cursor.isShown, !Task.isCancelled { await runMainLoop(for: 0.02) }
        #expect(!cursor.isShown)
        await store.stop()
    }
    #endif
}
