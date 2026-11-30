#if os(iOS)
import QuartzCore
import SwiftUI
import UIKit

/// UIKit twin of the Mac `RotatedLayerHostView` (#294): one content layer, aspect-fit, turned clockwise by `degrees`
/// (multiples of 90; others snap), always at once. The surface passes 0 (the device group turns the device).
final class RotatedLayerHostView: UIView {
    let content: CALayer
    var degrees = 0 {
        didSet { if degrees != oldValue { setNeedsLayout() } }
    }

    init(content: CALayer) {
        self.content = content
        super.init(frame: .zero)
        clipsToBounds = true
        isUserInteractionEnabled = false
        layer.addSublayer(content)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let turns = Self.quarterTurns(degrees)
        let size = bounds.size
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        content.setAffineTransform(.identity)
        content.bounds = CGRect(origin: .zero, size: turns.isMultiple(of: 2) ? size : CGSize(width: size.height, height: size.width))
        content.position = CGPoint(x: bounds.midX, y: bounds.midY)
        // UIKit layers are y-down: a positive angle turns clockwise on screen.
        content.setAffineTransform(CGAffineTransform(rotationAngle: CGFloat(turns) * .pi / 2))
        CATransaction.commit()
    }

    /// 0...3 clockwise quarter turns for any degree value.
    static func quarterTurns(_ degrees: Int) -> Int {
        let normalized = ((degrees % 360) + 360) % 360
        return ((normalized + 45) / 90) % 4
    }
}

/// Lane video: the decoder's display layer, aspect-fit, turned by `orientationDegrees` (the surface passes 0).
public struct SimulatorVideoView: UIViewRepresentable {
    private let decoder: LaneDecoder
    private let orientationDegrees: Int

    public init(decoder: LaneDecoder, orientationDegrees: Int = 0) {
        self.decoder = decoder
        self.orientationDegrees = orientationDegrees
    }

    public func makeUIView(context: Context) -> UIView {
        let view = RotatedLayerHostView(content: decoder.displayLayer)
        view.degrees = orientationDegrees
        return view
    }

    public func updateUIView(_ uiView: UIView, context: Context) {
        (uiView as? RotatedLayerHostView)?.degrees = orientationDegrees
    }
}

/// The lane's second layer for a foldable's moving half (Mac `SimulatorVideoMirrorView`'s rules: mirroring stays on
/// for the decoder's life; a leaving view takes the layer out only while it still holds it).
struct SimulatorVideoMirrorView: UIViewRepresentable {
    let decoder: LaneDecoder

    func makeUIView(context: Context) -> UIView {
        decoder.setMirroring(true)
        return RotatedLayerHostView(content: decoder.mirrorLayer)
    }

    func updateUIView(_ uiView: UIView, context: Context) {}

    static func dismantleUIView(_ uiView: UIView, coordinator: ()) {
        guard let host = uiView as? RotatedLayerHostView, host.content.superlayer === host.layer else { return }
        host.content.removeFromSuperlayer()
    }
}
#endif
