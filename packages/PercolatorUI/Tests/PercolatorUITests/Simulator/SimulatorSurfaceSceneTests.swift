import CoreGraphics
import Foundation
import PercolatorProtocol
import Testing

@testable import PercolatorUI

@Suite("SimulatorSurfaceScene", .timeLimit(.minutes(1)))
struct SimulatorSurfaceSceneTests {
    private static let area = CGSize(width: 800, height: 600)
    private static let device = SimulatorDevice(udid: "u", name: "iPhone Duo", runtime: "iOS 27.1", state: .booted, isAvailable: true)
    // A portrait inner opening (as the real Duo's 2007 x 2853): the hinge is horizontal in upright coordinates.
    private static let inner = SimulatorFrame(
        id: "inner", screen: .inner, imageWidth: 620, imageHeight: 880,
        screenRect: .init(x: 20, y: 20, width: 580, height: 840), screenCornerRadius: 20)
    private static let frames = [SimulatorFrameLayoutTests.cover, inner]

    private static func duo(hinge: Double, lit: SimulatorFrameScreen, degrees: Int = 270) -> SimulatorDeviceState {
        SimulatorDeviceState(udid: "u", status: .running, orientationDegrees: degrees, foldable: true, hinge: hinge,
                             frames: frames, litScreen: lit)
    }

    private static func attachment(_ screen: SimulatorFrameScreen) -> SimulatorAttached {
        let size = screen == .inner ? CGSize(width: 580, height: 840) : SimulatorFrameLayoutTests.coverPixels
        return SimulatorAttached(udid: "u", streamID: 1, width: Int(size.width), height: Int(size.height),
                                 orientationDegrees: 0, ringName: "/r")
    }

    private static func scene(_ state: SimulatorDeviceState?, attachment: SimulatorAttached?, drawn: SimulatorFold.Drawn?,
                              zoom: SimulatorZoom = .fit, showsFrame: Bool = true) -> SimulatorSurfaceScene {
        SimulatorSurfaceModel.scene(device: device, deviceState: state, attachment: attachment, drawn: drawn, zoom: zoom,
                                    available: area, showsFrame: showsFrame, displayScale: 2)
    }

