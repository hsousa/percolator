import CoreGraphics
import PercolatorProtocol
import SwiftUI
import Testing

@testable import PercolatorUI

/// The two halves of a foldable's inner screen meet without a line between them, wherever the hinge falls on the pixel
/// grid.
@Suite("SimulatorFoldSeam", .timeLimit(.minutes(1)))
@MainActor struct SimulatorFoldSeamTests {
    /// The lowest green level (0...255) in a white device drawn over red: anything under white is the backdrop leaking.
    private static func lowestGreen(size: CGSize, degrees: Int, bend: Double, zoom: CGFloat) throws -> UInt8 {
        let body = CGRect(origin: .zero, size: size)
        let layout = SimulatorFrameLayout(body: body, screen: body, screenCornerRadius: 0, bodyCornerRadius: 0,
                                          usesImage: false, activeFrameID: nil, imageRotation: 0)
        let geometry = try #require(SimulatorFold.Geometry(layout, degrees: degrees))
        let turned = degrees % 180 == 0 ? size : CGSize(width: size.height, height: size.width)
        let view = SimulatorFramedScreen(
            group: SimulatorDeviceGroup(upright: layout, degrees: degrees, available: turned), showsFrame: false, frame: nil,
            deviceName: "iPhone Duo", loadImage: { _ in nil }, fold: SimulatorFoldLook(geometry: geometry, bend: bend),
            mirror: AnyView(Color.white)) { Color.white }
            .scaleEffect(zoom)
            .background(Color(.sRGB, red: 1, green: 0, blue: 0))
        let renderer = ImageRenderer(content: view)
        renderer.scale = 1
        let image = try #require(renderer.cgImage)
        let width = image.width, height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        try pixels.withUnsafeMutableBytes { buffer in
            let context = try #require(CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                                 bytesPerRow: width * 4, space: space,
                                                 bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        // The middle of the device, across the hinge: clear of its outer edges at every zoom and bend here.
        var lowest = UInt8.max
        for y in (height / 2 - 8)...(height / 2 + 8) {
            for x in (width / 2 - 8)...(width / 2 + 8) { lowest = min(lowest, pixels[(y * width + x) * 4 + 1]) }
        }
        return lowest
    }

    @Test(arguments: [0, 90, 180, 270], [(0.0, 1.0), (0, 0.25), (0, 1.37), (20, 1), (30, 1)])
    func nothingShowsThroughAtTheHinge(_ degrees: Int, _ look: (bend: Double, zoom: Double)) throws {
        for size in [CGSize(width: 201, height: 301), CGSize(width: 301, height: 201), CGSize(width: 200, height: 300.6)] {
            let green = try Self.lowestGreen(size: size, degrees: degrees, bend: look.bend, zoom: look.zoom)
            #expect(green >= 253, "\(size) at \(degrees), bend \(look.bend), zoom \(look.zoom)")
        }
    }

    /// The overlap lies under the moving half; swung past upright that half no longer covers it, so it is gone.
    @Test func theStationaryHalfReachesUnderTheMovingOneOnlyWhileCovered() {
        let body = CGRect(x: 0, y: 0, width: 300, height: 200)
        let overlap = SimulatorFold.seamOverlap
        var geometry = SimulatorFold.Geometry(body: body, screen: body)
        #expect(geometry.drawnRect(.stationary, bend: 0) == CGRect(x: 150 - overlap, y: 0, width: 150 + overlap, height: 200))
        #expect(geometry.drawnRect(.moving, bend: 0) == geometry.movingHalf)
        #expect(geometry.drawnRect(.stationary, bend: 180) == geometry.stationaryHalf)
        geometry.movesFirst = false
        #expect(geometry.drawnRect(.stationary, bend: 0) == CGRect(x: 0, y: 0, width: 150 + overlap, height: 200))
        let tall = CGRect(x: 0, y: 0, width: 200, height: 300)
        let portrait = SimulatorFold.Geometry(body: tall, screen: tall)
        #expect(portrait.drawnRect(.stationary, bend: 0) == CGRect(x: 0, y: 150 - overlap, width: 200, height: 150 + overlap))
    }
}
