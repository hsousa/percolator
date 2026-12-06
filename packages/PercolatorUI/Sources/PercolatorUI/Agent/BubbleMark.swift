import QuartzCore

/// The activity row's rising bubbles (#654), shared by the AppKit and UIKit hosts (`BubbleMark+macOS`/`+iOS`): one
/// `CAShapeLayer` per `BubbleSchedule` lane, each looping its lane's frames in a repeating Core Animation group, so the
/// bubbles rise on the render server and the main thread does nothing per frame or per bubble. It starts mid-flow (a
/// trip in), as if it had been bubbling. Under Reduce Motion: `BubbleSchedule.still`, three bubbles at rest.
@MainActor
final class BubbleMark {
    static let animationKey = "percolator.bubbles"

    let layer = CALayer()
    private let bubbles: [CAShapeLayer]
    private let schedule: BubbleSchedule
    /// The last `update`'s Reduce Motion; nil before the first (nothing to resume).
    private var reduceMotion: Bool?
    /// Points per schedule unit, from the last layout.
    private var unit: CGFloat = 0

    init(schedule: BubbleSchedule = BubbleMark.randomSchedule()) {
        self.schedule = schedule
        bubbles = (0..<BubbleSchedule.lanes).map { _ in CAShapeLayer() }
        // The schedule's y points down: so does the layer on both platforms.
        #if os(macOS)
        layer.isGeometryFlipped = true
        #endif
        for bubble in bubbles {
            bubble.opacity = 0
            layer.addSublayer(bubble)
        }
    }

    static func randomSchedule() -> BubbleSchedule {
        var random = SystemRandomNumberGenerator()
        return BubbleSchedule(using: &random)
    }

    /// The bubbles' colour (the last `update`'s).
    var color: CGColor? { bubbles.first?.fillColor }

    /// Whether the bubbles rise now (false under Reduce Motion or before the first `update`).
    var isAnimating: Bool { bubbles.contains { $0.animation(forKey: Self.animationKey) != nil } }

    /// Applies colour and motion. Leaves running bubbles alone (re-adding them would restart the flow).
    func update(color: CGColor, reduceMotion: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        for bubble in bubbles where bubble.fillColor != color { bubble.fillColor = color }
        let changed = self.reduceMotion != reduceMotion
        self.reduceMotion = reduceMotion
        applyMotion(restart: changed)
    }

    /// Re-applies the last `update` (a host calls it on entering a window: the system may have stripped the animations).
    func resume() {
        guard reduceMotion != nil else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        applyMotion(restart: false)
    }

    /// Fits the bubbles to `bounds` (the host's) at `scale` (the screen's, so the circles stay sharp).
    func layout(in bounds: CGRect, scale: CGFloat) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if scale > 0 {
            layer.contentsScale = scale
            bubbles.forEach { $0.contentsScale = scale }
        }
        let unit = min(bounds.width, bounds.height) / BubbleSchedule.box
        guard layer.frame != bounds || unit != self.unit else { return }
        layer.frame = bounds
        self.unit = unit
        let side = 2 * BubbleSchedule.radius.upperBound * unit
        for bubble in bubbles {
            bubble.bounds = CGRect(x: 0, y: 0, width: side, height: side)
            bubble.path = CGPath(ellipseIn: bubble.bounds, transform: nil)
        }
        // The loops are in points: a new size takes new ones.
        applyMotion(restart: true)
    }

    private func applyMotion(restart: Bool) {
        guard let reduceMotion, unit > 0 else { return }
        if reduceMotion {
            for (index, bubble) in bubbles.enumerated() {
                bubble.removeAnimation(forKey: Self.animationKey)
                guard index < BubbleSchedule.still.count else {
                    bubble.opacity = 0
                    continue
                }
                let still = BubbleSchedule.still[index]
                bubble.position = CGPoint(x: still.x * unit, y: still.y * unit)
                bubble.transform = CATransform3DMakeScale(still.radius / BubbleSchedule.radius.upperBound,
                                                          still.radius / BubbleSchedule.radius.upperBound, 1)
                bubble.opacity = 1
            }
            return
        }
        guard restart || !isAnimating else { return }
        // A trip ago, so bubbles are already on their way up.
        let base = layer.convertTime(CACurrentMediaTime(), from: nil) - BubbleSchedule.trip
        for (lane, bubble) in bubbles.enumerated() {
            bubble.removeAnimation(forKey: Self.animationKey)
            bubble.opacity = 0
            bubble.transform = CATransform3DIdentity
            guard let first = schedule.lane(lane).first else { continue }
            let group = loop(schedule.frames(lane: lane))
            group.beginTime = base + first.start
            bubble.add(group, forKey: Self.animationKey)
        }
    }

    private func loop(_ frames: [BubbleSchedule.Frame]) -> CAAnimationGroup {
        func keyframes(_ keyPath: String, _ value: (BubbleSchedule.Frame) -> Double) -> CAKeyframeAnimation {
            let animation = CAKeyframeAnimation(keyPath: keyPath)
            animation.values = frames.map { value($0) as NSNumber }
            animation.keyTimes = frames.map { $0.time as NSNumber }
            animation.calculationMode = .linear
            return animation
        }
        let unit = Double(self.unit)
        let group = CAAnimationGroup()
        group.animations = [
            keyframes("position.x") { $0.x * unit },
            keyframes("position.y") { $0.y * unit },
            keyframes("transform.scale") { $0.scale },
            keyframes("opacity") { $0.opacity },
        ]
        group.duration = schedule.cycle
        group.repeatCount = .infinity
        // Kept while the app is in the background or the host leaves its window (a reused cell).
        group.isRemovedOnCompletion = false
        return group
    }
}
