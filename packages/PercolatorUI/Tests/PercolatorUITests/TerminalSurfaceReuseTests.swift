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
