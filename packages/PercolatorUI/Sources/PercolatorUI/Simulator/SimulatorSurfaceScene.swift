import CoreGraphics
import Foundation
import PercolatorProtocol

/// Everything the surface's picture area lays out (#292), pure: the device group for the DRAWN screen (a foldable's
/// fold drawing, `SimulatorFold.drawnState`), its fold look, whether the drawn screen still waits to be lit, the touch
/// mapping (zoom + turn + fold), the body at fit (what zoom clamps to) and the Actual Size scale.
struct SimulatorSurfaceScene: Equatable {
    /// The device state as drawn (`SimulatorFold.drawnState`: the drawn screen's frame and turn).
    var deviceState: SimulatorDeviceState?
    var group: SimulatorDeviceGroup
    /// The inner screen's fold (both halves drawn); nil for the cover, a phone, or nothing drawn yet.
    var fold: SimulatorFoldLook?
    var pending: Bool
    var hitMap: SimulatorHitMap
    /// The device body at fit, in the area's coordinates.
    var content: CGRect
    /// `SimulatorZoom.actualSizeScale` for the drawn screen; nil without a picture size.
    var actualSizeScale: CGFloat?
}

extension SimulatorSurfaceModel {
    /// `drawn`: what the fold driver draws (nil: nothing yet, or not a foldable: the device state as is).
    /// `knownDegrees`: each screen's turn when last lit (`SimulatorFold.remember`), for a drawn screen not lit yet.
    static func scene(device: SimulatorDevice?, deviceState: SimulatorDeviceState?, attachment: SimulatorAttached?,
                      drawn: SimulatorFold.Drawn?, zoom: SimulatorZoom, available: CGSize, showsFrame: Bool,
                      displayScale: CGFloat, knownDegrees: [SimulatorFrameScreen: Int] = [:]) -> SimulatorSurfaceScene {
        let foldable = deviceState?.foldable == true
        let screen = foldable ? drawn?.screen : nil
        let (state, sized) = screen.map { SimulatorFold.drawnState(deviceState, attachment: attachment, screen: $0, known: knownDegrees) }
            ?? (deviceState, attachment)
        let group = deviceGroup(device: device, deviceState: state, attachment: sized, available: available, showsFrame: showsFrame)
        let pending = screen.map { SimulatorFold.isPending(deviceState, drawn: $0) } ?? false

        var fold: SimulatorFoldLook?
        if let drawn, screen == .inner, let geometry = SimulatorFold.Geometry(group.upright, degrees: group.degrees) {
            let (coverState, coverSized) = SimulatorFold.drawnState(deviceState, attachment: attachment, screen: .cover,
                                                                    known: knownDegrees)
            let cover = deviceGroup(device: device, deviceState: coverState, attachment: coverSized, available: available,
                                    showsFrame: showsFrame)
            let closedScale = SimulatorFold.closedScale(geometry: geometry, innerScale: group.scale,
                                                        coverBody: cover.upright.body.size, coverScale: cover.scale)
            fold = SimulatorFoldLook(geometry: geometry, bend: drawn.bend, closedScale: closedScale)
        }
        let hitFold = fold.flatMap { $0.bend > 0 ? SimulatorHitMap.Fold(geometry: $0.geometry, bend: $0.bend) : nil }

        var actual: CGFloat?
        // While pending the size is the drawn screen's frame opening (aspect only): no pixel count to match.
        if !pending, let sized, sized.width > 0, sized.height > 0 {
            let odd = !SimulatorInputMapping.quarterTurns(group.degrees).isMultiple(of: 2)
            let pixels = odd ? CGSize(width: sized.height, height: sized.width) : CGSize(width: sized.width, height: sized.height)
            actual = SimulatorZoom.actualSizeScale(screenAtFit: group.displayed(group.upright.screen).size, pixels: pixels,
                                                   displayScale: displayScale)
        }
        return SimulatorSurfaceScene(
            deviceState: state, group: group, fold: fold, pending: pending,
            hitMap: SimulatorHitMap(group: group, zoom: zoom, area: available, fold: hitFold),
            content: group.displayed(group.upright.body), actualSizeScale: actual)
    }
}

extension SimulatorSurfaceModel {
    /// The frame buttons to offer (#1371): the hit map's, but only while the frame image they sit on is what is drawn
    /// (`drawnImage`, the id `SimulatorFramedScreen` reports); loading, failed (stand-in bezel) or another frame's image -> none.
    static func frameButtons(scene: SimulatorSurfaceScene, drawnImage: String?) -> [SimulatorFrameLayout.Button] {
        guard let drawnImage, drawnImage == scene.group.upright.activeFrameID else { return [] }
        return scene.hitMap.buttons
    }
}
