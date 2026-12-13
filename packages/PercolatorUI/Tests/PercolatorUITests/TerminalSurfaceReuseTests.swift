#if os(macOS)
import AppKit
import Observation
import PercolatorClient
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

/// A terminal surface hidden and shown again while its session runs (a warm tab) gets its own SwiftTerm view back,
/// screen and all, instead of a new one that needs the scrollback replayed (#635).
@MainActor
@Suite(.timeLimit(.minutes(1))) struct TerminalSurfaceReuseTests {
    @Observable final class Visibility {
        var shown = true
    }

    struct Harness: View {
        let session: TerminalSession
        let visibility: Visibility
        var body: some View {
            ZStack {
                Color.clear
                if visibility.shown { TerminalSurfaceView(session: session, onFocusGained: {}, onOpenLink: { _, _ in }) }
            }
        }
    }

    private func renderer(in view: NSView) -> SwiftTermRenderer? {
        (view as? SwiftTermRenderer) ?? view.subviews.lazy.compactMap { renderer(in: $0) }.first
    }

    @Test func aSurfaceShownAgainOnARunningSessionReusesItsRenderer() async throws {
        let session = TerminalSession(terminal: TerminalID(host: HostID(rawValue: "h"), local: "t"), source: { nil })
        session.start()
        let visibility = Visibility()
        let host = NSHostingView(rootView: Harness(session: session, visibility: visibility).frame(width: 400, height: 300))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        host.layoutSubtreeIfNeeded()
        let first = try #require(renderer(in: host))

        #expect(first.onFocusGained != nil)
        visibility.shown = false
        #expect(await waitUntil {
            host.layoutSubtreeIfNeeded()
            return renderer(in: host) == nil
        })
        // Parked, it holds nothing of the window that showed it.
        #expect(first.onFocusGained == nil && first.onOpenLink == nil && first.onScreenChange == nil)
        visibility.shown = true
        #expect(await waitUntil {
            host.layoutSubtreeIfNeeded()
            return renderer(in: host) != nil
        })
        #expect(renderer(in: host) === first)
        #expect(first.onFocusGained != nil)
        #expect(first.onOpenLink != nil)
        #expect(first.onScreenChange != nil)
        // The old host's teardown may come after the new host took the view: it must leave the shown view bound.
        await runMainLoop(for: 0.05)
        #expect(first.onScreenChange != nil)
        #expect(session.unpark() == nil)
        await session.stop()
    }

    @Test func aStoppedSessionGivesANewSurfaceANewRenderer() async {
        let session = TerminalSession(terminal: TerminalID(host: HostID(rawValue: "h"), local: "t"), source: { nil })
        session.start()
        let parked = SwiftTermRenderer(frame: .zero)
        session.park(parked)
        #expect(SwiftTermHost.renderer(for: session) === parked)
        session.park(parked)
        await session.stop()
        #expect(SwiftTermHost.renderer(for: session) !== parked)
    }

    /// Records the sizes a session sends; its stream stays open (live) until the test ends.
    final class SizeSource: TerminalSource, @unchecked Sendable {
        private let lock = NSLock()
        private var recorded: [String] = []
        private let stream = AsyncStream<TerminalEvent>.makeStream()
        var resizes: [String] { lock.withLock { recorded } }

        func attach(terminal: TerminalID) async throws -> (subscription: TerminalSubscription, events: AsyncStream<TerminalEvent>) {
            let info = TerminalInfo(id: terminal, name: "zsh", command: nil, cwd: "/w", createdAt: Date(timeIntervalSince1970: 0))
            return (TerminalSubscription(terminalID: terminal, streamID: 1, replayStart: 0, replayEnd: 0, cols: 80, rows: 24, info: info), stream.stream)
        }
        func send(_ bytes: Data, to terminal: TerminalID) async throws {}
        func resize(terminal: TerminalID, cols: UInt16, rows: UInt16) async throws { lock.withLock { recorded.append("\(cols)x\(rows)") } }
        func detach(terminal: TerminalID) async throws {}
        func isConnected() async -> Bool { true }
    }

    @Observable final class Current {
        var session: TerminalSession
        init(_ session: TerminalSession) { self.session = session }
    }

    struct SwitchingHarness: View {
        let current: Current
        var body: some View { TerminalSurfaceView(session: current.session) }
    }

    /// The same surface handed another session (a reused view) binds the renderer to it and tells it the grid's size,
    /// which the renderer won't report itself (its size didn't change).
    @Test func aSurfaceGivenAnotherSessionTellsItTheGridSize() async throws {
        let firstSource = SizeSource()
        let secondSource = SizeSource()
        let first = TerminalSession(terminal: TerminalID(host: HostID(rawValue: "h"), local: "a"), source: { firstSource })
        let second = TerminalSession(terminal: TerminalID(host: HostID(rawValue: "h"), local: "b"), source: { secondSource })
        first.start()
        second.start()
        let current = Current(first)
        let host = NSHostingView(rootView: SwitchingHarness(current: current).frame(width: 400, height: 300))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        host.layoutSubtreeIfNeeded()
        let view = try #require(renderer(in: host))
        let grid = "\(view.gridSize.cols)x\(view.gridSize.rows)"

        current.session = second
        #expect(await waitFor {
            host.layoutSubtreeIfNeeded()
            return secondSource.resizes.last == grid
        })
        #expect(renderer(in: host) === view)
        await first.stop()
        await second.stop()
    }

    /// A parked renderer still in its old host's container (torn down later) leaves it, so that teardown can't reach it.
    @Test func aParkedRendererLeavesItsOldContainer() async {
        let session = TerminalSession(terminal: TerminalID(host: HostID(rawValue: "h"), local: "t"), source: { nil })
        session.start()
        let parked = SwiftTermRenderer(frame: .zero)
        let oldContainer = NSView()
        oldContainer.addSubview(parked)
        session.park(parked)
        #expect(SwiftTermHost.renderer(for: session) === parked)
        #expect(parked.superview == nil)
        #expect(oldContainer.subviews.isEmpty)
        await session.stop()
    }
}
#endif
