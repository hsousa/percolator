#if os(macOS)
import AppKit
import QuartzCore
import Synchronization
import SwiftUI

/// Hosts one content layer, aspect-fit and rotated clockwise by `degrees` (multiples of 90; other values snap to the
/// nearest), always at once (no actions). Frames arrive unrotated (portrait IOSurface), so a 90/270 turn lays the
/// content out in the swapped size. The surface passes 0 (#349: the device group turns the whole device in SwiftUI).
final class RotatedLayerHostView: NSView {
    let content: CALayer
    var degrees = 0 {
        didSet { if degrees != oldValue { needsLayout = true } }
    }

    init(content: CALayer) {
        self.content = content
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.addSublayer(content)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Called when the view becomes shown or hidden (`isShown`): only changes, the first report always (#651).
    var onShownChange: ((Bool) -> Void)?
    /// Last reported; nil before the first report.
    private(set) var reportedShown: Bool?
    private var occlusionObserver: (any NSObjectProtocol)?

    /// In a window that is at least partly visible (not minimised, on another Space or fully covered).
    static func isShown(inWindow: Bool, occlusion: NSWindow.OcclusionState) -> Bool {
        inWindow && occlusion.contains(.visible)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let occlusionObserver { NotificationCenter.default.removeObserver(occlusionObserver) }
        occlusionObserver = nil
        if let window {
            occlusionObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main
            ) { [weak self] _ in MainActor.assumeIsolated { self?.reportShown() } }
        }
        reportShown()
    }

    func reportShown() {
        let shown = Self.isShown(inWindow: window != nil, occlusion: window?.occlusionState ?? [])
        guard shown != reportedShown else { return }
        reportedShown = shown
        onShownChange?(shown)
    }

    isolated deinit {
        if let occlusionObserver { NotificationCenter.default.removeObserver(occlusionObserver) }
    }

    override func layout() {
        super.layout()
        let turns = Self.quarterTurns(degrees)
        let size = bounds.size
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        content.setAffineTransform(.identity)
        content.bounds = CGRect(origin: .zero, size: turns.isMultiple(of: 2) ? size : CGSize(width: size.height, height: size.width))
        content.position = CGPoint(x: bounds.midX, y: bounds.midY)
        // AppKit layers are y-up: a negative angle turns clockwise on screen.
        content.setAffineTransform(CGAffineTransform(rotationAngle: -CGFloat(turns) * .pi / 2))
        CATransaction.commit()
    }

    /// 0...3 clockwise quarter turns for any degree value.
    static func quarterTurns(_ degrees: Int) -> Int {
        let normalized = ((degrees % 360) + 360) % 360
        return ((normalized + 45) / 90) % 4
    }
}

/// Lane video (any host): the decoder's display layer, aspect-fit, rotated by `orientationDegrees` (the surface passes 0).
public struct SimulatorVideoView: NSViewRepresentable {
    private let decoder: LaneDecoder
    private let orientationDegrees: Int

    public init(decoder: LaneDecoder, orientationDegrees: Int = 0) {
        self.decoder = decoder
        self.orientationDegrees = orientationDegrees
    }

    public func makeNSView(context: Context) -> NSView {
        let view = RotatedLayerHostView(content: decoder.displayLayer)
        view.degrees = orientationDegrees
        return view
    }

    public func updateNSView(_ nsView: NSView, context: Context) {
        guard let host = nsView as? RotatedLayerHostView else { return }
        host.degrees = orientationDegrees
    }
}

/// This Mac's simulator straight from its shm ring (`RingRenderer`), aspect-fit, rotated by `orientationDegrees` (the
/// surface passes 0: its device group turns the picture; the ring header's orientation is never used). A new `ringName` or `generation` rebinds the same renderer (last frame kept): the owner passes the
/// attach generation (`SimulatorSession.attachGeneration`) so EVERY re-attach rebinds, the same name included (a rebind
/// re-arms the renderer's lost/replaced callbacks). `onRingReplaced` = the worker retired the ring: the owner re-attaches
/// and passes the new name. `onRingLost` = the ring is dead or missing (frozen, or the
/// name gone): the owner re-attaches (relaunching a dead worker) and passes the name it gets. The renderer stops when
/// the view goes away.
public struct SimulatorRingView: NSViewRepresentable {
    private let ringName: String
    private let generation: Int
    private let orientationDegrees: Int
    private let onRingReplaced: (@Sendable () -> Void)?
    private let onRingLost: (@Sendable () -> Void)?
    /// Shows each frame on more layers too (#292, a foldable's bent panel).
    private let mirror: SimulatorPictureMirror?

