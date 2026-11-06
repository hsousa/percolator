import CoreGraphics
import PercolatorProtocol

/// View point → touch coordinates for the simulator picture (#290), pure and AppKit-free (iOS reuses it).
public enum SimulatorInputMapping {
    /// The displayed picture's rect inside `viewSize` (aspect fit of `pixelSize` turned by `orientationDegrees`: 90/270
    /// swap width/height). `.zero` when either size is empty.
    public static func contentRect(viewSize: CGSize, pixelSize: CGSize, orientationDegrees: Int) -> CGRect {
        let turned = quarterTurns(orientationDegrees).isMultiple(of: 2)
            ? pixelSize : CGSize(width: pixelSize.height, height: pixelSize.width)
        guard turned.width > 0, turned.height > 0, viewSize.width > 0, viewSize.height > 0 else { return .zero }
        let scale = min(viewSize.width / turned.width, viewSize.height / turned.height)
        let size = CGSize(width: turned.width * scale, height: turned.height * scale)
        return CGRect(x: (viewSize.width - size.width) / 2, y: (viewSize.height - size.height) / 2,
                      width: size.width, height: size.height)
    }

    /// A view point (origin top-left) → normalised 0…1 in the DISPLAYED orientation; nil outside the picture (letterbox).
    /// The worker maps displayed → HID space itself, so no inverse rotation here: the view already shows the rotated picture.
    public static func normalized(_ point: CGPoint, viewSize: CGSize, pixelSize: CGSize, orientationDegrees: Int) -> CGPoint? {
        let rect = contentRect(viewSize: viewSize, pixelSize: pixelSize, orientationDegrees: orientationDegrees)
        guard !rect.isEmpty, (rect.minX...rect.maxX).contains(point.x), (rect.minY...rect.maxY).contains(point.y) else { return nil }
        return CGPoint(x: unit((point.x - rect.minX) / rect.width), y: unit((point.y - rect.minY) / rect.height))
    }

    /// Clamp a drag that leaves the picture to its edge (a drag keeps its finger down until mouse up).
    public static func clamped(_ point: CGPoint, viewSize: CGSize, pixelSize: CGSize, orientationDegrees: Int) -> CGPoint {
        let rect = contentRect(viewSize: viewSize, pixelSize: pixelSize, orientationDegrees: orientationDegrees)
        return CGPoint(x: min(max(point.x, rect.minX), rect.maxX), y: min(max(point.y, rect.minY), rect.maxY))
    }

    /// 0…3 clockwise quarter turns for any degree value (the picture views' rule).
    static func quarterTurns(_ degrees: Int) -> Int {
        let normalized = ((degrees % 360) + 360) % 360
        return ((normalized + 45) / 90) % 4
    }

    static func unit(_ value: CGFloat) -> CGFloat { min(max(value, 0), 1) }
}

/// Scroll wheel / trackpad scroll → one touch drag: first event with a delta = `down` at the pointer, each delta a
/// `move` (content follows the fingers: point += delta in normalised units), `up` after `idle` with no scroll or on a
/// phase end. The drag opens only once the travel adds up to `openThreshold` (a lone `down` + idle `up`, or one with a
/// tiny move, would be a tap).
public struct SimulatorScrollDrag: Sendable {
    public static let idle: Duration = .milliseconds(150)
    /// View points → normalised via the content rect size.
    public static let scale: Double = 1.0
    /// Normalised travel (largest axis) a scroll must add up to before its drag opens: 2 % of the picture (~17 pt on a
    /// phone, past iOS's tap slop), so one small wheel notch (10 pt) is never a down/up pair the device reads as a tap.
    public static let openThreshold: Double = 0.02

    /// The open drag's finger (normalised), nil when none.
    private var finger: CGPoint?
    /// Not yet open: where it would go down and the travel added up so far (normalised).
    private var pending: (start: CGPoint, travel: CGVector)?

    public init() {}

    public var isOpen: Bool { finger != nil }
    /// Open, or adding up travel toward opening (the host keeps its idle timer running for both).
    public var isActive: Bool { finger != nil || pending != nil }

    /// `start`: the pointer, normalised (used only to open a drag); `delta`: view points; `contentSize`: the picture's
    /// displayed size; `ended`: the gesture's last event.
    public mutating func scroll(at start: CGPoint, delta: CGVector, contentSize: CGSize, ended: Bool) -> [SimulatorTouch] {
        var touches: [SimulatorTouch] = []
        let moves = delta != .zero && contentSize.width > 0 && contentSize.height > 0
        let step = moves
            ? CGVector(dx: delta.dx * Self.scale / contentSize.width, dy: delta.dy * Self.scale / contentSize.height) : .zero
        if let current = finger {
            if moves { touches.append(move(from: current, by: step)) }
        } else if moves {
            let origin = pending?.start ?? CGPoint(x: SimulatorInputMapping.unit(start.x), y: SimulatorInputMapping.unit(start.y))
            let travel = CGVector(dx: (pending?.travel.dx ?? 0) + step.dx, dy: (pending?.travel.dy ?? 0) + step.dy)
            if max(abs(travel.dx), abs(travel.dy)) >= Self.openThreshold {
                pending = nil
                finger = origin
                touches.append(Self.touch(.down, at: origin))
                touches.append(move(from: origin, by: travel))
            } else {
                pending = (origin, travel)
            }
        }
        if ended { touches += timeout() }
        return touches
    }

    /// The host calls it `idle` after the last scroll: lifts the open drag, if any; travel short of opening is dropped.
    public mutating func timeout() -> [SimulatorTouch] {
        pending = nil
        guard let current = finger else { return [] }
        finger = nil
        return [Self.touch(.up, at: current)]
    }

    private mutating func move(from current: CGPoint, by step: CGVector) -> SimulatorTouch {
        let next = CGPoint(x: SimulatorInputMapping.unit(current.x + step.dx), y: SimulatorInputMapping.unit(current.y + step.dy))
        finger = next
        return Self.touch(.move, at: next)
    }

    private static func touch(_ phase: SimulatorTouch.Phase, at point: CGPoint) -> SimulatorTouch {
        SimulatorTouch(phase: phase, x: Double(point.x), y: Double(point.y), pointer: 0)
    }
}
