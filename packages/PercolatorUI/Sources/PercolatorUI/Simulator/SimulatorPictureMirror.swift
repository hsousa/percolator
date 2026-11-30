import QuartzCore
import SwiftUI
#if os(macOS)
import AppKit
#endif

/// The ring picture shown on more layers (#292): a foldable's bent panel draws the same frame as the flat half. The
/// `RingRenderer` calls `show` with each presented surface (main queue); attached layers (held weakly) get it at once
/// and a late one starts with the current one. Nothing is copied: every layer shares the renderer's IOSurface, which
/// the renderer already skips while Core Animation holds it.
@MainActor final class SimulatorPictureMirror {
    private struct Weak {
        weak var layer: CALayer?
    }

    private var layers: [Weak] = []
    private var contents: Any?

    /// Live attached layers.
    var attachedCount: Int { layers.count { $0.layer != nil } }

    func show(_ contents: Any?) {
        self.contents = contents
        layers.removeAll { $0.layer == nil }
        guard !layers.isEmpty else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for entry in layers { entry.layer?.contents = contents }
        CATransaction.commit()
    }

    func attach(_ layer: CALayer) {
        layers.removeAll { $0.layer == nil || $0.layer === layer }
        layers.append(Weak(layer: layer))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.contents = contents
        CATransaction.commit()
    }

    func detach(_ layer: CALayer) {
        layers.removeAll { $0.layer == nil || $0.layer === layer }
    }
}

#if os(macOS)
/// A second view of the ring picture (`SimulatorPictureMirror`): an upright layer, aspect-fit like `SimulatorRingView`.
struct SimulatorMirrorView: NSViewRepresentable {
    let mirror: SimulatorPictureMirror

    func makeNSView(context: Context) -> NSView {
        let content = CALayer()
        content.contentsGravity = .resizeAspect
        mirror.attach(content)
        return RotatedLayerHostView(content: content)
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        // A new mirror (a new picture): move the layer over.
        guard let host = nsView as? RotatedLayerHostView, context.coordinator.mirror !== mirror else { return }
        context.coordinator.mirror?.detach(host.content)
        context.coordinator.mirror = mirror
        mirror.attach(host.content)
    }

    func makeCoordinator() -> Coordinator { Coordinator(mirror: mirror) }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        guard let host = nsView as? RotatedLayerHostView else { return }
        coordinator.mirror?.detach(host.content)
    }

    @MainActor final class Coordinator {
        weak var mirror: SimulatorPictureMirror?
        init(mirror: SimulatorPictureMirror) { self.mirror = mirror }
    }
}

/// The lane's second layer (`LaneDecoder.mirrorLayer`). Mirroring is turned on with the first one and left on for the
/// decoder's life: the lane has no keyframe request for it, so turning it off and on with each view would leave the
/// moving half blank up to the encoder's keyframe interval (10 s). iOS twin: `SimulatorVideoView+iOS.swift`. The decoder has ONE mirror layer: a view leaving
/// takes it out only while it still holds it (a newer view may have adopted it already).
struct SimulatorVideoMirrorView: NSViewRepresentable {
    let decoder: LaneDecoder

    func makeNSView(context: Context) -> NSView {
        decoder.setMirroring(true)
        return RotatedLayerHostView(content: decoder.mirrorLayer)
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    static func dismantleNSView(_ nsView: NSView, coordinator: ()) {
        guard let host = nsView as? RotatedLayerHostView, host.content.superlayer === host.layer else { return }
        host.content.removeFromSuperlayer()
    }
}
#endif
