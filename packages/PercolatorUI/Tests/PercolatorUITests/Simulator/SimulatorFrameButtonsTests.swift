import CoreGraphics
import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// The buttons drawn on a device frame (#1371): placed with the frame, turned with it, hit-tested in the pane.
@Suite(.timeLimit(.minutes(1)))
struct SimulatorFrameButtonsTests {
    // The layout tests' phone (PNG 400x820, opening 360x780 at 20,20) with power on the right, volume up on the left.
    static let lock = SimulatorFrameButton(button: .lock, rect: .init(x: 395, y: 200, width: 5, height: 80))
    static let volumeUp = SimulatorFrameButton(button: .volumeUp, rect: .init(x: 0, y: 150, width: 5, height: 40))
    static let phone: SimulatorFrame = {
        var frame = SimulatorFrameLayoutTests.phone
        frame.buttons = [lock, volumeUp]
        return frame
    }()

    static func layout(_ frame: SimulatorFrame = phone, degrees: Int = 0, available: CGSize, shows: Bool = true) -> SimulatorFrameLayout {
        SimulatorFrameLayout.make(
            frames: [frame], deviceName: "iPhone 17", foldable: false, hinge: nil, pixelSize: SimulatorFrameLayoutTests.phonePixels,
            orientationDegrees: degrees, available: available, showsFrame: shows)
    }

