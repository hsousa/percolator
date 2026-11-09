import CoreGraphics
import Foundation
import PercolatorProtocol
import Testing

@testable import PercolatorUI

@Suite("SimulatorDeviceGroup", .timeLimit(.minutes(1)))
struct SimulatorDeviceGroupTests {
    private static let tall = CGSize(width: 400, height: 800)
    private static let wide = CGSize(width: 800, height: 400)

    private static func attachment(_ pixels: CGSize = SimulatorFrameLayoutTests.phonePixels) -> SimulatorAttached {
        SimulatorAttached(udid: "u", streamID: 1, width: Int(pixels.width), height: Int(pixels.height),
                          orientationDegrees: 0, ringName: "/r")
    }

    private static func state(_ degrees: Int, frames: [SimulatorFrame]? = [SimulatorFrameLayoutTests.phone],
                              foldable: Bool? = nil, hinge: Double? = nil) -> SimulatorDeviceState {
        SimulatorDeviceState(udid: "u", status: .running, orientationDegrees: degrees, foldable: foldable, hinge: hinge,
                             frames: frames)
    }

    private static func near(_ a: CGRect, _ b: CGRect, _ tolerance: CGFloat = 0.01) -> Bool {
        abs(a.minX - b.minX) < tolerance && abs(a.minY - b.minY) < tolerance
            && abs(a.width - b.width) < tolerance && abs(a.height - b.height) < tolerance
    }

    @Test func theUprightAreaIsTheSquareOfTheLargerSide() {
        #expect(SimulatorDeviceGroup.uprightArea(Self.tall) == CGSize(width: 800, height: 800))
        #expect(SimulatorDeviceGroup.uprightArea(Self.wide) == CGSize(width: 800, height: 800))
        for bad in [CGSize.zero, CGSize(width: -1, height: 10), CGSize(width: CGFloat.nan, height: 10), CGSize(width: 10, height: CGFloat.infinity)] {
            #expect(SimulatorDeviceGroup.uprightArea(bad) == .zero)
        }
    }

    @Test func theScaleFitsTheTurnedBodyOddQuartersSwapping() {
        let body = CGSize(width: 390, height: 800)
        let expected: [(CGSize, Int, CGFloat)] = [
            (Self.tall, 0, 1), (Self.tall, 90, 0.5), (Self.tall, 180, 1), (Self.tall, 270, 0.5), (Self.tall, -90, 0.5),
            (Self.wide, 0, 0.5), (Self.wide, 90, 1), (Self.wide, 180, 0.5), (Self.wide, 270, 1), (Self.wide, 360, 0.5),
        ]
        for (available, degrees, scale) in expected {
            #expect(abs(SimulatorDeviceGroup.scale(body: body, degrees: degrees, available: available) - scale) < 1e-9,
                    "\(available) at \(degrees)")
        }
    }

    @Test func degenerateSizesScaleByOne() {
        let good = CGSize(width: 100, height: 200)
        for bad in [CGSize.zero, CGSize(width: -5, height: 10), CGSize(width: CGFloat.nan, height: 10), CGSize(width: 10, height: CGFloat.infinity)] {
            #expect(SimulatorDeviceGroup.scale(body: bad, degrees: 90, available: good) == 1)
            #expect(SimulatorDeviceGroup.scale(body: good, degrees: 90, available: bad) == 1)
        }
    }

    /// The group's turned + scaled upright screen lands exactly on the final screen rect (real degrees, real area) the
    /// touch layer and focus ring use; the upright layout is the same for every orientation and the scale never grows.
    @Test(arguments: [0, 90, 180, 270])
    func theTurnedGroupsScreenIsTheTouchLayersScreen(_ degrees: Int) {
        let frames: [[SimulatorFrame]?] = [[SimulatorFrameLayoutTests.phone], nil]
        for available in [Self.tall, Self.wide, CGSize(width: 333, height: 517)] {
            for frameList in frames {
                for shows in [true, false] {
                    let state = Self.state(degrees, frames: frameList)
                    let group = SimulatorSurfaceModel.deviceGroup(device: nil, deviceState: state, attachment: Self.attachment(),
                                                                  available: available, showsFrame: shows)
                    let final = SimulatorSurfaceModel.screenLayout(device: nil, deviceState: state, attachment: Self.attachment(),
                                                                   available: available, showsFrame: shows)
                    let label = "\(available) \(degrees) frames=\(frameList != nil) shows=\(shows)"
                    #expect(group.degrees == degrees)
                    #expect(group.upright.imageRotation == 0, "drawn upright")
                    #expect(group.upright.body.origin == .zero)
                    #expect(group.scale <= 1 + 1e-9, "\(label)")
                    #expect(Self.near(group.displayed(group.upright.screen), final.screen), "\(label)")
                    #expect(Self.near(group.displayed(group.upright.body), final.body), "\(label)")
                    let upright = SimulatorSurfaceModel.deviceGroup(device: nil, deviceState: Self.state(0, frames: frameList),
                                                                    attachment: Self.attachment(), available: available,
                                                                    showsFrame: shows)
                    #expect(group.upright == upright.upright, "the upright size never depends on the orientation")
                }
            }
        }
    }

    @Test func aFoldablesUprightLayoutFollowsTheLitFrameNotTheOrientation() {
        let frames = [SimulatorFrameLayoutTests.cover, SimulatorFrameLayoutTests.inner]
        for degrees in [0, 90] {
            for (hinge, pixels, id) in [(0.0, SimulatorFrameLayoutTests.coverPixels, "cover"),
                                        (180.0, SimulatorFrameLayoutTests.innerPixels, "inner")] {
                let state = Self.state(degrees, frames: frames, foldable: true, hinge: hinge)
                let group = SimulatorSurfaceModel.deviceGroup(device: nil, deviceState: state, attachment: Self.attachment(pixels),
                                                              available: Self.tall, showsFrame: true)
                let final = SimulatorSurfaceModel.screenLayout(device: nil, deviceState: state, attachment: Self.attachment(pixels),
                                                               available: Self.tall, showsFrame: true)
                #expect(group.upright.activeFrameID == id)
                #expect(Self.near(group.displayed(group.upright.screen), final.screen), "\(id) at \(degrees)")
            }
        }
    }

    /// No usable picture size: the whole area unframed and unturned (scale 1), like `screenLayout`.
    @Test func withoutAPictureSizeTheGroupIsTheWholeAreaUnturned() {
        for attachment in [nil, SimulatorAttached(udid: "u", streamID: 1, width: 0, height: 0, orientationDegrees: 0, ringName: nil)] {
            let group = SimulatorSurfaceModel.deviceGroup(device: nil, deviceState: Self.state(90), attachment: attachment,
                                                          available: Self.tall, showsFrame: true)
            #expect(group.upright == .unframed(available: Self.tall))
            #expect(group.degrees == 0 && group.scale == 1)
            #expect(group.displayed(group.upright.screen) == CGRect(origin: .zero, size: Self.tall))
        }
        let empty = SimulatorSurfaceModel.deviceGroup(device: nil, deviceState: Self.state(90), attachment: Self.attachment(),
                                                      available: .zero, showsFrame: true)
        #expect(empty.scale == 1 && empty.upright.screen == .zero)
    }
}
