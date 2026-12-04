import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// #1255: simctl captures a screen upright as the app draws it; clients, `uiTree` and touches use the portrait picture
/// turned by the device (`SimulatorService.orientation(udid:)`). A portrait capture of a screen shown turned (an app that
/// stayed portrait on a turned device) is turned the same way; a landscape one already shows the turn (the app turned).
enum SimulatorScreenshotTurn {
    /// The clockwise turn (90/180/270) `png` needs to match a picture shown turned by `degrees`; nil = none.
    static func needed(degrees: Int, width: Int, height: Int) -> Int? {
        guard [90, 180, 270].contains(degrees), height > width else { return nil }
        return degrees
    }

    /// `png` turned clockwise by `degrees` as a PNG; nil when it can't be decoded or re-encoded (the caller keeps it).
    static func turned(_ png: Data, degrees: Int) -> Data? {
        guard let source = CGImageSourceCreateWithData(png as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let sideways = degrees == 90 || degrees == 270
        let width = sideways ? image.height : image.width
        let height = sideways ? image.width : image.height
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: image.colorSpace ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        // CoreGraphics turns counter-clockwise about the bottom-left origin: move the origin to the centre, turn
        // clockwise (negative angle), draw centred.
        context.translateBy(x: CGFloat(width) / 2, y: CGFloat(height) / 2)
        context.rotate(by: -CGFloat(degrees) * .pi / 180)
        context.draw(image, in: CGRect(x: -CGFloat(image.width) / 2, y: -CGFloat(image.height) / 2,
                                       width: CGFloat(image.width), height: CGFloat(image.height)))
        guard let turned = context.makeImage() else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, turned, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    /// The pixel size of `png`, nil when undecodable.
    static func size(_ png: Data) -> (width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithData(png as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return (width, height)
    }
}
