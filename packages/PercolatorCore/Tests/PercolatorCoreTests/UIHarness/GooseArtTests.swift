import CoreGraphics
import Foundation
import ImageIO
@testable import PercolatorUIHarnessKit
import Testing

/// The Goose Alarm mascot (#1208): its path data, the PNGs and app icon drawn from it, the app's generated `Goose.swift`.
@Suite(.timeLimit(.minutes(1))) struct GooseArtTests {
    // MARK: Path data

    @Test func aShapeReadsAbsoluteMoveLineCurveClose() throws {
        let shape = try #require(GooseShape(svg: "M1 2 L3 4 C5 6 7 8 9 10 Z M11 12 L13 14 Z"))
        #expect(shape.ops == "MLCZMLZ")
        #expect(shape.points == [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14])
    }

    @Test func aShapeReadsCommasNegativesAndDecimalsWithoutSpaces() throws {
        let shape = try #require(GooseShape(svg: "M-1.5,2L3.25 .5C1,2,3,4,5,6Z"))
        #expect(shape.ops == "MLCZ")
        #expect(shape.points == [-1.5, 2, 3.25, 0.5, 1, 2, 3, 4, 5, 6])
    }

    @Test(arguments: ["", "L1 2", "M1", "M1 2 L3", "M1 2 C1 2 3 4", "M1 2 A1 1 0 0 1 3 4", "M1 2 l3 4", "M1 2 L3 x"])
    func aShapeRefusesWhatItCannotDraw(_ svg: String) {
        #expect(GooseShape(svg: svg) == nil)
    }

    @Test func aShapeMovesAndScales() throws {
        let shape = try #require(GooseShape(svg: "M10 20 L30 40 Z"))
        let moved = shape.transformed(scale: 0.5, dx: -2, dy: 4)
        #expect(moved.ops == "MLZ")
        #expect(moved.points == [3, 14, 13, 24])
    }

    @Test func anEllipseIsFourCurvesThroughItsExtremes() throws {
        let shape = try #require(GooseShape(svg: GooseArt.ellipse(50, 40, 10, 5)))
        #expect(shape.ops == "MCCCCZ")
        #expect(Array(shape.points.prefix(2)) == [60, 40])
        #expect(Array(shape.points[6..<8]) == [50, 45])
        #expect(Array(shape.points[12..<14]) == [40, 40])
        #expect(Array(shape.points[18..<20]) == [50, 35])
    }

    @Test(arguments: GooseArt.Pose.allCases)
    func everyPoseIsDrawnOnTheGrid(_ pose: GooseArt.Pose) {
        let layers = GooseArt.layers(pose)
        #expect(layers.count >= 8)
        for layer in layers {
            #expect(layer.fill != nil || layer.stroke != nil)
            #expect(layer.stroke == nil || layer.width > 0)
            #expect(layer.shape.points.allSatisfy { (-1...101).contains($0) }, "\(pose) leaves the 100-point grid")
        }
    }

    // MARK: Pictures

    @Test func theGoosePictureIsAWhiteGooseOnTransparency() throws {
        for size in [64, 192] {
            let image = try Self.image(GooseArt.png(.idle, size: size))
            #expect(image.width == size && image.height == size)
            let pixels = Self.pixels(image)
            let scale = Double(size) / 100
            #expect(pixels.at(x: 2 * scale, y: 98 * scale).alpha == 0, "the corner shows through")
            let belly = pixels.at(x: 74 * scale, y: 64 * scale)
            #expect(belly.alpha == 255 && belly.red > 230 && belly.green > 230 && belly.blue > 230, "a white chest")
            let beak = pixels.at(x: 88 * scale, y: 18 * scale)
            #expect(beak.red > 200 && beak.blue < 100, "an orange beak")
        }
    }

    @Test func theIconIsTheGooseOnAnOpaqueTealSquare() throws {
        let image = try Self.image(GooseArt.iconPNG(size: 180))
        #expect(image.width == 180 && image.height == 180)
        let pixels = Self.pixels(image)
        #expect(pixels.at(x: 1, y: 1).alpha == 255, "opaque: iOS rounds the corners itself")
        let sky = pixels.at(x: 12, y: 30)
        #expect(sky.alpha == 255 && sky.green > sky.red + 60, "teal")
    }

    @Test func theDiffPictureIsTheIdleGoose() {
        #expect(DemoFiles.goosePNG(size: 64) == GooseArt.png(.idle, size: 64))
    }

    // MARK: The app

    @Test func theAppDrawsEveryPoseFromTheSameData() throws {
        let source = GooseArt.swiftSource()
        for pose in GooseArt.Pose.allCases {
            #expect(source.contains("case \(pose.rawValue)"))
            for layer in GooseArt.layers(pose) {
                #expect(source.contains("\"\(layer.shape.ops)\""))
            }
        }
        let app = DemoFiles.app(try DemoWorld.load().goose)
        for use in ["GooseView(pose: .idle)", "GooseView(pose: .honk)", "GooseView(pose: .sideEye)", "GooseView(pose: .flap)",
                    "GooseView(pose: .sleep)"] {
            #expect(app.contains(use), "the app never shows \(use)")
        }
    }

    /// Deleting the last alarm crashed (a `ForEach($alarms)` binding read the removed index), so the sleeping goose's
    /// empty state was never reachable; the ringing screen read `alarms[0]` of an empty list.
    @Test func theAppSurvivesAnEmptyAlarmList() throws {
        let app = DemoFiles.app(try DemoWorld.load().goose)
        #expect(!app.contains("ForEach($alarms)"))
        #expect(!app.contains("alarms[0]"))
        #expect(app.contains("if alarms.isEmpty"))
    }

    @Test func theRepoHoldsTheGooseSource() throws {
        let world = try DemoWorld.load()
        let files = DemoFiles.repo(try #require(world.project(named: "Goose Alarm")), world: world)
        #expect(files["Sources/Goose.swift"] == Data(GooseArt.swiftSource().utf8))
    }

    @Test func theAppNamesItsIcon() throws {
        let data = try DemoFiles.infoPlist(bundleID: "com.example.Goose", sdkVersion: "27.0")
        let plist = try #require(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        let icons = try #require(plist["CFBundleIcons"] as? [String: Any])
        let primary = try #require(icons["CFBundlePrimaryIcon"] as? [String: Any])
        #expect(primary["CFBundleIconFiles"] as? [String] == ["AppIcon60x60"])
        #expect(DemoFiles.appIcons.map(\.name) == ["AppIcon60x60@2x.png", "AppIcon60x60@3x.png"])
        #expect(DemoFiles.appIcons.map(\.size) == [120, 180])
    }

    // MARK: Helpers

    static func image(_ data: Data) throws -> CGImage {
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        return try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    }

    struct Pixels {
        let bytes: [UInt8]
        let width: Int

        /// The pixel at (`x`, `y`), y down; colours un-premultiplied.
        func at(x: Double, y: Double) -> (red: Int, green: Int, blue: Int, alpha: Int) {
            let offset = (Int(y) * width + Int(x)) * 4
            let alpha = Int(bytes[offset + 3])
            guard alpha > 0 else { return (0, 0, 0, 0) }
            let channel = { (index: Int) in Int(bytes[offset + index]) * 255 / alpha }
            return (channel(0), channel(1), channel(2), alpha)
        }
    }

    static func pixels(_ image: CGImage) -> Pixels {
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        bytes.withUnsafeMutableBytes { buffer in
            let context = CGContext(
                data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            context?.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return Pixels(bytes: bytes, width: image.width)
    }
}