    public init(
        ringName: String, generation: Int = 0, orientationDegrees: Int = 0, onRingReplaced: (@Sendable () -> Void)? = nil,
        onRingLost: (@Sendable () -> Void)? = nil
    ) {
        self.init(ringName: ringName, generation: generation, orientationDegrees: orientationDegrees,
                  onRingReplaced: onRingReplaced, onRingLost: onRingLost, mirror: nil)
    }

    init(ringName: String, generation: Int, orientationDegrees: Int, onRingReplaced: (@Sendable () -> Void)?,
         onRingLost: (@Sendable () -> Void)?, mirror: SimulatorPictureMirror?) {
        self.mirror = mirror
        self.ringName = ringName
        self.generation = generation
        self.orientationDegrees = orientationDegrees
        self.onRingReplaced = onRingReplaced
        self.onRingLost = onRingLost
    }

    /// Holds the renderer and the CURRENT `onRingReplaced`/`onRingLost` (the renderer calls through here, so a closure
    /// changed by a later `updateNSView` is the one that runs, not the one from make time).
    public final class Coordinator: @unchecked Sendable {
        var renderer: RingRenderer?
        var ringName = ""
        var generation = 0
        private let replaced = Mutex<(@Sendable () -> Void)?>(nil)
        private let lost = Mutex<(@Sendable () -> Void)?>(nil)

        var onRingReplaced: (@Sendable () -> Void)? {
            get { replaced.withLock { $0 } }
            set { replaced.withLock { $0 = newValue } }
        }

        var onRingLost: (@Sendable () -> Void)? {
            get { lost.withLock { $0 } }
            set { lost.withLock { $0 = newValue } }
        }

        /// Records the view's (ring name, attach generation); true when either changed (the renderer must rebind).
        func take(ringName: String, generation: Int) -> Bool {
            guard ringName != self.ringName || generation != self.generation else { return false }
            self.ringName = ringName
            self.generation = generation
            return true
        }

        func ringReplaced() { onRingReplaced?() }
        func ringLost() { onRingLost?() }
    }

    public func makeCoordinator() -> Coordinator { Coordinator() }

    public func makeNSView(context: Context) -> NSView {
        let content = CALayer()
        content.contentsGravity = .resizeAspect
        let view = RotatedLayerHostView(content: content)
        view.degrees = orientationDegrees
        let coordinator = context.coordinator
        coordinator.onRingReplaced = onRingReplaced
        coordinator.onRingLost = onRingLost
        let renderer = RingRenderer(ringName: ringName, layer: content,
                                    onRingReplaced: { [weak coordinator] in coordinator?.ringReplaced() },
                                    onRingLost: { [weak coordinator] in coordinator?.ringLost() })
        renderer.mirror = mirror
        context.coordinator.renderer = renderer
        _ = context.coordinator.take(ringName: ringName, generation: generation)
        renderer.start()
        Self.pauseWhileHidden(renderer, in: view)
        return view
    }

    /// Hidden (no window, minimised, other Space, fully covered): the renderer's timer stops; shown again it resumes,
    /// the last frame kept (#651).
    static func pauseWhileHidden(_ renderer: RingRenderer, in view: RotatedLayerHostView) {
        view.onShownChange = { [weak renderer] shown in
            if shown { renderer?.start() } else { renderer?.stop() }
        }
    }

    public func updateNSView(_ nsView: NSView, context: Context) {
        if let host = nsView as? RotatedLayerHostView {
            host.degrees = orientationDegrees
        }
        context.coordinator.onRingReplaced = onRingReplaced
        context.coordinator.onRingLost = onRingLost
        context.coordinator.renderer?.mirror = mirror
        guard context.coordinator.take(ringName: ringName, generation: generation) else { return }
        context.coordinator.renderer?.rebind(ringName: ringName)
    }

    public static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        (nsView as? RotatedLayerHostView)?.onShownChange = nil  // a late "shown" must never restart a dismantled renderer
        coordinator.renderer?.stop()
        coordinator.renderer = nil
    }
}
#endif
