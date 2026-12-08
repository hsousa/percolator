import CoreGraphics
import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1)))
struct SimulatorFrameLayoutTests {
    // Phone: PNG 400x820 pt, opening 360x780 at (20,20); picture pixels 1080x2340 (aspect 360/780).
    static let phonePixels = CGSize(width: 1080, height: 2340)
    static let phone = SimulatorFrame(
        id: "phone", screen: .main, imageWidth: 400, imageHeight: 820,
        screenRect: .init(x: 20, y: 20, width: 360, height: 780), screenCornerRadius: 40)
    // Duo: cover PNG 300x700 (opening 260x660), inner PNG 700x600 (opening 660x560).
    static let cover = SimulatorFrame(
        id: "cover", screen: .cover, imageWidth: 300, imageHeight: 700,
        screenRect: .init(x: 20, y: 20, width: 260, height: 660), screenCornerRadius: 20)
    static let inner = SimulatorFrame(
        id: "inner", screen: .inner, imageWidth: 700, imageHeight: 600,
        screenRect: .init(x: 20, y: 20, width: 660, height: 560), screenCornerRadius: 20)
    static let coverPixels = CGSize(width: 260, height: 660)
    static let innerPixels = CGSize(width: 660, height: 560)

    static func make(
        frames: [SimulatorFrame]? = [phone], name: String = "iPhone 17", foldable: Bool = false, hinge: Double? = nil,
        lit: SimulatorFrameScreen? = nil, pixels: CGSize = phonePixels, degrees: Int = 0,
        available: CGSize = CGSize(width: 400, height: 820), shows: Bool = true
    ) -> SimulatorFrameLayout {
        SimulatorFrameLayout.make(
            frames: frames, deviceName: name, foldable: foldable, hinge: hinge, litScreen: lit, pixelSize: pixels,
            orientationDegrees: degrees, available: available, showsFrame: shows)
    }

    static func aspect(_ rect: CGRect) -> CGFloat { rect.width / rect.height }

    @Test func phonePortraitScalesTheFrameMetricsWithTheFit() {
        let layout = Self.make(available: CGSize(width: 200, height: 410)) // scale 0.5
        #expect(layout.usesImage)
        #expect(layout.activeFrameID == "phone")
        #expect(layout.body == CGRect(x: 0, y: 0, width: 200, height: 410))
        #expect(layout.screen == CGRect(x: 10, y: 10, width: 180, height: 390))
        #expect(layout.screenCornerRadius == 20)
    }

