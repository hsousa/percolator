import QuartzCore

/// A sent prompt's entrance (#856): the bubble rises from the composer edge, offset y 80 → 0 and scale 0.6 → 1
/// anchored bottom-trailing, plus opacity, on a spring (response ≈ 0.42 s, damping fraction ≈ 0.72). Pure numbers and
/// the transform they make; the cell plays it. Rows above never move; removal is immediate.
enum PromptSpring {
    /// The prompt drawn as being sent landed with these rows: it already sprang in, so its row takes its place without
    /// springing again.
    static func landsSent(from old: some Collection<TranscriptRow>, to new: some Collection<TranscriptRow>) -> Bool {
        func isSending(_ row: TranscriptRow) -> Bool { if case .sending = row { true } else { false } }
        return old.contains(where: isSending) && !new.contains(where: isSending)
    }

    static let offset = 80.0
    static let scale = 0.6
    static let response = 0.42
    static let dampingFraction = 0.72

    /// Unit-mass spring constants for `response` (the period of the undamped motion) and `dampingFraction`.
    static var stiffness: Double { pow(2 * .pi / response, 2) }
    static var damping: Double { 2 * dampingFraction * sqrt(stiffness) }

    /// The transform the bubble starts from: scaled by `scale` about the bottom-trailing corner of `bounds`, then moved
    /// `offset` toward the composer (down on screen). `flipped`: the layer's y grows downward.
    static func start(bounds: CGRect, flipped: Bool) -> CATransform3D {
        let anchor = CGPoint(x: bounds.maxX, y: flipped ? bounds.maxY : bounds.minY)
        var transform = CATransform3DMakeTranslation(-anchor.x, -anchor.y, 0)
        transform = CATransform3DConcat(transform, CATransform3DMakeScale(scale, scale, 1))
        return CATransform3DConcat(transform, CATransform3DMakeTranslation(anchor.x, anchor.y + (flipped ? offset : -offset), 0))
    }

    /// The same for a layer of `size` whose transform acts about `anchorPoint` (unit coordinates: an AppKit
    /// layer-backed view's is the origin, a UIKit view's the centre, #987).
    static func start(size: CGSize, anchorPoint: CGPoint, flipped: Bool) -> CATransform3D {
        start(bounds: CGRect(x: -anchorPoint.x * size.width, y: -anchorPoint.y * size.height, width: size.width, height: size.height),
              flipped: flipped)
    }

    static let animationKey = "promptSpring"

    /// The group of transform and opacity springs to add to the cell's layer.
    static func animation(bounds: CGRect, flipped: Bool) -> CAAnimationGroup {
        animation(from: start(bounds: bounds, flipped: flipped))
    }

    /// The springs from `start` (`start(bounds:flipped:)` or `start(size:anchorPoint:flipped:)`) to rest.
    static func animation(from start: CATransform3D) -> CAAnimationGroup {
        func spring(_ keyPath: String, from: Any, to: Any) -> CASpringAnimation {
            let spring = CASpringAnimation(keyPath: keyPath)
            spring.mass = 1
            spring.stiffness = stiffness
            spring.damping = damping
            spring.fromValue = from
            spring.toValue = to
            spring.duration = spring.settlingDuration
            return spring
        }
        let transform = spring("transform", from: NSValue(caTransform3D: start),
                               to: NSValue(caTransform3D: CATransform3DIdentity))
        let opacity = spring("opacity", from: 0.0, to: 1.0)
        let group = CAAnimationGroup()
        group.animations = [transform, opacity]
        group.duration = max(transform.duration, opacity.duration)
        return group
    }
}
