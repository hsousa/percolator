#if os(macOS)
import AppKit
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

@MainActor @Suite struct SimulatorInputLayerTests {
    static let attached = SimulatorAttached(udid: "u", streamID: 1, width: 100, height: 200, orientationDegrees: 0, ringName: "/r")

    @Test func theLayerLiesOnlyOverAShownUncoveredPicture() {
        let ring = SimulatorStream.Mode.ring(name: "/r", generation: 1)
        #expect(SimulatorSurfaceModel.inputPixelSize(overlay: .none, mode: ring, attachment: Self.attached) == CGSize(width: 100, height: 200))
        #expect(SimulatorSurfaceModel.inputPixelSize(overlay: .none, mode: .lane(streamID: 1), attachment: Self.attached) != nil)
        #expect(SimulatorSurfaceModel.inputPixelSize(overlay: .fused, mode: ring, attachment: Self.attached) == nil)
        #expect(SimulatorSurfaceModel.inputPixelSize(overlay: .none, mode: .waiting, attachment: Self.attached) == nil)
        #expect(SimulatorSurfaceModel.inputPixelSize(overlay: .none, mode: .noPicture, attachment: Self.attached) == nil)
        #expect(SimulatorSurfaceModel.inputPixelSize(overlay: .none, mode: ring, attachment: nil) == nil)
        let sizeless = SimulatorAttached(udid: "u", streamID: 1, width: 0, height: 0, orientationDegrees: 0, ringName: nil)
        #expect(SimulatorSurfaceModel.inputPixelSize(overlay: .none, mode: ring, attachment: sizeless) == nil)
    }

    @Test(arguments: [0, 90, 180, 270])
    func ringAndLanePicturesTurnByTheDeviceStateLikeTheTouchLayer(_ degrees: Int) {
        let state = SimulatorDeviceState(udid: "u", status: .running, capabilities: ["hid"], orientationDegrees: degrees)
        #expect(SimulatorSurfaceModel.picture(mode: .ring(name: "/r", generation: 3), deviceState: state)
            == .ring(name: "/r", generation: 3, degrees: degrees))
        #expect(SimulatorSurfaceModel.picture(mode: .lane(streamID: 1), deviceState: state) == .lane(degrees: degrees))
        #expect(SimulatorSurfaceModel.pictureDegrees(state) == degrees)
        #expect(SimulatorSurfaceModel.picture(mode: .waiting, deviceState: state) == .none)
        #expect(SimulatorSurfaceModel.pictureDegrees(nil) == 0)
    }

    /// The rotated picture view and the touch mapping put the picture in the same rect: a tap lands where it is drawn.
    @Test(arguments: [0, 90, 180, 270])
    func thePictureViewAndTheTouchMappingAgreeOnThePicturesRect(_ degrees: Int) {
        let pixels = CGSize(width: 1206, height: 2622)
        let content = CALayer()
        let host = RotatedLayerHostView(content: content)
        host.frame = NSRect(x: 0, y: 0, width: 900, height: 500)
        host.degrees = degrees
        host.layout()
        // `contentsGravity = .resizeAspect` inside the content layer's (turned) bounds.
        let bounds = content.bounds
        let scale = min(bounds.width / pixels.width, bounds.height / pixels.height)
        let fitted = CGRect(x: (bounds.width - pixels.width * scale) / 2, y: (bounds.height - pixels.height * scale) / 2,
                            width: pixels.width * scale, height: pixels.height * scale)
        let drawn = content.convert(fitted, to: host.layer)
        let mapped = SimulatorInputMapping.contentRect(viewSize: host.bounds.size, pixelSize: pixels, orientationDegrees: degrees)
        #expect(abs(drawn.width - mapped.width) < 0.5 && abs(drawn.height - mapped.height) < 0.5)
        #expect(abs(drawn.midX - mapped.midX) < 0.5 && abs(drawn.midY - mapped.midY) < 0.5)
        if degrees == 90 || degrees == 270 { #expect(mapped.width > mapped.height) }
    }

    final class Touches { var values: [SimulatorTouch] = [] }

    /// A 100 x 200 view showing a 100 x 200 picture, inside a window (events carry window coordinates, y up).
    private func makeView(enabled: Bool = true) -> (SimulatorInputView, NSWindow, Touches) {
        let touches = Touches()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 200), styleMask: .borderless, backing: .buffered, defer: true)
        let view = SimulatorInputView(frame: NSRect(x: 0, y: 0, width: 100, height: 200))
        window.contentView = view
        view.pixelSize = CGSize(width: 100, height: 200)
        view.isEnabled = enabled
        view.send = { touches.values.append($0) }
        return (view, window, touches)
    }

    private func mouse(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat, in window: NSWindow) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: y), modifierFlags: [], timestamp: 0,
                           windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    }

    @Test func aClickAndDragMapTopLeftAndClampAtTheEdge() throws {
        let (view, window, touches) = makeView()
        view.mouseDown(with: mouse(.leftMouseDown, 50, 150, in: window))     // y up: 50 pt from the top
        view.mouseDragged(with: mouse(.leftMouseDragged, -40, 300, in: window))
        view.mouseUp(with: mouse(.leftMouseUp, -40, 300, in: window))
        #expect(touches.values.map(\.phase) == [.down, .move, .up])
        let down = try #require(touches.values.first)
        #expect(abs(down.x - 0.5) < 0.001 && abs(down.y - 0.25) < 0.001)
        #expect(touches.values.dropFirst().allSatisfy { $0.x == 0 && $0.y == 0 })
        #expect(touches.values.allSatisfy { $0.pointer == 0 })
    }

    @Test func aDisabledViewStartsNothingButADragStartedBeforeStillLifts() {
        let (view, window, touches) = makeView(enabled: false)
        view.mouseDown(with: mouse(.leftMouseDown, 50, 150, in: window))
        view.mouseUp(with: mouse(.leftMouseUp, 50, 150, in: window))
        #expect(touches.values.isEmpty)
        view.isEnabled = true
        view.mouseDown(with: mouse(.leftMouseDown, 50, 150, in: window))
        view.isEnabled = false
        view.mouseUp(with: mouse(.leftMouseUp, 50, 150, in: window))
        #expect(touches.values.map(\.phase) == [.down, .up])
    }

    @Test func aDownInTheLetterboxIsIgnored() {
        let (view, window, touches) = makeView()
        view.pixelSize = CGSize(width: 100, height: 100)                     // square picture: 50 pt bands above and below
        view.mouseDown(with: mouse(.leftMouseDown, 50, 190, in: window))
        view.mouseDragged(with: mouse(.leftMouseDragged, 50, 100, in: window))
        #expect(touches.values.isEmpty)
    }

    @Test func goingAwayMidDragLiftsTheTouch() {
        let (view, window, touches) = makeView()
        view.mouseDown(with: mouse(.leftMouseDown, 50, 150, in: window))
        view.liftAll()
        #expect(touches.values.map(\.phase) == [.down, .up])
        view.liftAll()
        #expect(touches.values.count == 2)
    }
}
#endif
