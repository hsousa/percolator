#if os(macOS)
import AppKit
import Observation
import PercolatorClient
import PercolatorProtocol
@testable import SwiftTerm
import SwiftUI
import Testing
@testable import PercolatorUI

/// Every surface draws with SwiftTerm's Metal renderer once it is in a window (#1390), unless the hidden defaults key
/// keeps CoreGraphics; a GPU that refuses leaves a working CoreGraphics surface.
@MainActor
@Suite(.timeLimit(.minutes(1))) final class TerminalMetalRendererTests {
    struct Refused: Error {}

    /// This test's own defaults domain, so the person's (or another test's) key never leaks in; removed after it.
    private let suite = "TerminalMetalRendererTests.\(UUID().uuidString)"

    deinit {
        UserDefaults.standard.removePersistentDomain(forName: suite)
    }

    private func defaults(coreGraphics: Bool? = nil) throws -> UserDefaults {
        let defaults = try #require(UserDefaults(suiteName: suite))
        if let coreGraphics { defaults.set(coreGraphics, forKey: SwiftTermRenderer.coreGraphicsDefaultsKey) }
        return defaults
    }

    private func renderer(defaults: UserDefaults) -> SwiftTermRenderer {
        let view = SwiftTermRenderer(frame: CGRect(x: 0, y: 0, width: 400, height: 300))
        view.rendererDefaults = defaults
        return view
    }

    private func window(showing view: NSView) -> TestWindow {
        let window = TestWindow(width: 400, height: 300)
        window.contentView = view
        window.show()
        return window
    }

    @Test func metalTurnsOnWhenTheViewJoinsAWindow() throws {
        let view = renderer(defaults: try defaults())
        #expect(!view.isUsingMetalRenderer)
        let window = window(showing: view)
        defer { window.close() }
        #expect(view.isUsingMetalRenderer)
    }

    @Test func theDefaultsKeyKeepsCoreGraphics() throws {
        let view = renderer(defaults: try defaults(coreGraphics: true))
        var attempts = 0
        view.enableMetal = { _ in attempts += 1 }
        let window = window(showing: view)
        defer { window.close() }
        #expect(!view.isUsingMetalRenderer)
        #expect(attempts == 0)
    }

    @Test func theDefaultsKeyIsReadOncePerSurface() throws {
        let defaults = try defaults()
        let view = renderer(defaults: defaults)
        let first = window(showing: view)
        defer { first.close() }
        // Set after the surface chose: it keeps Metal until a new surface reads the key.
        defaults.set(true, forKey: SwiftTermRenderer.coreGraphicsDefaultsKey)
        let second = window(showing: NSView())
        defer { second.close() }
        second.contentView?.addSubview(view)
        #expect(view.isUsingMetalRenderer)
    }

    @Test func aRefusedMetalLeavesAWorkingCoreGraphicsSurface() async throws {
        let view = renderer(defaults: try defaults())
        view.enableMetal = { _ in throw MetalError.deviceUnavailable }
        let window = window(showing: view)
        defer { window.close() }
        #expect(!view.isUsingMetalRenderer)

        view.feed(Data("hello".utf8))
        await view.drained()
        #expect(view.screen().lines.first?.hasPrefix("hello") == true)
        #expect(try inkedPixels(of: view) > 0)
    }

    @Test func anyRefusalLeavesCoreGraphics() async throws {
        let view = renderer(defaults: try defaults())
        view.enableMetal = { _ in throw Refused() }
        let window = window(showing: view)
        defer { window.close() }
        #expect(!view.isUsingMetalRenderer)
    }

    @Test func metalStaysOnWhenTheViewMovesToAnotherWindow() throws {
        let view = renderer(defaults: try defaults())
        var attempts = 0
        view.enableMetal = { attempts += 1; try $0.setUseMetal(true) }
        let first = window(showing: view)
        defer { first.close() }
        let second = window(showing: NSView())
        defer { second.close() }
        second.contentView?.addSubview(view)
        #expect(view.window === second)
        #expect(view.isUsingMetalRenderer)
        // SwiftTerm rebinds its own surface to the new window: the renderer only chose once.
        #expect(attempts == 1)
    }

    // MARK: Park and unpark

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

    private static func renderer(in view: NSView) -> SwiftTermRenderer? {
        (view as? SwiftTermRenderer) ?? view.subviews.lazy.compactMap { renderer(in: $0) }.first
    }

    @Test func metalStaysOnAfterParkAndUnpark() async throws {
        let session = TerminalSession(terminal: TerminalID(host: HostID(rawValue: "h"), local: "t"), source: { nil })
        session.start()
        let visibility = Visibility()
        let host = NSHostingView(rootView: Harness(session: session, visibility: visibility).frame(width: 400, height: 300))
        let window = TestWindow(width: 400, height: 300)
        window.contentView = host
        window.show()
        defer { window.close() }
        host.layoutSubtreeIfNeeded()
        let shown = try #require(Self.renderer(in: host))
        #expect(shown.isUsingMetalRenderer)

        visibility.shown = false
        #expect(await waitUntil {
            host.layoutSubtreeIfNeeded()
            return Self.renderer(in: host) == nil
        })
        visibility.shown = true
        #expect(await waitUntil {
            host.layoutSubtreeIfNeeded()
            return Self.renderer(in: host) != nil
        })
        #expect(Self.renderer(in: host) === shown)
        #expect(shown.isUsingMetalRenderer)
        await session.stop()
    }

    /// Pixels SwiftTerm's CoreGraphics draw paints that differ from the background: text that shows.
    private func inkedPixels(of view: SwiftTermRenderer) throws -> Int {
        let width = Int(view.bounds.width), height = Int(view.bounds.height)
        let rep = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: width * 4, bitsPerPixel: 32))
        let context = try #require(NSGraphicsContext(bitmapImageRep: rep))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        let cg = context.cgContext
        let background = try #require(view.nativeBackgroundColor.usingColorSpace(.deviceRGB))
        cg.setFillColor(background.cgColor)
        cg.fill(CGRect(x: 0, y: 0, width: width, height: height))
        view.invalidateTerminalContents()
        _ = view.refreshSnapshotForMetal()
        if view.isFlipped {
            cg.translateBy(x: 0, y: view.bounds.height)
            cg.scaleBy(x: 1, y: -1)
        }
        view.drawTerminalContents(dirtyRect: view.bounds, context: cg, bufferOffset: 0)
        context.flushGraphics()
        NSGraphicsContext.restoreGraphicsState()
        let backgroundPixel = try #require(rep.colorAt(x: width - 1, y: height - 1))
        var inked = 0
        for y in 0 ..< height {
            for x in 0 ..< width where rep.colorAt(x: x, y: y) != backgroundPixel { inked += 1 }
        }
        return inked
    }
}
#endif
