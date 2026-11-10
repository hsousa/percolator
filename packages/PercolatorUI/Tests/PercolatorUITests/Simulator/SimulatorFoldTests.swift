import CoreGraphics
import Foundation
import PercolatorProtocol
import QuartzCore
import Testing

@testable import PercolatorUI

@Suite("SimulatorFold", .timeLimit(.minutes(1)))
struct SimulatorFoldTests {
    private typealias Drawn = SimulatorFold.Drawn

    private static func duo(hinge: Double?, lit: SimulatorFrameScreen?, degrees: Int = 0,
                            frames: [SimulatorFrame]? = [SimulatorFrameLayoutTests.cover, SimulatorFrameLayoutTests.inner])
        -> SimulatorDeviceState {
        SimulatorDeviceState(udid: "u", status: .running, orientationDegrees: degrees, foldable: true, hinge: hinge,
                             frames: frames, litScreen: lit)
    }

    private static let attachment = SimulatorAttached(udid: "u", streamID: 1, width: 1080, height: 2340,
                                                      orientationDegrees: 0, ringName: "/r")

    // MARK: Target

    @Test func aPhoneHasNoFold() {
        #expect(SimulatorFold.target(nil) == nil)
        #expect(SimulatorFold.target(SimulatorDeviceState(udid: "u", status: .running)) == nil)
        #expect(SimulatorFold.target(SimulatorDeviceState(udid: "u", status: .running, foldable: false, hinge: 90)) == nil)
    }

    /// The hinge decides the screen drawn (SpringBoard swaps below ~20, above ~85); in between, the lit screen. The
    /// inner screen settles at a shallow bend (at most `maxRestingBend`), never the true angle; the cover is closed.
    @Test func theHingePicksTheScreenAndTheBend() {
        let cases: [(Double?, SimulatorFrameScreen?, Drawn)] = [
            (180, .inner, Drawn(screen: .inner, bend: 0)),
            (170, .inner, Drawn(screen: .inner, bend: 10)),
            (90, .inner, Drawn(screen: .inner, bend: 30)),
            (90, nil, Drawn(screen: .inner, bend: 30)),
            (50, .cover, Drawn(screen: .cover, bend: 180)),
            (0, .cover, Drawn(screen: .cover, bend: 180)),
            (0, .inner, Drawn(screen: .cover, bend: 180)),       // closed, the worker not caught up yet: pending
            (10, nil, Drawn(screen: .cover, bend: 180)),
            (180, .cover, Drawn(screen: .inner, bend: 0)),       // opened, still pending
            (nil, nil, Drawn(screen: .cover, bend: 180)),        // unknown: closed, as the frame pick
            (nil, .inner, Drawn(screen: .inner, bend: 0)),
            (.nan, .inner, Drawn(screen: .inner, bend: 0)),
            (-40, nil, Drawn(screen: .cover, bend: 180)),
            (900, nil, Drawn(screen: .inner, bend: 0)),
            // Between the poses the worker's lit screen decides (SpringBoard's own swap points): never a pending
            // screen that may never light.
            (87, .cover, Drawn(screen: .cover, bend: 180)),
            (150, .cover, Drawn(screen: .cover, bend: 180)),
            (15, .inner, Drawn(screen: .inner, bend: 30)),
            (179.5, .cover, Drawn(screen: .inner, bend: 0)),
            (0.5, .inner, Drawn(screen: .cover, bend: 180)),
        ]
        for (hinge, lit, expected) in cases {
            #expect(SimulatorFold.target(Self.duo(hinge: hinge, lit: lit)) == expected, "hinge \(String(describing: hinge)), lit \(String(describing: lit))")
        }
    }

    @Test func pendingWhileTheLitScreenIsTheOtherOne() {
        #expect(SimulatorFold.isPending(Self.duo(hinge: 0, lit: .inner), drawn: .cover))
        #expect(!SimulatorFold.isPending(Self.duo(hinge: 0, lit: .cover), drawn: .cover))
        #expect(!SimulatorFold.isPending(Self.duo(hinge: 0, lit: nil), drawn: .cover), "unknown is never pending")
        #expect(!SimulatorFold.isPending(Self.duo(hinge: 0, lit: .main), drawn: .cover))
        #expect(!SimulatorFold.isPending(nil, drawn: .inner))
    }

