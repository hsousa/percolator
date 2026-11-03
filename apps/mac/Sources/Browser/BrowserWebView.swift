import AppKit
import SwiftUI
import WebKit

/// A browser tab's web view: tells its page when it takes keyboard focus, so the window remembers the tab as focused
/// (⌘T, ⌘L and ⌘R then act on it).
final class BrowserWebView: WKWebView {
    var onFocus: (@MainActor () -> Void)?

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { onFocus?() }
        return accepted
    }
}

/// Holds a page's web view and, while docked, WebKit's inspector. A resize never autoresizes them (deltas from a zero
/// size while the tab was hidden pushed the page over the address bar): it sets the web view to the whole bounds, and
/// WebKit, which watches the inspected view's frame, re-splits it with a docked inspector from these bounds.
/// Clips, so nothing ever draws outside the tab.
final class BrowserContainerView: NSView {
    private let webView: WKWebView

    init(webView: WKWebView) {
        self.webView = webView
        super.init(frame: .zero)
        clipsToBounds = true
        addSubview(webView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func resizeSubviews(withOldSize oldSize: NSSize) {
        guard !bounds.isEmpty else { return } // hidden: keep the split for when it shows again
        guard let inspectorView = subviews.first(where: { $0 !== webView }) else {
            webView.frame = bounds
            return
        }
        // Docked: keep the split ourselves. Giving the web view the whole bounds and letting WebKit re-split covered
        // the inspector until WebKit caught up, so it flashed on every step of a live resize.
        let (inspector, page) = Self.split(bounds, inspector: inspectorView.frame, page: webView.frame)
        inspectorView.frame = inspector
        webView.frame = page
    }

    /// The inspector keeps its size across the axis it's docked on (below, right or left of the page, as WebKit put
    /// it); the page takes the rest.
    nonisolated static func split(_ bounds: NSRect, inspector: NSRect, page: NSRect) -> (inspector: NSRect, page: NSRect) {
        let width = bounds.width, height = bounds.height
        if inspector.minY < page.minY { // below (unflipped: lower y)
            let size = min(inspector.height, height)
            return (NSRect(x: 0, y: 0, width: width, height: size), NSRect(x: 0, y: size, width: width, height: height - size))
        }
        let size = min(inspector.width, width)
        if inspector.minX > page.minX { // right
            return (NSRect(x: width - size, y: 0, width: size, height: height), NSRect(x: 0, y: 0, width: width - size, height: height))
        }
        return (NSRect(x: 0, y: 0, width: size, height: height), NSRect(x: size, y: 0, width: width - size, height: height))
    }
}

/// Shows the page's container (its web view and, while docked, WebKit's inspector). The container outlives this
/// representable (`BrowserPage` keeps it), so a tab switch or a move to another region keeps the page, its history
/// and its inspector. Never hand SwiftUI the web view itself: the docked inspector splits the web view's superview
/// and re-lays both out from that superview's bounds.
struct BrowserWebViewHost: NSViewRepresentable {
    let container: NSView

    func makeNSView(context: Context) -> NSView { container }
    func updateNSView(_ nsView: NSView, context: Context) {}
}
