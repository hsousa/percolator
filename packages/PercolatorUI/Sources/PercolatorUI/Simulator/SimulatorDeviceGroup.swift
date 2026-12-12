import CoreGraphics
import Foundation
import PercolatorProtocol

/// The whole device as ONE group (#349, pure, AppKit-free): black backing, picture, bezel and frame PNG are laid out
/// UPRIGHT (orientation 0, the unrotated portrait framebuffer) at a size that never depends on the orientation, then
/// the group is turned and scaled as a unit (SwiftUI `rotationEffect` + `scaleEffect` about its centre, centred in
/// `available`). A rotation therefore never changes an AppKit frame (SwiftUI can't ease those): only the transform
/// animates. The touch layer is NOT in the group (AppKit hit-tests ignore SwiftUI transforms): it sits at the drawn
/// screen rect (`SimulatorHitMap`, #292: `displayed(upright.screen)` zoomed), which unzoomed equals
/// `SimulatorFrameLayout.make` with the real degrees (`SimulatorSurfaceModel.screenLayout`, pinned by tests).
struct SimulatorDeviceGroup: Equatable {
    /// The upright layout with `body` at the origin (the group's own coordinates; `body.size` = the group's size).
    var upright: SimulatorFrameLayout
    /// The displayed orientation the group turns to (clockwise; 0 for the unframed placeholder without a picture size).
    var degrees: Int
    /// The area the group is centred and fitted in.
    var available: CGSize

    /// `layout` (an upright layout in any coordinates) moved so its body starts at the origin.
    init(upright layout: SimulatorFrameLayout, degrees: Int, available: CGSize) {
        var moved = layout
        let origin = layout.body.origin
        moved.body = layout.body.offsetBy(dx: -origin.x, dy: -origin.y)
        moved.screen = layout.screen.offsetBy(dx: -origin.x, dy: -origin.y)
        moved.buttons = layout.buttons.map { .init(button: $0.button, rect: $0.rect.offsetBy(dx: -origin.x, dy: -origin.y)) }
        upright = moved
        self.degrees = degrees
        self.available = available
    }

    /// How much the group is scaled to fit `available` once turned.
    var scale: CGFloat { Self.scale(body: upright.body.size, degrees: degrees, available: available) }

    /// The square the upright device is fitted in: side = the larger of `available`'s sides, so the upright size is
    /// the same whatever the orientation and the group only ever shrinks to fit (`scale` <= 1). Unusable → `.zero`.
    static func uprightArea(_ available: CGSize) -> CGSize {
        guard isUsable(available) else { return .zero }
        let side = max(available.width, available.height)
        return CGSize(width: side, height: side)
    }

    /// The group's scale: the upright `body` turned by `degrees` (90/270 swap its sides) fitted in `available`.
    /// Degenerate sizes (zero, negative, non-finite) → 1.
    static func scale(body: CGSize, degrees: Int, available: CGSize) -> CGFloat {
        guard isUsable(body), isUsable(available) else { return 1 }
        let turns = SimulatorInputMapping.quarterTurns(degrees)
        let turned = turns.isMultiple(of: 2) ? body : CGSize(width: body.height, height: body.width)
        let scale = min(available.width / turned.width, available.height / turned.height)
        return scale.isFinite && scale > 0 ? scale : 1
    }

    /// Where `rect` (upright, group coordinates) is shown in `available` once the group is turned by `degrees`
    /// (snapped to quarter turns) and scaled by `scale` about its centre, the centre placed at `available`'s.
    func displayed(_ rect: CGRect) -> CGRect {
        let scale = scale
        let centre = CGPoint(x: upright.body.width / 2, y: upright.body.height / 2)
        let target = CGPoint(x: available.width / 2, y: available.height / 2)
        let turns = SimulatorInputMapping.quarterTurns(degrees)
        let corners = [CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.maxY)].map { point -> CGPoint in
            let dx = point.x - centre.x, dy = point.y - centre.y
            // Clockwise on screen (y down): a quarter turn takes right (1, 0) to down (0, 1).
            let turned: CGPoint = switch turns {
            case 1: CGPoint(x: -dy, y: dx)
            case 2: CGPoint(x: -dx, y: -dy)
            case 3: CGPoint(x: dy, y: -dx)
            default: CGPoint(x: dx, y: dy)
            }
            return CGPoint(x: target.x + turned.x * scale, y: target.y + turned.y * scale)
        }
        return CGRect(x: min(corners[0].x, corners[1].x), y: min(corners[0].y, corners[1].y),
                      width: abs(corners[0].x - corners[1].x), height: abs(corners[0].y - corners[1].y))
    }

    private static func isUsable(_ size: CGSize) -> Bool {
        size.width.isFinite && size.height.isFinite && size.width > 0 && size.height > 0
    }
}

extension SimulatorSurfaceModel {
    /// The device group the surface draws (#349): the upright frame layout (orientation 0, fitted in
    /// `SimulatorDeviceGroup.uprightArea`) turned to `pictureDegrees`; without a usable picture size the whole
    /// `available` area unframed, unturned (as `screenLayout`). Touch and keyboard focus sit at the drawn screen rect
    /// (`SimulatorSurfaceScene.hitMap`).
    static func deviceGroup(device: SimulatorDevice?, deviceState: SimulatorDeviceState?, attachment: SimulatorAttached?,
                            available: CGSize, showsFrame: Bool) -> SimulatorDeviceGroup {
        let upright = frameLayout(device: device, deviceState: deviceState, attachment: attachment,
                                  available: SimulatorDeviceGroup.uprightArea(available), showsFrame: showsFrame,
                                  orientationDegrees: 0)
        guard upright != .zero else {
            return SimulatorDeviceGroup(upright: .unframed(available: available), degrees: 0, available: available)
        }
        return SimulatorDeviceGroup(upright: upright, degrees: pictureDegrees(deviceState), available: available)
    }
}