    // MARK: Plan

    @Test func closingSwingsThePanelOverThenShowsTheCover() {
        let steps = SimulatorFold.plan(from: Drawn(screen: .inner, bend: 0), to: Drawn(screen: .cover, bend: 180), reduceMotion: false)
        #expect(steps == [.animate(bend: 180, duration: SimulatorFold.swingDuration), .set(Drawn(screen: .cover, bend: 180))])
    }

    @Test func openingShowsTheInnerFoldedThenSwingsItOpen() {
        let steps = SimulatorFold.plan(from: Drawn(screen: .cover, bend: 180), to: Drawn(screen: .inner, bend: 30), reduceMotion: false)
        let duration = SimulatorFold.swingDuration * 150 / 180
        #expect(steps == [.set(Drawn(screen: .inner, bend: 180)), .animate(bend: 30, duration: duration)])
    }

    @Test func aBendChangeAnimatesInPlaceAtLeastAShortBeat() {
        #expect(SimulatorFold.plan(from: Drawn(screen: .inner, bend: 0), to: Drawn(screen: .inner, bend: 30), reduceMotion: false)
            == [.animate(bend: 30, duration: SimulatorFold.minDuration)])
        #expect(SimulatorFold.plan(from: Drawn(screen: .inner, bend: 30), to: Drawn(screen: .inner, bend: 30), reduceMotion: false) == [])
    }

    @Test func noPreviousDrawingOrReduceMotionJumpsStraightThere() {
        let target = Drawn(screen: .cover, bend: 180)
        #expect(SimulatorFold.plan(from: nil, to: target, reduceMotion: false) == [.set(target)])
        #expect(SimulatorFold.plan(from: Drawn(screen: .inner, bend: 0), to: target, reduceMotion: true) == [.set(target)])
    }

    // MARK: Drawn state

    /// Drawing the screen the hinge asks for: the frame pick follows it (litScreen = drawn); while the other screen is
    /// still lit, its turn is derived (inner = cover + 270) and the picture size is the drawn screen's opening.
    @Test func theDrawnStateFollowsTheDrawnScreen() throws {
        let settled = Self.duo(hinge: 180, lit: .inner, degrees: 270)
        let (same, sameAttachment) = SimulatorFold.drawnState(settled, attachment: Self.attachment, screen: .inner)
        #expect(same == settled)
        #expect(sameAttachment == Self.attachment)

        let opening = Self.duo(hinge: 180, lit: .cover, degrees: 0)
        let (inner, innerAttachment) = SimulatorFold.drawnState(opening, attachment: Self.attachment, screen: .inner)
        #expect(inner?.litScreen == .inner)
        #expect(inner?.orientationDegrees == 270)
        let size = try #require(innerAttachment)
        let opened = SimulatorFrameLayoutTests.innerPixels
        #expect(abs(Double(size.width) / Double(size.height) - opened.width / opened.height) < 0.01)

        let closing = Self.duo(hinge: 0, lit: .inner, degrees: 270)
        let (cover, _) = SimulatorFold.drawnState(closing, attachment: Self.attachment, screen: .cover)
        #expect(cover?.litScreen == .cover)
        #expect(cover?.orientationDegrees == 0)
    }

    /// While the panel swings closed the worker may already light the cover: the inner screen keeps the turn it was last
    /// seen lit at (a derived one turned the whole device mid-swing), the derivation only for a screen never seen lit.
    @Test func aPendingScreenKeepsTheTurnItWasLastLitAt() {
        let closing = Self.duo(hinge: 0, lit: .cover, degrees: 0)
        let (inner, _) = SimulatorFold.drawnState(closing, attachment: Self.attachment, screen: .inner, known: [.inner: 0])
        #expect(inner?.orientationDegrees == 0)
        let (derived, _) = SimulatorFold.drawnState(closing, attachment: Self.attachment, screen: .inner, known: [.cover: 0])
        #expect(derived?.orientationDegrees == 270)
        let settled = Self.duo(hinge: 180, lit: .inner, degrees: 90)
        let (live, _) = SimulatorFold.drawnState(settled, attachment: Self.attachment, screen: .inner, known: [.inner: 0])
        #expect(live?.orientationDegrees == 90, "lit: the device's own turn wins")
    }

    @Test func eachLitScreensTurnIsRemembered() {
        var known: [SimulatorFrameScreen: Int] = [:]
        known = SimulatorFold.remember(known, Self.duo(hinge: 180, lit: .inner, degrees: 270))
        known = SimulatorFold.remember(known, Self.duo(hinge: 0, lit: .cover, degrees: 0))
        #expect(known == [.inner: 270, .cover: 0])
        known = SimulatorFold.remember(known, Self.duo(hinge: 0, lit: nil, degrees: 90))
        #expect(known == [.inner: 270, .cover: 0], "unknown lit screen: nothing learned")
        let phone = SimulatorDeviceState(udid: "u", status: .running, orientationDegrees: 90, litScreen: .main)
        #expect(SimulatorFold.remember([:], phone) == [:])
    }

    @Test func withoutTheDrawnScreensFrameTheAttachmentStays() {
        let state = Self.duo(hinge: 180, lit: .cover, frames: nil)
        let (_, attachment) = SimulatorFold.drawnState(state, attachment: Self.attachment, screen: .inner)
        #expect(attachment == Self.attachment)
        let phone = SimulatorDeviceState(udid: "u", status: .running, orientationDegrees: 90)
        let (drawn, _) = SimulatorFold.drawnState(phone, attachment: Self.attachment, screen: .inner)
        #expect(drawn == phone, "a phone is never touched")
    }

    // MARK: Geometry

    private static let portrait = SimulatorFold.Geometry(body: CGRect(x: 0, y: 0, width: 200, height: 300),
                                                         screen: CGRect(x: 10, y: 10, width: 180, height: 280))
    private static let landscape = SimulatorFold.Geometry(body: CGRect(x: 0, y: 0, width: 300, height: 200),
                                                          screen: CGRect(x: 10, y: 10, width: 280, height: 180))

    @Test func theHingeSplitsTheScreensLongSide() {
        #expect(Self.portrait.axis == .horizontal)
        #expect(Self.portrait.hinge == 150)
        #expect(Self.portrait.movingHalf == CGRect(x: 0, y: 0, width: 200, height: 150))
        #expect(Self.portrait.stationaryHalf == CGRect(x: 0, y: 150, width: 200, height: 150))
        #expect(Self.landscape.axis == .vertical)
        #expect(Self.landscape.hinge == 150)
        #expect(Self.landscape.movingHalf == CGRect(x: 0, y: 0, width: 150, height: 200))
        #expect(Self.landscape.stationaryHalf == CGRect(x: 150, y: 0, width: 150, height: 200))
    }

    /// The half that swings is the one DRAWN on the left (a vertical hinge on screen, like a book) or on top: which
    /// upright half that is depends on the group's turn.
    @Test(arguments: [(false, 0, true), (false, 90, false), (false, 180, false), (false, 270, true),
                      (true, 0, true), (true, 90, true), (true, 180, false), (true, 270, false)])
    func theMovingHalfIsTheOneDrawnLeftOrOnTop(_ wide: Bool, _ degrees: Int, _ first: Bool) throws {
        let base = wide ? Self.landscape : Self.portrait
        let layout = SimulatorFrameLayout(body: base.body, screen: base.screen, screenCornerRadius: 4, bodyCornerRadius: 8,
                                          usesImage: false, activeFrameID: nil, imageRotation: 0)
        let geometry = try #require(SimulatorFold.Geometry(layout, degrees: degrees))
        #expect(geometry.movesFirst == first, "\(wide ? "wide" : "tall") at \(degrees)")
        let firstHalf = wide ? CGRect(x: 0, y: 0, width: 150, height: 200) : CGRect(x: 0, y: 0, width: 200, height: 150)
        let secondHalf = wide ? CGRect(x: 150, y: 0, width: 150, height: 200) : CGRect(x: 0, y: 150, width: 200, height: 150)
        #expect(geometry.movingHalf == (first ? firstHalf : secondHalf))
        #expect(geometry.stationaryHalf == (first ? secondHalf : firstHalf))
    }

    /// Partly open both halves tilt (Device Hub): half the bend each. Closing hands the stationary half's share back
    /// to the moving one, so closed it lies flat under the panel swung over it.
    @Test func bothHalvesBendPartlyOpenAndOnlyTheMovingOneSwingsShut() {
        #expect(SimulatorFold.bends(0) == (0, 0))
        #expect(SimulatorFold.bends(10) == (5, 5))
        #expect(SimulatorFold.bends(30) == (15, 15))
        let midway = SimulatorFold.bends(105)
        #expect(midway.stationary == 7.5 && midway.moving == 97.5)
        #expect(SimulatorFold.bends(180) == (180, 0))
        #expect(SimulatorFold.bends(.nan) == (0, 0))
    }

    /// The stationary half tilts toward the viewer too (its far edge nearer: drawn wider), mirrored across the hinge.
    @Test func theStationaryHalfLiftsTowardTheViewerOnItsOwnSide() throws {
        let geometry = Self.portrait // moving: top
        let bent = SimulatorFold.transform(geometry, bend: 15, half: .stationary)
        let farLeft = try #require(SimulatorFold.project(CGPoint(x: 0, y: 300), bent))
        let farRight = try #require(SimulatorFold.project(CGPoint(x: 200, y: 300), bent))
        #expect(farRight.x - farLeft.x > 200, "nearer than the hinge: drawn wider")
        #expect(farLeft.y > geometry.hinge, "still below the hinge")
        // The bottom half swinging (moves second): closed it lands on the top one.
        var second = geometry
        second.movesFirst = false
        let landed = try #require(SimulatorFold.project(CGPoint(x: 0, y: 300), SimulatorFold.transform(second, bend: 180)))
        #expect(abs(landed.x) < 1e-6 && abs(landed.y) < 1e-6, "\(landed)")
    }

    @Test(arguments: [false, true])
    func flatIsTheIdentityAndClosedLaysThePanelOnTheOtherHalf(_ wide: Bool) throws {
        let geometry = wide ? Self.landscape : Self.portrait
        let flat = SimulatorFold.transform(geometry, bend: 0)
        for point in [CGPoint(x: 10, y: 20), CGPoint(x: 100, y: 140)] {
            let projected = try #require(SimulatorFold.project(point, flat))
            #expect(abs(projected.x - point.x) < 1e-9 && abs(projected.y - point.y) < 1e-9)
        }
        let closed = SimulatorFold.transform(geometry, bend: 180)
        let corner = geometry.movingHalf.origin
        let landed = try #require(SimulatorFold.project(corner, closed))
        let mirrored = wide ? CGPoint(x: 2 * geometry.hinge - corner.x, y: corner.y)
            : CGPoint(x: corner.x, y: 2 * geometry.hinge - corner.y)
        #expect(abs(landed.x - mirrored.x) < 1e-6 && abs(landed.y - mirrored.y) < 1e-6, "\(landed) vs \(mirrored)")
    }

    /// A partial bend lifts the panel TOWARD the viewer: its far edge is foreshortened toward the hinge and drawn wider
    /// than the body (nearer = bigger); the hinge line itself stays put.
    @Test func aPartialBendLiftsThePanelTowardTheViewer() throws {
        let geometry = Self.portrait
        let bent = SimulatorFold.transform(geometry, bend: 30)
        let farLeft = try #require(SimulatorFold.project(CGPoint(x: 0, y: 0), bent))
        let farRight = try #require(SimulatorFold.project(CGPoint(x: 200, y: 0), bent))
        #expect(farRight.x - farLeft.x > 200, "nearer than the hinge: drawn wider")
        #expect(farLeft.y > 0 && farLeft.y < geometry.hinge, "foreshortened, still above the hinge")
        let onHinge = try #require(SimulatorFold.project(CGPoint(x: 37, y: geometry.hinge), bent))
        #expect(abs(onHinge.x - 37) < 1e-9 && abs(onHinge.y - geometry.hinge) < 1e-9)
    }

    @Test(arguments: [5.0, 30, 60])
    func unprojectInvertsProject(_ bend: Double) throws {
        for geometry in [Self.portrait, Self.landscape] {
            let transform = SimulatorFold.transform(geometry, bend: bend)
            for point in [CGPoint(x: 12, y: 30), CGPoint(x: 90, y: 100), CGPoint(x: 140, y: 5)] {
                let projected = try #require(SimulatorFold.project(point, transform))
                let back = try #require(SimulatorFold.unproject(projected, transform))
                #expect(abs(back.x - point.x) < 1e-6 && abs(back.y - point.y) < 1e-6, "\(point) at \(bend)")
            }
        }
    }

    @Test func aDegenerateTransformUnprojectsToNothing() {
        var flat = CATransform3DIdentity
        flat.m11 = 0
        flat.m21 = 0
        flat.m41 = 0
        #expect(SimulatorFold.unproject(CGPoint(x: 1, y: 1), flat) == nil)
    }

    @Test func theGeometryComesFromTheUprightLayout() {
        let layout = SimulatorFrameLayout(body: CGRect(x: 0, y: 0, width: 200, height: 300), screen: CGRect(x: 10, y: 10, width: 180, height: 280),
                                          screenCornerRadius: 4, bodyCornerRadius: 8, usesImage: false, activeFrameID: nil,
                                          imageRotation: 0)
        #expect(SimulatorFold.Geometry(layout, degrees: 0) == Self.portrait)
        #expect(SimulatorFold.Geometry(.zero, degrees: 0) == nil)
    }

    // MARK: Look

    /// No shading while the screen faces the viewer (Device Hub); past upright the panel shows its black back.
    @Test func onlyThePanelsBackIsDarkened() {
        #expect(SimulatorFold.shade(bend: 0) == 0)
        #expect(SimulatorFold.shade(bend: 30) == 0)
        #expect(SimulatorFold.shade(bend: 90) == 0)
        #expect(SimulatorFold.shade(bend: 91) == 1)
        #expect(SimulatorFold.shade(bend: 180) == 1)
        #expect(SimulatorFold.shade(bend: .nan) == 0)
    }

    @Test func onlyAMovingPanelBlurs() {
        #expect(SimulatorFold.blur(bend: 30, target: 30) == 0)
        #expect(SimulatorFold.blur(bend: 100, target: 180) == SimulatorFold.maxBlur)
        #expect(SimulatorFold.blur(bend: 175, target: 180) > 0)
        #expect(SimulatorFold.blur(bend: .nan, target: 0) == 0)
    }

    /// Past upright the folded stack moves and scales so it ends where the cover will be drawn: the stationary half
    /// centred at the closed size. At or below 90 nothing moves.
    @Test func theFoldedStackTravelsToTheCoversPlace() {
        let geometry = Self.portrait
        let open = SimulatorFold.travel(geometry, bend: 30, closedScale: 1.4)
        #expect(open.offset == .zero && open.scale == 1)
        let closed = SimulatorFold.travel(geometry, bend: 180, closedScale: 1.4)
        #expect(closed.offset == CGSize(width: 0, height: -75))
        #expect(abs(closed.scale - 1.4) < 1e-9)
        let half = SimulatorFold.travel(geometry, bend: 135, closedScale: 1.4)
        #expect(half.offset == CGSize(width: 0, height: -37.5))
        let wide = SimulatorFold.travel(Self.landscape, bend: 180, closedScale: 1)
        #expect(wide.offset == CGSize(width: -75, height: 0))
    }

    @Test func theClosedScaleMatchesTheStationaryHalfToTheCover() {
        // Half: 200x150 at scale 1 = long side 200; cover body 100x250 drawn at 0.8 = long side 200: no change.
        #expect(SimulatorFold.closedScale(geometry: Self.portrait, innerScale: 1, coverBody: CGSize(width: 100, height: 250), coverScale: 0.8) == 1)
        #expect(SimulatorFold.closedScale(geometry: Self.portrait, innerScale: 1, coverBody: CGSize(width: 100, height: 300), coverScale: 1) == 1.5)
        #expect(SimulatorFold.closedScale(geometry: Self.portrait, innerScale: 1, coverBody: .zero, coverScale: 1) == 1)
        #expect(SimulatorFold.closedScale(geometry: Self.portrait, innerScale: .nan, coverBody: CGSize(width: 1, height: 1), coverScale: 1) == 1)
        #expect(SimulatorFold.closedScale(geometry: Self.portrait, innerScale: 1, coverBody: CGSize(width: 1, height: 100_000), coverScale: 1)
            == SimulatorFold.maxClosedScale)
    }
}
