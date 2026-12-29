#if os(macOS)
import AppKit
import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// Draws a `panel.render` ask (#1427, ADR 0052) the way a panel tab shows it: `PanelTabView` over an inert
/// `PanelPictureSource`, in an off-screen window of the asked size and appearance, never clickable, captured to PNG.
/// macOS only: iOS never draws pictures (no `Hello.drawsPanels`). The Mac app installs `draw` as `PanelPictures`' drawer.
@MainActor
public enum PanelPictureRenderer {
    /// How often, and how many times at most, the tab is checked for its tree before the picture is taken anyway (2 s).
    static let showPoll: Duration = .milliseconds(10)
    static let showPolls = 200
    /// Lazy stacks and async images settle within this after the first layout.
    static let settle: Duration = .milliseconds(150)
    /// Off-screen: far from every display.
    static let origin = NSPoint(x: -30_000, y: -30_000)

    /// The PNG of `render`, or why there is none, with its token.
    public static func draw(_ render: PanelRender, clock: any Clock<Duration> = ContinuousClock()) async -> PanelRenderAnswerParams {
        answer(render.token, png: await picture(render, clock: clock).png)
    }

    /// The answer for a capture: none, or one over `maxPNGBytes`, is an error the agent reads.
    static func answer(_ token: String, png: Data?) -> PanelRenderAnswerParams {
        guard let png else { return PanelRenderAnswerParams(token: token, error: "Couldn't capture the panel") }
        guard png.count <= PanelRenderAnswerParams.maxPNGBytes else {
            return PanelRenderAnswerParams(token: token, error: "The picture is too large; ask for a smaller size")
        }
        return PanelRenderAnswerParams(token: token, png: png)
    }

    /// The captured PNG (nil when capture failed) and the source it drew from (tests read its refusals).
    static func picture(_ render: PanelRender, clock: any Clock<Duration>) async -> (png: Data?, source: PanelPictureSource) {
        let source = PanelPictureSource(render)
        let model = PanelTabModel(key: PanelPictureSource.key, source: source, clock: clock)
        model.start()
        // Clamped here too: the ask comes from a host, maybe a remote one, and the window and bitmap follow it.
        let range = PanelPictureRequest.sizeRange
        let size = NSSize(width: min(max(render.width, range.lowerBound), range.upperBound), height: min(max(render.height, range.lowerBound), range.upperBound))
        let window = NSWindow(contentRect: NSRect(origin: origin, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.ignoresMouseEvents = true
        // Never seen: no open/close animation (each takes a GCD thread, #1532).
        window.animationBehavior = .none
        window.appearance = NSAppearance(named: render.appearance == .dark ? .darkAqua : .aqua)
        let content = PanelTabView(model: model, onRemove: nil)
            .environment(\.panelGeometry, .mac)
            // The picture is taken once: Markdown must not be a skeleton in it.
            .environment(\.markdownParsesOnMiss, true)
            .environment(\.panelPicture, true)
            .allowsHitTesting(false)
            .frame(width: size.width, height: size.height)
            .background(.background)
        let hosting = NSHostingView(rootView: content)
        hosting.frame = NSRect(origin: .zero, size: size)
        window.contentView = hosting
        window.setFrameOrigin(origin)
        window.orderBack(nil)
        defer {
            window.orderOut(nil)
            window.close()
        }
        await shown(model, clock: clock)
        hosting.layoutSubtreeIfNeeded()
        try? await clock.sleep(for: settle)
        hosting.layoutSubtreeIfNeeded()
        let png = capture(hosting)
        await model.stop()
        return (png, source)
    }

    /// Waits until the model has its view, at most `showPolls` polls.
    private static func shown(_ model: PanelTabModel, clock: any Clock<Duration>) async {
        for _ in 0..<showPolls where model.phase == .loading {
            guard (try? await clock.sleep(for: showPoll)) != nil else { return }
        }
    }

    private static func capture(_ view: NSView) -> Data? {
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        return bitmap.representation(using: .png, properties: [:])
    }
}
#endif