    /// Corners that differ scale with the fit and turn with the picture, framed or not.
    @Test func unevenCornersScaleAndTurnWithThePicture() {
        var uneven = Self.phone
        uneven.screenCornerRadii = SimulatorCornerRadii(topLeft: 8, topRight: 40, bottomLeft: 4, bottomRight: 20)
        let upright = Self.make(frames: [uneven], available: CGSize(width: 200, height: 410)) // scale 0.5
        #expect(upright.unevenScreenCorners
            == SimulatorCornerRadii(topLeft: 4, topRight: 20, bottomLeft: 2, bottomRight: 10))
        let turned = Self.make(frames: [uneven], degrees: 90, available: CGSize(width: 820, height: 400))
        #expect(turned.unevenScreenCorners
            == SimulatorCornerRadii(topLeft: 4, topRight: 8, bottomLeft: 20, bottomRight: 40))
        let bare = Self.make(frames: [uneven], available: CGSize(width: 360, height: 780), shows: false)
        #expect(bare.unevenScreenCorners == uneven.screenCornerRadii)
        #expect(Self.make().unevenScreenCorners == nil)
    }

    @Test func theBodyIsCentredInTheAvailableSpace() {
        let layout = Self.make(available: CGSize(width: 400, height: 410))
        #expect(layout.body == CGRect(x: 100, y: 0, width: 200, height: 410))
        #expect(layout.screen.minX == 110)
    }

    @Test func landscapeRotatesTheBody() {
        for degrees in [90, 270] {
            let layout = Self.make(degrees: degrees, available: CGSize(width: 820, height: 400))
            #expect(layout.usesImage)
            #expect(layout.body == CGRect(x: 0, y: 0, width: 820, height: 400))
            #expect(layout.screen == CGRect(x: 20, y: 20, width: 780, height: 360))
            #expect(layout.imageRotation == degrees)
        }
    }

    @Test func rotationMovesTheOpeningWithTheBody() {
        // The opening sits 20 from every PNG edge; rotated 90 clockwise it keeps that margin on all sides.
        let r90 = Self.make(degrees: 90, available: CGSize(width: 820, height: 400))
        #expect(r90.screen.minX == 20 && r90.body.maxX - r90.screen.maxX == 20)
        // Asymmetric opening: top margin 100 becomes the right margin at 90 clockwise.
        let tall = SimulatorFrame(
            id: "t", screen: .main, imageWidth: 400, imageHeight: 900,
            screenRect: .init(x: 20, y: 100, width: 360, height: 780), screenCornerRadius: 10)
        let r = Self.make(frames: [tall], degrees: 90, available: CGSize(width: 900, height: 400))
        #expect(r.screen == CGRect(x: 20, y: 20, width: 780, height: 360))
        let l = Self.make(frames: [tall], degrees: 270, available: CGSize(width: 900, height: 400))
        #expect(l.screen == CGRect(x: 100, y: 20, width: 780, height: 360))
        let u = Self.make(frames: [tall], degrees: 180, available: CGSize(width: 400, height: 900))
        #expect(u.screen == CGRect(x: 20, y: 20, width: 360, height: 780))
    }

    @Test func fallbackPhoneProfile() {
        let layout = Self.make(frames: nil, available: CGSize(width: 500, height: 1000))
        #expect(!layout.usesImage)
        #expect(layout.activeFrameID == nil)
        let bezel = layout.screen.minX - layout.body.minX
        let short = min(layout.screen.width, layout.screen.height)
        #expect(abs(bezel - 0.055 * short) < 0.001)
        #expect(abs(layout.screenCornerRadius - 0.105 * short) < 0.001)
        #expect(abs(layout.bodyCornerRadius - 0.15 * short) < 0.001)
    }

    @Test func fallbackTabletProfile() {
        let pixels = CGSize(width: 1640, height: 2360)
        let layout = Self.make(frames: nil, name: "iPad Pro 11-inch", pixels: pixels,
                               available: CGSize(width: 800, height: 1000))
        let short = min(layout.screen.width, layout.screen.height)
        #expect(abs((layout.screen.minX - layout.body.minX) - 0.065 * short) < 0.001)
        #expect(abs(layout.screenCornerRadius - 0.045 * short) < 0.001)
        #expect(abs(layout.bodyCornerRadius - 0.105 * short) < 0.001)
    }

    @Test func unknownNamesUseThePhoneProfile() {
        let a = Self.make(frames: nil, name: "Mystery Device")
        let b = Self.make(frames: nil, name: "iPhone 17")
        #expect(a == b)
        let empty = Self.make(frames: [], name: "iPhone 17")
        #expect(!empty.usesImage)
    }

    @Test func duoClosedUsesTheCoverFrame() {
        let frames = [Self.cover, Self.inner]
        for hinge in [nil, 0.0] as [Double?] {
            let layout = Self.make(frames: frames, name: "Surface Duo", foldable: true, hinge: hinge,
                                   pixels: Self.coverPixels, available: CGSize(width: 300, height: 700))
            #expect(layout.activeFrameID == "cover")
            #expect(layout.usesImage)
        }
    }

    @Test func duoOpenUsesTheInnerFrame() {
        let frames = [Self.cover, Self.inner]
        for hinge in [90.0, 180.0] {
            let layout = Self.make(frames: frames, name: "Surface Duo", foldable: true, hinge: hinge,
                                   pixels: Self.innerPixels, available: CGSize(width: 700, height: 600))
            #expect(layout.activeFrameID == "inner")
            #expect(layout.screen == CGRect(x: 20, y: 20, width: 660, height: 560))
        }
    }

    /// The frame follows the LIT screen the worker reports, not the hinge: at 10° the inner screen can be lit (and at
    /// 90° the cover); the hinge rule is only the stand-in while `litScreen` is unknown (nil).
    @Test func aFoldablesFrameFollowsItsLitScreenOverTheHinge() {
        let frames = [Self.cover, Self.inner]
        let innerAt10 = Self.make(frames: frames, foldable: true, hinge: 10, lit: .inner, pixels: Self.innerPixels,
                                  available: CGSize(width: 700, height: 600))
        #expect(innerAt10.activeFrameID == "inner")
        let coverAt90 = Self.make(frames: frames, foldable: true, hinge: 90, lit: .cover, pixels: Self.coverPixels,
                                  available: CGSize(width: 300, height: 700))
        #expect(coverAt90.activeFrameID == "cover")
        // Inner lit while the hinge is still unknown (no foldStatus yet).
        #expect(Self.make(frames: frames, foldable: true, hinge: nil, lit: .inner, pixels: Self.innerPixels).activeFrameID == "inner")
        // Unknown lit screen: the hinge decides.
        #expect(Self.make(frames: frames, foldable: true, hinge: 10, lit: nil, pixels: Self.innerPixels).activeFrameID == "inner")
        #expect(Self.make(frames: frames, foldable: true, hinge: 0, lit: nil, pixels: Self.coverPixels).activeFrameID == "cover")
        // `main` is no foldable screen: ignored, the hinge decides.
        #expect(Self.make(frames: frames, foldable: true, hinge: 0, lit: .main, pixels: Self.coverPixels).activeFrameID == "cover")
        // A non-foldable ignores it.
        #expect(Self.make(lit: .inner).activeFrameID == "phone")
    }

    @Test func foldableWithoutTheMatchingFrameFallsBack() {
        let onlyCover = Self.make(frames: [Self.cover], foldable: true, hinge: 180, pixels: Self.innerPixels)
        #expect(!onlyCover.usesImage && onlyCover.activeFrameID == nil)
        let onlyInner = Self.make(frames: [Self.inner], foldable: true, hinge: nil, pixels: Self.coverPixels)
        #expect(!onlyInner.usesImage)
        // A foldable never lights the main frame.
        let main = Self.make(frames: [Self.phone], foldable: true, hinge: 180)
        #expect(!main.usesImage)
    }

    @Test func nonFoldablePrefersMainElseFirst() {
        let other = SimulatorFrame(
            id: "x", screen: .inner, imageWidth: 400, imageHeight: 820,
            screenRect: .init(x: 20, y: 20, width: 360, height: 780), screenCornerRadius: 1)
        #expect(Self.make(frames: [other, Self.phone]).activeFrameID == "phone")
        #expect(Self.make(frames: [other]).activeFrameID == "x")
    }

    @Test func hiddenFrameKeepsTheRadiusAndDropsTheBezel() {
        let layout = Self.make(available: CGSize(width: 200, height: 410), shows: false)
        #expect(layout.body == layout.screen)
        #expect(!layout.usesImage)
        #expect(layout.activeFrameID == nil)
        #expect(abs(Self.aspect(layout.screen) - 1080.0 / 2340.0) < 0.0001)
        // Radius 40 pt on a 360 pt-wide opening, drawn at that picture's scale.
        #expect(abs(layout.screenCornerRadius - 40 * layout.screen.width / 360) < 0.001)
        #expect(layout.bodyCornerRadius == layout.screenCornerRadius)
    }

    @Test func hiddenFrameWithoutMetricsUsesTheFallbackRadius() {
        let layout = Self.make(frames: nil, available: CGSize(width: 300, height: 600), shows: false)
        #expect(layout.body == layout.screen)
        let short = min(layout.screen.width, layout.screen.height)
        #expect(abs(layout.screenCornerRadius - 0.105 * short) < 0.001)
    }

    @Test func degenerateInputsGiveEmptyLayoutsWithoutNaN() {
        let bad: [CGSize] = [
            .zero, CGSize(width: -5, height: 100), CGSize(width: 100, height: 0),
            CGSize(width: CGFloat.nan, height: 100), CGSize(width: CGFloat.infinity, height: 100),
        ]
        for size in bad {
            for shows in [true, false] {
                let a = Self.make(available: size, shows: shows)
                let b = Self.make(pixels: size, shows: shows)
                for layout in [a, b] {
                    #expect(layout.body == .zero && layout.screen == .zero)
                    #expect(layout.screenCornerRadius == 0 && layout.bodyCornerRadius == 0)
                    #expect(!layout.usesImage && layout.activeFrameID == nil)
                }
            }
        }
    }

    @Test func invalidFrameMetricsFallBack() {
        let broken = SimulatorFrame(
            id: "b", screen: .main, imageWidth: 0, imageHeight: 820,
            screenRect: .init(x: 20, y: 20, width: 360, height: 780), screenCornerRadius: 40)
        let nan = SimulatorFrame(
            id: "n", screen: .main, imageWidth: 400, imageHeight: 820,
            screenRect: .init(x: Double.nan, y: 20, width: 360, height: 780), screenCornerRadius: 40)
        #expect(!Self.make(frames: [broken]).usesImage)
        #expect(!Self.make(frames: [nan]).usesImage)
    }

    @Test func aTinyAvailableSizeShrinksEverythingInside() {
        let available = CGSize(width: 10, height: 10)
        for frames in [[Self.phone], nil] as [[SimulatorFrame]?] {
            let layout = Self.make(frames: frames, available: available)
            let box = CGRect(origin: .zero, size: available)
            #expect(box.contains(layout.body))
            #expect(layout.body.contains(layout.screen))
            #expect(layout.screen.width > 0 && layout.screen.height > 0)
        }
    }

    @Test func pictureAspectFollowsThePixelSizeInEveryCase() {
        let sizes = [CGSize(width: 1080, height: 2340), CGSize(width: 1640, height: 2360), CGSize(width: 700, height: 700)]
        let availables = [CGSize(width: 300, height: 900), CGSize(width: 900, height: 300), CGSize(width: 77, height: 77)]
        for pixels in sizes {
            for degrees in [0, 90, 180, 270] {
                for available in availables {
                    for frames in [[Self.phone], nil] as [[SimulatorFrame]?] {
                        for shows in [true, false] {
                            let layout = Self.make(frames: frames, pixels: pixels, degrees: degrees,
                                                   available: available, shows: shows)
                            let turned = degrees % 180 == 0 ? pixels : CGSize(width: pixels.height, height: pixels.width)
                            let expected = turned.width / turned.height
                            #expect(abs(Self.aspect(layout.screen) - expected) < 0.0001)
                            // Same box the touch mapping uses for the picture.
                            #expect(layout.body.width <= available.width + 0.001)
                            #expect(layout.body.height <= available.height + 0.001)
                        }
                    }
                }
            }
        }
    }

    @Test func aMismatchedFrameStillGetsTheRightPictureAspect() {
        // The opening is 360x780 but the picture is square: it is fitted inside the opening, centred.
        let layout = Self.make(pixels: CGSize(width: 100, height: 100), available: CGSize(width: 400, height: 820))
        #expect(layout.usesImage)
        #expect(abs(Self.aspect(layout.screen) - 1) < 0.0001)
        #expect(layout.screen.width == 360)
        #expect(abs(layout.screen.midY - 410) < 0.001)
    }

    /// Hidden at 90: the picture turns (landscape aspect), no bezel, rotation 0, the frame's radius kept at its scale.
    @Test func hiddenFrameAtNinetyKeepsTheTurnedAspectAndRadius() {
        let layout = Self.make(degrees: 90, available: CGSize(width: 820, height: 400), shows: false)
        #expect(layout.body == layout.screen)
        #expect(!layout.usesImage && layout.activeFrameID == nil && layout.imageRotation == 0)
        #expect(abs(Self.aspect(layout.screen) - 2340.0 / 1080.0) < 0.0001)
        // The turned opening is 780 wide: radius 40 at the screen's scale of it.
        #expect(abs(layout.screenCornerRadius - 40 * layout.screen.width / 780) < 0.001)
    }

    /// A non-finite hinge reads as closed (cover), never NaN geometry.
    @Test func aNonFiniteHingeCountsAsClosed() {
        for hinge in [Double.nan, .infinity, -.infinity] {
            let layout = Self.make(frames: [Self.cover, Self.inner], name: "iPhone Duo", foldable: true, hinge: hinge,
                                   pixels: Self.coverPixels, available: CGSize(width: 300, height: 700))
            #expect(layout.activeFrameID == "cover")
            for value in [layout.body.minX, layout.body.width, layout.screen.minY, layout.screen.height, layout.screenCornerRadius] {
                #expect(value.isFinite)
            }
        }
    }

    /// iPad fallback in landscape: tablet fractions of the SHORTER screen side, body turned with the picture.
    @Test func fallbackTabletProfileAtNinety() {
        let pixels = CGSize(width: 1640, height: 2360)
        let layout = Self.make(frames: nil, name: "iPad Air", pixels: pixels, degrees: 90,
                               available: CGSize(width: 1000, height: 800))
        #expect(!layout.usesImage && layout.imageRotation == 0)
        #expect(layout.screen.width > layout.screen.height)
        #expect(abs(Self.aspect(layout.screen) - 2360.0 / 1640.0) < 0.0001)
        let short = layout.screen.height
        #expect(abs((layout.screen.minX - layout.body.minX) - 0.065 * short) < 0.001)
        #expect(abs((layout.screen.minY - layout.body.minY) - 0.065 * short) < 0.001)
        #expect(abs(layout.screenCornerRadius - 0.045 * short) < 0.001)
        #expect(abs(layout.bodyCornerRadius - 0.105 * short) < 0.001)
    }

    @Test func layoutsAreEquatableValues() {
        #expect(Self.make() == Self.make())
        #expect(Self.make() != Self.make(degrees: 90))
    }
}
