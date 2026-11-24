import QuartzCore

/// The compacting card's indeterminate bar (#910), shared by the AppKit and UIKit hosts: a rounded track with a thumb
/// sliding across it on a repeating Core Animation, so the render server animates and the main thread does nothing per
/// frame (as `GlyphSpinnerArc`). Claude reports no progress, so there is never a determinate fill. Under Reduce Motion the
/// thumb stands still at the track's start.
@MainActor
final class CompactionBarLayers {
    static let animationKey = "percolator.compaction.slide"
    /// The thumb's share of the track.
    static let thumbFraction: CGFloat = 0.35
    /// One pass of the thumb.
    static let period: CFTimeInterval = 1.4

    /// The track; clips the thumb to its rounded ends.
    let layer = CALayer()
    private let thumb = CALayer()
    private var reduceMotion: Bool?
    /// The track width the running animation was made for: a resize re-makes it.
    private var animatedWidth: CGFloat = 0

    init() {
        layer.masksToBounds = true
        layer.addSublayer(thumb)
    }

    /// True while the thumb slides.
    var isSliding: Bool { thumb.animation(forKey: Self.animationKey) != nil }

    func update(trackColor: CGColor, thumbColor: CGColor, reduceMotion: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        layer.backgroundColor = trackColor
        thumb.backgroundColor = thumbColor
        self.reduceMotion = reduceMotion
        applyMotion(reduceMotion: reduceMotion)
    }

    /// Re-applies the last `update` (a host calls it on entering a window: the system may have stripped the animation).
    func resume() {
        guard let reduceMotion else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        applyMotion(reduceMotion: reduceMotion)
    }

    /// Fits the track to `bounds` (the host's) at `scale` (the screen's).
    func layout(in bounds: CGRect, scale: CGFloat) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if scale > 0 {
            layer.contentsScale = scale
            thumb.contentsScale = scale
        }
        layer.frame = bounds
        layer.cornerRadius = bounds.height / 2
        thumb.frame = CGRect(x: 0, y: 0, width: bounds.width * Self.thumbFraction, height: bounds.height)
        if let reduceMotion { applyMotion(reduceMotion: reduceMotion) }
    }

    private func applyMotion(reduceMotion: Bool) {
        let width = layer.bounds.width
        if reduceMotion || width <= 0 {
            thumb.removeAnimation(forKey: Self.animationKey)
            animatedWidth = 0
            return
        }
        guard !isSliding || animatedWidth != width else { return }
        thumb.removeAnimation(forKey: Self.animationKey)
        let slide = CABasicAnimation(keyPath: "transform.translation.x")
        slide.fromValue = -thumb.bounds.width
        slide.toValue = width
        slide.duration = Self.period
        slide.repeatCount = .infinity
        slide.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        // Kept while the app is in the background or the host leaves its window (a reused cell).
        slide.isRemovedOnCompletion = false
        thumb.add(slide, forKey: Self.animationKey)
        animatedWidth = width
    }
}
