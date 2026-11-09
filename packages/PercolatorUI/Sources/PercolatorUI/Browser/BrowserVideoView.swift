#if os(macOS)
import AppKit
import AVFoundation
import QuartzCore
import SwiftUI

/// Hosts a remote page's video layer (#317): a clip layer at `mapping.videoRect` (letterbox stays empty) holding the
/// content layer at `mapping.displayRect` (the view's own zoom). Flipped: rects are top-left like the mapping.
/// Two views of one tab (two windows) share the decoder's ONE display layer: the view that last joined a window shows
/// it; when that view leaves its window it lets the layer go and another view still in a window takes it back.
final class BrowserVideoLayerView: NSView {
    /// Posted (object: the content layer) by a view that let the shared layer go.
    static let released = Notification.Name("BrowserVideoLayerView.released")

    let content: CALayer
    private let clip = CALayer()
    private(set) var inWindow = false
    private var observer: NSObjectProtocol?
    var mapping = BrowserVideoMapping(viewSize: .zero, videoSize: .zero) {
        didSet { if mapping != oldValue { needsLayout = true } }
    }

    override var isFlipped: Bool { true }

    init(content: CALayer) {
        self.content = content
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        clip.masksToBounds = true
        clip.anchorPoint = .zero
        content.anchorPoint = .zero
        clip.addSublayer(content)
        layer?.addSublayer(clip)
        // Posted from the main thread (viewDidMoveToWindow): runs synchronously there.
        observer = NotificationCenter.default.addObserver(forName: Self.released, object: content, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated { if let self, self.inWindow { self.reclaimContent() } }
        }
    }

    isolated deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        windowChanged(inWindow: window != nil)
    }

    /// Joining a window takes the shared layer; leaving one lets it go to another view still in a window.
    func windowChanged(inWindow: Bool) {
        self.inWindow = inWindow
        if inWindow {
            reclaimContent()
        } else if content.superlayer === clip {
            content.removeFromSuperlayer()
            NotificationCenter.default.post(name: Self.released, object: content)
        }
    }

    /// The shared display layer back under this view's clip (another view had it).
    func reclaimContent() {
        guard content.superlayer !== clip else { return }
        clip.addSublayer(content)
        needsLayout = true
    }

    var showsContent: Bool { content.superlayer === clip }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func layout() {
        super.layout()
        var placed = mapping
        // The view's own size wins (the owner's may lag a resize by a pass).
        placed.viewSize = bounds.size
        let rect = placed.videoRect
        let display = placed.displayRect
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // Layer coordinates of a flipped view's layer are top-left as well.
        clip.frame = rect
        content.frame = display.offsetBy(dx: -rect.minX, dy: -rect.minY)
        CATransaction.commit()
    }
}

/// A remote page's video (any decoder's display layer), letterboxed and zoomed per `mapping` (pass the same mapping
/// the input layer maps with). The display layer's own gravity stays aspect: the content rect already has the
/// video's aspect.
public struct BrowserVideoView: NSViewRepresentable {
    private let decoder: LaneDecoder
    private let mapping: BrowserVideoMapping

    public init(decoder: LaneDecoder, mapping: BrowserVideoMapping) {
        self.decoder = decoder
        self.mapping = mapping
    }

    public func makeNSView(context: Context) -> NSView {
        decoder.displayLayer.videoGravity = .resizeAspect
        let view = BrowserVideoLayerView(content: decoder.displayLayer)
        view.mapping = mapping
        return view
    }

    public func updateNSView(_ nsView: NSView, context: Context) {
        guard let view = nsView as? BrowserVideoLayerView else { return }
        view.mapping = mapping
        // Nobody shows the shared layer (its holder went away): this one takes it.
        if view.inWindow, view.content.superlayer == nil { view.reclaimContent() }
    }
}
#endif
