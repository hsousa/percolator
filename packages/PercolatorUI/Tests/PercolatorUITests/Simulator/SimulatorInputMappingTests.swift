import CoreGraphics
import Testing
import PercolatorProtocol
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct SimulatorInputMappingTests {
    static let phone = CGSize(width: 1206, height: 2622)   // portrait pixels, never rotated in the ring

    @Test func portraitLetterboxesHorizontallyAndMapsTheCentre() throws {
        let view = CGSize(width: 1000, height: 1000)
        let rect = SimulatorInputMapping.contentRect(viewSize: view, pixelSize: Self.phone, orientationDegrees: 0)
        #expect(abs(rect.height - 1000) < 0.5)
        #expect(abs(rect.midX - 500) < 0.5)
        let centre = try #require(SimulatorInputMapping.normalized(CGPoint(x: 500, y: 500), viewSize: view, pixelSize: Self.phone, orientationDegrees: 0))
        #expect(abs(centre.x - 0.5) < 0.001 && abs(centre.y - 0.5) < 0.001)
        #expect(SimulatorInputMapping.normalized(CGPoint(x: 5, y: 500), viewSize: view, pixelSize: Self.phone, orientationDegrees: 0) == nil)
    }

    @Test(arguments: [90, 270])
    func landscapeSwapsTheAspectSoTheTopLeftOfThePictureIsZeroZero(_ degrees: Int) throws {
        let view = CGSize(width: 2622, height: 1206)          // exactly the rotated picture
        let rect = SimulatorInputMapping.contentRect(viewSize: view, pixelSize: Self.phone, orientationDegrees: degrees)
        #expect(abs(rect.width - 2622) < 0.5 && abs(rect.height - 1206) < 0.5)
        let corner = try #require(SimulatorInputMapping.normalized(CGPoint(x: 1, y: 1), viewSize: view, pixelSize: Self.phone, orientationDegrees: degrees))
        #expect(corner.x < 0.001 && corner.y < 0.001)      // displayed orientation: no inverse rotation
        let right = try #require(SimulatorInputMapping.normalized(CGPoint(x: 2621, y: 603), viewSize: view, pixelSize: Self.phone, orientationDegrees: degrees))
        #expect(right.x > 0.999 && abs(right.y - 0.5) < 0.001)
    }

    @Test func upsideDownKeepsThePortraitAspect() {
        let view = CGSize(width: 603, height: 1311)
        let rect = SimulatorInputMapping.contentRect(viewSize: view, pixelSize: Self.phone, orientationDegrees: 180)
        #expect(abs(rect.width - 603) < 0.5 && abs(rect.height - 1311) < 0.5)
    }

    @Test func landscapeInAPortraitViewLetterboxesVertically() {
        let view = CGSize(width: 1000, height: 1000)
        let rect = SimulatorInputMapping.contentRect(viewSize: view, pixelSize: Self.phone, orientationDegrees: 90)
        #expect(abs(rect.width - 1000) < 0.5 && abs(rect.midY - 500) < 0.5)
        #expect(rect.height < 500)
        #expect(SimulatorInputMapping.normalized(CGPoint(x: 500, y: 5), viewSize: view, pixelSize: Self.phone, orientationDegrees: 90) == nil)
        #expect(SimulatorInputMapping.normalized(CGPoint(x: 500, y: 995), viewSize: view, pixelSize: Self.phone, orientationDegrees: 90) == nil)
    }

    @Test func anOddDegreeValueSnapsToTheNearestQuarterTurn() {
        let view = CGSize(width: 2622, height: 1206)
        let snapped = SimulatorInputMapping.contentRect(viewSize: view, pixelSize: Self.phone, orientationDegrees: -90)
        #expect(abs(snapped.width - 2622) < 0.5)
    }

    @Test func anEmptyViewOrPictureMapsNothing() {
        #expect(SimulatorInputMapping.normalized(.zero, viewSize: .zero, pixelSize: Self.phone, orientationDegrees: 0) == nil)
        #expect(SimulatorInputMapping.normalized(CGPoint(x: 5, y: 5), viewSize: CGSize(width: 10, height: 10), pixelSize: .zero, orientationDegrees: 0) == nil)
    }

    @Test func aDragLeavingThePictureIsClampedToItsEdge() {
        let view = CGSize(width: 1000, height: 1000)
        let clamped = SimulatorInputMapping.clamped(CGPoint(x: -50, y: 2000), viewSize: view, pixelSize: Self.phone, orientationDegrees: 0)
        let normalized = SimulatorInputMapping.normalized(clamped, viewSize: view, pixelSize: Self.phone, orientationDegrees: 0)
        #expect(normalized.map { $0.x == 0 && $0.y == 1 } == true)
    }

    @Test func scrollingIsOneDragDownMovesThenUpAfterIdleOrEnd() {
        var drag = SimulatorScrollDrag()
        let size = CGSize(width: 100, height: 200)
        let first = drag.scroll(at: CGPoint(x: 0.5, y: 0.5), delta: CGVector(dx: 0, dy: -20), contentSize: size, ended: false)
        #expect(first.map(\.phase) == [.down, .move])
        #expect(abs((first.last?.y ?? 0) - 0.4) < 0.001)   // 20 pt of a 200 pt picture: the finger moves up 0.1
        #expect(drag.scroll(at: .zero, delta: CGVector(dx: 0, dy: -20), contentSize: size, ended: false).map(\.phase) == [.move])
        #expect(drag.timeout().map(\.phase) == [.up])
        #expect(drag.timeout().isEmpty)                      // nothing open
        let ended = drag.scroll(at: CGPoint(x: 0.5, y: 0.5), delta: CGVector(dx: 0, dy: 5), contentSize: size, ended: true)
        #expect(ended.map(\.phase) == [.down, .move, .up])
    }

    @Test func aScrollDragNeverLeavesZeroToOne() {
        var drag = SimulatorScrollDrag()
        let touches = drag.scroll(at: CGPoint(x: 0.5, y: 0.02), delta: CGVector(dx: 0, dy: 500), contentSize: CGSize(width: 100, height: 100), ended: false)
        #expect(touches.allSatisfy { (0...1).contains($0.x) && (0...1).contains($0.y) })
    }

    @Test func oneSmallWheelNotchIsNeverATap() {
        var drag = SimulatorScrollDrag()
        let size = CGSize(width: 400, height: 800)                // a phone-sized picture
        let notch = CGVector(dx: 0, dy: 10)                       // a line wheel's one notch, ×10 by the layer
        #expect(drag.scroll(at: CGPoint(x: 0.5, y: 0.5), delta: notch, contentSize: size, ended: false).isEmpty)
        #expect(drag.isActive && !drag.isOpen)
        #expect(drag.timeout().isEmpty)                           // idle: the short travel is dropped, nothing touched
        #expect(!drag.isActive)
        #expect(drag.scroll(at: CGPoint(x: 0.5, y: 0.5), delta: notch, contentSize: size, ended: true).isEmpty)
    }

    @Test func travelAddsUpUntilTheDragOpensFromWhereItStarted() throws {
        var drag = SimulatorScrollDrag()
        let size = CGSize(width: 400, height: 800)
        #expect(drag.scroll(at: CGPoint(x: 0.5, y: 0.5), delta: CGVector(dx: 0, dy: 10), contentSize: size, ended: false).isEmpty)
        let opened = drag.scroll(at: CGPoint(x: 0.9, y: 0.9), delta: CGVector(dx: 0, dy: 10), contentSize: size, ended: false)
        #expect(opened.map(\.phase) == [.down, .move])
        let down = try #require(opened.first)
        #expect(abs(down.x - 0.5) < 0.001 && abs(down.y - 0.5) < 0.001)          // the first event's pointer
        #expect(abs((opened.last?.y ?? 0) - 0.525) < 0.001)                      // both notches' travel
        #expect(drag.scroll(at: .zero, delta: CGVector(dx: 0, dy: 1), contentSize: size, ended: false).map(\.phase) == [.move])
        #expect(drag.timeout().map(\.phase) == [.up])
    }

    @Test func anEndWithNothingOpenSendsNothingAndTheUpLiftsWhereTheFingerIs() {
        var drag = SimulatorScrollDrag()
        let size = CGSize(width: 100, height: 100)
        _ = drag.scroll(at: CGPoint(x: 0.5, y: 0.5), delta: CGVector(dx: 10, dy: 0), contentSize: size, ended: false)
        let up = drag.timeout()
        #expect(abs((up.first?.x ?? 0) - 0.6) < 0.001)
        #expect(drag.scroll(at: CGPoint(x: 0.5, y: 0.5), delta: .zero, contentSize: size, ended: true).isEmpty)
        #expect(drag.scroll(at: CGPoint(x: 0.5, y: 0.5), delta: CGVector(dx: 1, dy: 1), contentSize: .zero, ended: false).isEmpty)
    }
}
