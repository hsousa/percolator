#if os(macOS)
import AppKit
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

/// The device group hosted for real (#349): SwiftUI turns and scales an `NSViewRepresentable` through its host's layer
/// transform (the picture NSView's own frame never changes), and the drawn picture lands on the touch layer's rect.
@MainActor @Suite(.timeLimit(.minutes(1))) struct SimulatorDeviceGroupHostedTests {
    private static let area = CGSize(width: 400, height: 820)

    private static func group(_ degrees: Int) -> (SimulatorDeviceGroup, SimulatorFrameLayout) {
        let state = SimulatorDeviceState(udid: "u", status: .running, orientationDegrees: degrees,
                                         frames: [SimulatorFrameLayoutTests.phone])
        let attachment = SimulatorAttached(udid: "u", streamID: 1, width: 1080, height: 2340, orientationDegrees: 0, ringName: "/r")
        return (SimulatorSurfaceModel.deviceGroup(device: nil, deviceState: state, attachment: attachment, available: area,
                                                  showsFrame: true),
                SimulatorSurfaceModel.screenLayout(device: nil, deviceState: state, attachment: attachment, available: area,
                                                   showsFrame: true))
    }

    @Test func aTurnNeverChangesThePicturesNSViewFrameAndDrawsItOnTheTouchRect() async throws {
        let box = GroupBox(group: Self.group(0).0)
        let probe = GroupPictureProbe.Counter()
        let hosting = NSHostingView(rootView: GroupHost(box: box, counter: probe))
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: Self.area), styleMask: .borderless, backing: .buffered,
                              defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        hosting.frame = CGRect(origin: .zero, size: Self.area)
        var first: CGRect?
        for degrees in [0, 90, 180, 270, 0] {
            let (group, final) = Self.group(degrees)
            box.group = group
            hosting.layoutSubtreeIfNeeded()
            for _ in 0..<5 { await Task.yield() }
            hosting.layoutSubtreeIfNeeded()
            CATransaction.flush()
            let view = try #require(probe.view)
            first = first ?? view.frame
            #expect(view.frame == first, "the picture's NSView frame is the upright one at \(degrees)")
            let layer = try #require(view.layer)
            let root = try #require(hosting.layer)
            let drawn = root.convert(layer.bounds, from: layer)
            #expect(abs(drawn.width - final.screen.width) < 0.5 && abs(drawn.height - final.screen.height) < 0.5,
                    "drawn \(drawn) vs touch \(final.screen) at \(degrees)")
            #expect(abs(drawn.midX - final.screen.midX) < 0.5 && abs(drawn.midY - final.screen.midY) < 0.5)
        }
        #expect(probe.made == 1 && probe.dismantled == 0)
    }
}

@MainActor @Observable private final class GroupBox {
    var group: SimulatorDeviceGroup
    init(group: SimulatorDeviceGroup) { self.group = group }
}

private struct GroupHost: View {
    let box: GroupBox
    let counter: GroupPictureProbe.Counter

    var body: some View {
        SimulatorFramedScreen(group: box.group, showsFrame: true, frame: nil, deviceName: "iPhone",
                              loadImage: { _ in nil }, screen: { GroupPictureProbe(counter: counter) })
    }
}

/// Stands in for the ring/video view: keeps its NSView and counts makes/dismantles.
private struct GroupPictureProbe: NSViewRepresentable {
    @MainActor final class Counter {
        var made = 0
        var dismantled = 0
        var view: NSView?
    }

    let counter: Counter

    func makeNSView(context: Context) -> NSView {
        counter.made += 1
        let view = NSView()
        view.wantsLayer = true
        counter.view = view
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    static func dismantleNSView(_ nsView: NSView, coordinator: Counter) { coordinator.dismantled += 1 }

    func makeCoordinator() -> Counter { counter }
}
#endif
