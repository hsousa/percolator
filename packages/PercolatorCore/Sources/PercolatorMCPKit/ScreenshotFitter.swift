import CoreGraphics
import Foundation
import ImageIO

/// Keeps `simulator_screenshot` images inside what model APIs take (Claude: 5 MB per image, base64 aside): a PNG over
/// `maxBytes` is scaled (long edge ≤ `maxLongEdge`, smaller still until it fits, a few tries) and re-encoded as PNG.
enum ScreenshotFitter {
    static let maxBytes = 3 * 1024 * 1024
    static let maxLongEdge = 2000
    static let attempts = 4

    /// The smaller PNG, or nil = send the original (small enough, or it can't be decoded/re-encoded).
    static func fitted(_ png: Data) -> Data? {
        guard png.count > maxBytes,
              let source = CGImageSourceCreateWithData(png as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int, width > 0, height > 0 else { return nil }
        var edge = min(maxLongEdge, max(width, height))
        var best: Data?
        for _ in 0..<attempts {
            guard let encoded = encode(source, longEdge: edge) else { break }
            if encoded.count < (best?.count ?? png.count) { best = encoded }
            if encoded.count <= maxBytes { return encoded }
            // PNG size grows about with the pixel count: shrink the edge by the square root of the excess, with a margin.
            let next = Int(Double(edge) * (Double(maxBytes) / Double(encoded.count)).squareRoot() * 0.9)
            guard next >= 1, next < edge else { break }
            edge = next
        }
        return best
    }

    private static func encode(_ source: CGImageSource, longEdge: Int) -> Data? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: longEdge,
            kCGImageSourceCreateThumbnailWithTransform: false,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }
}
