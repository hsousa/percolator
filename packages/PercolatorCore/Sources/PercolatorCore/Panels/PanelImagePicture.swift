import CoreGraphics
import Foundation
import ImageIO
import PercolatorProtocol
import UniformTypeIdentifiers

/// Fetched bytes as a picture a client may draw (ADR 0071): PNG, JPEG, WebP, HEIC or GIF by what they are, never by what the
/// server called them. An animated GIF goes as it is within `PanelImage.maxBytes` and `maxAnimatedPixels`, else its first
/// frame; anything else becomes one PNG or JPEG within `PanelImage.longEdge`.
enum PanelImagePicture {
    /// Read from the header, before anything is decoded.
    static let maxPixels = 1 << 26
    /// An animation's canvas: a client holds decoded frames.
    static let maxAnimatedPixels = 1 << 22
    private static let types: [UTType] = [.png, .jpeg, .webP, .heic, .heif, .gif]

    @concurrent static func prepared(_ data: Data) async throws(PanelImageProblem) -> Data { try prepare(data) }

    static func prepare(_ data: Data) throws(PanelImageProblem) -> Data {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, options), CGImageSourceGetCount(source) >= 1,
              let type = (CGImageSourceGetType(source) as String?).flatMap({ UTType($0) }), types.contains(type)
        else { throw .failed("It isn't a PNG, JPEG, WebP, HEIC or GIF picture") }
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0
        else { throw .failed("The picture couldn't be read") }
        let (pixels, overflow) = width.multipliedReportingOverflow(by: height)
        guard !overflow, pixels <= maxPixels else { throw .failed("The picture is too large") }
        let isStill = CGImageSourceGetCount(source) == 1
        let fits = data.count <= PanelImage.maxBytes
        if type == .gif, !isStill, fits, pixels <= maxAnimatedPixels { return data }
        let longEdge = PanelImage.longEdge(width: width, height: height)
        if isStill, fits, type == .png || type == .jpeg, max(width, height) <= longEdge { return data }
        return try still(source, longEdge: longEdge, hasAlpha: properties[kCGImagePropertyHasAlpha] as? Bool ?? false)
    }

    private static func still(_ source: CGImageSource, longEdge: Int, hasAlpha: Bool) throws(PanelImageProblem) -> Data {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: longEdge, kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { throw .failed("The picture couldn't be read") }
        // Noise with alpha can be larger as a PNG than a frame holds: then a JPEG.
        for type in hasAlpha ? [UTType.png, .jpeg] : [.jpeg] {
            if let data = encoded(image, as: type), data.count <= PanelImage.maxBytes { return data }
        }
        throw .failed("The picture is too large")
    }

    private static func encoded(_ image: CGImage, as type: UTType) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: ImageResizer.jpegQuality] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}
