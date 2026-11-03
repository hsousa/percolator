import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Renders an icon image to a PNG at most `side` pixels on its longer edge, aspect preserved (#133). Raster images
/// (png/jpeg/heic) go through an ImageIO thumbnail (EXIF orientation applied, never upscaled); a PDF's first page and an
/// SVG (AppKit's `NSImage`, which works in the command-line daemon) are drawn into an sRGB RGBA bitmap at the side.
/// nil for anything that doesn't decode.
enum IconThumbnailRenderer {
    /// Larger sources are refused (decoding them could take hundreds of MiB): the caller then sends the original.
    static let maxSourcePixels = 8192

    static func png(from data: Data, type: String, side: Int) -> Data? {
        guard side > 0 else { return nil }
        return autoreleasepool {
            let image: CGImage?
            switch type.lowercased() {
            case "png", "jpeg", "jpg", "heic": image = raster(data, side: side)
            case "pdf": image = pdf(data, side: side)
            case "svg": image = svg(data, side: side)
            default: image = nil
            }
            return image.flatMap(encode)
        }
    }

    private static func raster(_ data: Data, side: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, width <= maxSourcePixels, height <= maxSourcePixels else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            // The longer edge as is when it's already within the side: never upscaled.
            kCGImageSourceThumbnailMaxPixelSize: min(side, max(width, height)),
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    private static func pdf(_ data: Data, side: Int) -> CGImage? {
        guard let provider = CGDataProvider(data: data as CFData), let document = CGPDFDocument(provider),
              let page = document.page(at: 1) else { return nil }
        let box = page.getBoxRect(.cropBox)
        let rotated = page.rotationAngle % 180 != 0
        let points = rotated ? CGSize(width: box.height, height: box.width) : box.size
        guard let (width, height) = fit(points, side: side), let context = bitmap(width: width, height: height) else { return nil }
        let scale = CGFloat(width) / points.width
        context.scaleBy(x: scale, y: scale)
        // At scale 1 into the page's own size: only the rotation and the box origin (getDrawingTransform never enlarges).
        context.concatenate(page.getDrawingTransform(.cropBox, rect: CGRect(origin: .zero, size: points), rotate: 0, preserveAspectRatio: true))
        context.drawPDFPage(page)
        return context.makeImage()
    }

    private static func svg(_ data: Data, side: Int) -> CGImage? {
        guard let image = NSImage(data: data), let (width, height) = fit(image.size, side: side),
              let context = bitmap(width: width, height: height) else { return nil }
        var rect = CGRect(x: 0, y: 0, width: width, height: height)
        // A vector rep rasterizes at the proposed size.
        guard let rendered = image.cgImage(forProposedRect: &rect, context: nil, hints: nil) else { return nil }
        context.draw(rendered, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    /// `size` scaled so its longer edge is `side` pixels (vectors render at the side), each edge at least 1.
    private static func fit(_ size: CGSize, side: Int) -> (Int, Int)? {
        guard size.width > 0, size.height > 0, size.width.isFinite, size.height.isFinite else { return nil }
        let scale = CGFloat(side) / max(size.width, size.height)
        return (max(1, Int((size.width * scale).rounded())), max(1, Int((size.height * scale).rounded())))
    }

    private static func bitmap(width: Int, height: Int) -> CGContext? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        return context
    }

    private static func encode(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }
}