    @Test func aPhoneHasNoFoldWhateverIsDrawn() {
        let phone = SimulatorDeviceState(udid: "u", status: .running, frames: [SimulatorFrameLayoutTests.phone])
        let attached = SimulatorAttached(udid: "u", streamID: 1, width: 1080, height: 2340, orientationDegrees: 0, ringName: "/r")
        let scene = Self.scene(phone, attachment: attached, drawn: SimulatorFold.Drawn(screen: .inner, bend: 30))
        #expect(scene.fold == nil)
        #expect(!scene.pending)
        #expect(scene.hitMap.fold == nil)
        #expect(scene.group == SimulatorSurfaceModel.deviceGroup(device: Self.device, deviceState: phone, attachment: attached,
                                                                 available: Self.area, showsFrame: true))
    }

    /// Open and lit: the inner frame drawn with its fold at the drawn bend; the touch maps through it.
    @Test func theInnerScreenIsDrawnWithItsFold() throws {
        let state = Self.duo(hinge: 90, lit: .inner)
        let scene = Self.scene(state, attachment: Self.attachment(.inner), drawn: SimulatorFold.Drawn(screen: .inner, bend: 30))
        let fold = try #require(scene.fold)
        #expect(scene.group.upright.activeFrameID == "inner")
        #expect(fold.bend == 30)
        #expect(fold.geometry == SimulatorFold.Geometry(scene.group.upright, degrees: scene.group.degrees))
        #expect(fold.geometry.axis == .horizontal)
        #expect(fold.closedScale > 0)
        #expect(scene.hitMap.fold == SimulatorHitMap.Fold(geometry: fold.geometry, bend: 30))
        #expect(!scene.pending)
    }

    @Test func flatTheTouchNeedsNoFold() {
        let scene = Self.scene(Self.duo(hinge: 180, lit: .inner), attachment: Self.attachment(.inner),
                               drawn: SimulatorFold.Drawn(screen: .inner, bend: 0))
        #expect(scene.fold != nil, "both halves stay drawn so a bend eases from flat")
        #expect(scene.hitMap.fold == nil)
    }

    /// Closed but the worker still lights the inner screen: the cover frame is drawn, pending, at the cover's turn.
    @Test func theCoverDrawnBeforeItIsLitIsPending() {
        let state = Self.duo(hinge: 0, lit: .inner, degrees: 270)
        let scene = Self.scene(state, attachment: Self.attachment(.inner), drawn: SimulatorFold.Drawn(screen: .cover, bend: 180))
        #expect(scene.fold == nil)
        #expect(scene.pending)
        #expect(scene.group.upright.activeFrameID == "cover")
        #expect(scene.group.degrees == 0)
        #expect(scene.deviceState?.litScreen == .cover)
        #expect(scene.actualSizeScale == nil, "the lit screen's pixels aren't the drawn one's")
    }

    /// Mid-close the worker already lights the cover: the swinging inner screen keeps the turn it was last lit at.
    @Test func theSwingingInnerScreenKeepsItsLastTurn() {
        let state = Self.duo(hinge: 0, lit: .cover, degrees: 0)
        let scene = SimulatorSurfaceModel.scene(
            device: Self.device, deviceState: state, attachment: Self.attachment(.cover),
            drawn: SimulatorFold.Drawn(screen: .inner, bend: 120), zoom: .fit, available: Self.area, showsFrame: true,
            displayScale: 2, knownDegrees: [.inner: 0, .cover: 0])
        #expect(scene.group.degrees == 0)
        #expect(scene.pending)
        #expect(scene.fold?.bend == 120)
    }

    /// The closed stack ends as large as the cover is drawn: the closing scale is the cover group's against the
    /// stationary half's.
    @Test func theClosedScaleIsTheCoversSize() throws {
        let state = Self.duo(hinge: 180, lit: .inner)
        let scene = Self.scene(state, attachment: Self.attachment(.inner), drawn: SimulatorFold.Drawn(screen: .inner, bend: 0))
        let fold = try #require(scene.fold)
        let (coverState, coverAttachment) = SimulatorFold.drawnState(state, attachment: Self.attachment(.inner), screen: .cover)
        let cover = SimulatorSurfaceModel.deviceGroup(device: Self.device, deviceState: coverState, attachment: coverAttachment,
                                                      available: Self.area, showsFrame: true)
        let expected = SimulatorFold.closedScale(geometry: fold.geometry, innerScale: scene.group.scale,
                                                 coverBody: cover.upright.body.size, coverScale: cover.scale)
        #expect(abs(fold.closedScale - expected) < 1e-9)
    }

    @Test func zoomIsInTheHitMapAndTheContentIsTheBodyAtFit() {
        let state = Self.duo(hinge: 180, lit: .inner)
        let flat = Self.scene(state, attachment: Self.attachment(.inner), drawn: SimulatorFold.Drawn(screen: .inner, bend: 0))
        #expect(flat.content == flat.group.displayed(flat.group.upright.body))
        let zoom = SimulatorZoom.fit.zoomed(to: 2, anchor: CGPoint(x: 400, y: 300), content: flat.content, area: Self.area)
        let zoomed = Self.scene(state, attachment: Self.attachment(.inner), drawn: SimulatorFold.Drawn(screen: .inner, bend: 0), zoom: zoom)
        #expect(zoomed.hitMap.zoom == zoom)
        #expect(zoomed.content == flat.content, "content is at fit whatever the zoom")
    }

    /// Actual size: the drawn screen's pixels (turned to the displayed orientation) one per screen pixel.
    @Test func actualSizeUsesTheDisplayedPixels() throws {
        let state = Self.duo(hinge: 180, lit: .inner, degrees: 270)
        let scene = Self.scene(state, attachment: Self.attachment(.inner), drawn: SimulatorFold.Drawn(screen: .inner, bend: 0))
        let screen = scene.group.displayed(scene.group.upright.screen)
        let expected = try #require(SimulatorZoom.actualSizeScale(screenAtFit: screen.size, pixels: CGSize(width: 840, height: 580),
                                                                  displayScale: 2))
        #expect(abs(try #require(scene.actualSizeScale) - expected) < 1e-9)
        #expect(Self.scene(state, attachment: nil, drawn: nil).actualSizeScale == nil)
    }
}
