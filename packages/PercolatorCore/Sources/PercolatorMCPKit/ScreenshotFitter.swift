import CoreGraphics
import Foundation
import ImageIO

/// Keeps screenshot tool images (simulator, browser #318) inside what model APIs take (Claude: 5 MB per image, base64 aside):
/// a PNG over `maxBytes` is scaled (long edge ≤ `maxLongEdge`, smaller still until it fits, a few tries) and re-encoded as PNG.
enum ScreenshotFitter {
    static let maxBytes = 3 * 1024 * 1024
    static let maxLongEdge = 2000
    static let attempts = 4
    /// The budget for one tool-result line (8 MiB): the browser host's CDP reply cap (a larger reply never reaches the
    /// tool) and what MCP clients practically take in one message. Not the kit's `LineSplitter` limit (that bounds stdin requests).
    static let lineLimit = 8 << 20
    /// Room for the JSON-RPC envelope and the result's text part around the base64 image.
    static let envelopeAllowance = 4 * 1024
    /// Past this even the unfittable original is refused by the browser tool: its base64 plus `envelopeAllowance` stays under `lineLimit`.
    static let hardLimit = (lineLimit - envelopeAllowance) * 3 / 4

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

    /// What a screenshot tool sends: the PNG (fitted when over `maxBytes`) and the note after its subject: " WxH pixels"
    /// (from the IHDR; none for an odd PNG) and ", scaled down from W0xH0 to fit the image size limit" when fitted.
    static func fit(_ captured: Data) -> (png: Data, note: String) {
        let fitted = fitted(captured)
        let png = fitted ?? captured
        let size = SimulatorFormat.pngSize(png).map { " \($0.width)x\($0.height) pixels" } ?? ""
        let scaled = fitted == nil ? "" : SimulatorFormat.pngSize(captured).map {
            ", scaled down from \($0.width)x\($0.height) to fit the image size limit"
        } ?? ", scaled down to fit the image size limit"
        return (png, size + scaled)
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

extension ScreenshotFitter {
    /// Pixel size of any image ImageIO can read (the JPEG fallback's note), nil when it can't be read.
    static func imageSize(_ data: Data) -> (width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int, width > 0, height > 0 else { return nil }
        return (width, height)
    }

    static func isJPEG(_ data: Data) -> Bool { data.starts(with: [0xFF, 0xD8, 0xFF]) }
}