    @Test func buttonsScaleWithTheFit() {
        let layout = Self.layout(available: CGSize(width: 200, height: 410)) // scale 0.5
        #expect(layout.buttons == [
            .init(button: .lock, rect: CGRect(x: 197.5, y: 100, width: 2.5, height: 40)),
            .init(button: .volumeUp, rect: CGRect(x: 0, y: 75, width: 2.5, height: 20)),
        ])
    }

    /// Turned a quarter clockwise, the right edge's power button ends on the bottom edge, volume on the top.
    @Test func buttonsTurnWithTheFrame() {
        let layout = Self.layout(degrees: 90, available: CGSize(width: 820, height: 400)) // scale 1
        #expect(layout.buttons == [
            .init(button: .lock, rect: CGRect(x: 540, y: 395, width: 80, height: 5)),
            .init(button: .volumeUp, rect: CGRect(x: 630, y: 0, width: 40, height: 5)),
        ])
        let upsideDown = Self.layout(degrees: 180, available: CGSize(width: 400, height: 820))
        #expect(upsideDown.buttons.first == .init(button: .lock, rect: CGRect(x: 0, y: 540, width: 5, height: 80)))
    }

    /// Only the frame image has buttons: hidden frame, fallback bezel and an older daemon's frame give none.
    @Test func noFrameImageMeansNoButtons() {
        #expect(Self.layout(available: CGSize(width: 400, height: 820), shows: false).buttons.isEmpty)
        #expect(Self.layout(SimulatorFrameLayoutTests.phone, available: CGSize(width: 400, height: 820)).buttons.isEmpty)
        let fallback = SimulatorFrameLayout.make(
            frames: nil, deviceName: "iPhone 17", foldable: false, hinge: nil, pixelSize: SimulatorFrameLayoutTests.phonePixels,
            orientationDegrees: 0, available: CGSize(width: 400, height: 820), showsFrame: true)
        #expect(fallback.buttons.isEmpty)
    }

    /// A hostile rect (non-finite, empty, negative) never becomes a hit area.
    @Test func nonsenseRectsAreDropped() {
        var frame = Self.phone
        frame.buttons = [
            .init(button: .home, rect: .init(x: .nan, y: 0, width: 5, height: 5)),
            .init(button: .home, rect: .init(x: 0, y: 0, width: 0, height: 5)),
            .init(button: .home, rect: .init(x: 0, y: 0, width: 5, height: -5)),
            .init(button: .home, rect: .init(x: 0, y: 0, width: .infinity, height: 5)),
            Self.lock,
        ]
        #expect(Self.layout(frame, available: CGSize(width: 400, height: 820)).buttons.map(\.button) == [.lock])
    }

    // MARK: Hit map

    static let area = CGSize(width: 800, height: 600)
    static let device = SimulatorDevice(udid: "u", name: "iPhone 17", runtime: "iOS 27.1", state: .booted, isAvailable: true)
    static let attached = SimulatorAttached(udid: "u", streamID: 1, width: 1080, height: 2340, orientationDegrees: 0, ringName: "/r")

    static func scene(degrees: Int = 0, zoom: SimulatorZoom = .fit, showsFrame: Bool = true) -> SimulatorSurfaceScene {
        let state = SimulatorDeviceState(udid: "u", status: .running, orientationDegrees: degrees, frames: [phone])
        return SimulatorSurfaceModel.scene(device: device, deviceState: state, attachment: attached, drawn: nil, zoom: zoom,
                                           available: area, showsFrame: showsFrame, displayScale: 2)
    }

    /// The pane rects are the upright button rects through the group's turn and scale; a point inside one hits it, the
    /// screen and the bare bezel hit none.
    @Test(arguments: [0, 90, 180, 270])
    func theHitMapPlacesEachButtonWhereItIsDrawn(_ degrees: Int) throws {
        let scene = Self.scene(degrees: degrees)
        let upright = scene.group.upright.buttons
        #expect(upright.map(\.button) == [.lock, .volumeUp])
        #expect(scene.hitMap.buttons == upright.map { .init(button: $0.button, rect: scene.group.displayed($0.rect)) })
        let lock = try #require(scene.hitMap.buttons.first)
        #expect(scene.hitMap.button(at: CGPoint(x: lock.rect.midX, y: lock.rect.midY)) == .lock)
        let screen = scene.hitMap.screenRect
        #expect(scene.hitMap.button(at: CGPoint(x: screen.midX, y: screen.midY)) == nil)
        #expect(scene.hitMap.button(at: CGPoint(x: CGFloat.nan, y: 1)) == nil)
    }

    /// Zoomed, the buttons move with the picture; one panned out of the pane is left out (nothing clickable outside it).
    @Test func zoomMovesTheButtonsAndThePaneClipsThem() throws {
        let fit = Self.scene()
        let zoom = SimulatorZoom.fit.zoomed(to: 3, anchor: CGPoint(x: 400, y: 300), content: fit.content, area: Self.area)
        let zoomed = Self.scene(zoom: zoom)
        let pane = CGRect(origin: .zero, size: Self.area)
        for button in zoomed.hitMap.buttons {
            #expect(pane.contains(button.rect))
        }
        let all = zoomed.group.upright.buttons.map { zoom.apply(zoomed.group.displayed($0.rect), area: Self.area) }
        #expect(zoomed.hitMap.buttons.count == all.filter { !$0.intersection(pane).isEmpty }.count)
        #expect(zoomed.hitMap.buttons.count < 2, "zoomed 3x about the centre, the side buttons leave the pane")
    }

    /// While the inner screen of a foldable is drawn bent its halves tilt, and the flat rects no longer match what is
    /// drawn: no button is clickable; flat (open) or on the cover they are.
    @Test func aBentFoldHasNoClickableButtons() {
        var inner = SimulatorFrame(id: "inner", screen: .inner, imageWidth: 620, imageHeight: 880,
                                   screenRect: .init(x: 20, y: 20, width: 580, height: 840), screenCornerRadius: 20)
        inner.buttons = [.init(button: .lock, rect: .init(x: 615, y: 100, width: 5, height: 60))]
        var cover = SimulatorFrameLayoutTests.cover
        cover.buttons = [.init(button: .volumeDown, rect: .init(x: 0, y: 100, width: 5, height: 40))]
        let duo = SimulatorDevice(udid: "u", name: "iPhone Duo", runtime: "iOS 27.1", state: .booted, isAvailable: true)
        func scene(hinge: Double, lit: SimulatorFrameScreen, bend: Double) -> SimulatorSurfaceScene {
            let state = SimulatorDeviceState(udid: "u", status: .running, foldable: true, hinge: hinge, frames: [cover, inner],
                                             litScreen: lit)
            let size = lit == .inner ? (580, 840) : (260, 660)
            let attached = SimulatorAttached(udid: "u", streamID: 1, width: size.0, height: size.1, orientationDegrees: 0, ringName: "/r")
            return SimulatorSurfaceModel.scene(device: duo, deviceState: state, attachment: attached,
                                               drawn: SimulatorFold.Drawn(screen: lit, bend: bend), zoom: .fit, available: Self.area,
                                               showsFrame: true, displayScale: 2)
        }
        #expect(scene(hinge: 180, lit: .inner, bend: 0).hitMap.buttons.map(\.button) == [.lock])
        #expect(scene(hinge: 90, lit: .inner, bend: 30).hitMap.buttons.isEmpty)
        #expect(scene(hinge: 0, lit: .cover, bend: 0).hitMap.buttons.map(\.button) == [.volumeDown])
    }

    /// Buttons are offered only over the frame image actually drawn: while it loads, after it failed (the stand-in
    /// bezel has no buttons) or while another frame's image is still up, none.
    @Test func buttonsAreOfferedOnlyOverTheDrawnFrameImage() {
        let scene = Self.scene()
        let id = scene.group.upright.activeFrameID
        #expect(id == "phone")
        #expect(SimulatorSurfaceModel.frameButtons(scene: scene, drawnImage: id).map(\.button) == [.lock, .volumeUp])
        #expect(SimulatorSurfaceModel.frameButtons(scene: scene, drawnImage: nil).isEmpty)
        #expect(SimulatorSurfaceModel.frameButtons(scene: scene, drawnImage: "other").isEmpty)
    }

    /// Two chrome inputs naming the same button keep the first (one click target and one accessibility id each).
    @Test func aDuplicateButtonKeepsTheFirst() {
        var frame = Self.phone
        frame.buttons = [Self.lock, Self.volumeUp, .init(button: .lock, rect: .init(x: 0, y: 400, width: 5, height: 40))]
        #expect(Self.layout(frame, available: CGSize(width: 400, height: 820)).buttons.map(\.button) == [.lock, .volumeUp])
        #expect(Self.layout(frame, available: CGSize(width: 400, height: 820)).buttons.first?.rect.minY == 200)
    }

    @Test func aHiddenFrameHasNoClickableButtons() {
        #expect(Self.scene(showsFrame: false).hitMap.buttons.isEmpty)
    }

    // MARK: Look

    /// Pressed wins over hover; a disabled button is never tinted (it can't be pressed).
    @Test(arguments: [
        (true, false, false, SimulatorFrameButtonTone.none), (true, false, true, .hover), (true, true, false, .pressed),
        (true, true, true, .pressed), (false, true, true, .none), (false, false, true, .none),
    ] as [(Bool, Bool, Bool, SimulatorFrameButtonTone)])
    func theTintFollowsPressAndHover(_ enabled: Bool, _ pressed: Bool, _ hovering: Bool, _ expected: SimulatorFrameButtonTone) {
        #expect(SimulatorFrameButtonTone(enabled: enabled, pressed: pressed, hovering: hovering) == expected)
    }

    /// Help and accessibility name every button, each its own.
    @Test func everyButtonHasItsOwnTitle() {
        let titles = SimulatorButton.allCases.map(\.title)
        #expect(titles == ["Home", "Lock", "Volume Up", "Volume Down"])
    }
}
