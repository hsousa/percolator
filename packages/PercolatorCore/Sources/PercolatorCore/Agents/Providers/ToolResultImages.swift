import CoreGraphics
import Foundation
import ImageIO
import PercolatorProtocol

/// Pictures as `ToolResult.images`, for every provider: each of Claude's `tool_result` base64 blocks (#318,
/// `source.type == "base64"`) and Codex's generated image (#1310), ≤ `maxSourceBytes` decoded, becomes a JPEG thumbnail, long edge ≤ `ToolResultImage.maxLongEdge` (never enlarged), kept
/// when ≤ `ToolResultImage.maxBytes`; at most `maxCount`. Undecodable, non-image or URL blocks are skipped. Declared size > `maxPixels`/`maxDimension` is skipped undecoded. Pure (ImageIO
/// only), so live and rebuilt transcripts agree.
enum ToolResultImages {
    static let maxSourceBytes = 16 * 1024 * 1024
    /// Declared-size caps, checked from the header before any pixel is decoded (a tiny PNG can declare 30000x30000 = GBs; 16-bit PNG at 64 Mi px was ~512 MB).
    /// 16 megapixels (4096x4096): realistic retina screenshots are <= 15 MP; a 16-bit RGBA decode of 16 Mi px is ~128 MB.
    static let maxPixels = 4096 * 4096
    static let maxDimension = 32_768

    static func isWithinPixelLimit(width: Int, height: Int) -> Bool {
        width > 0 && height > 0 && width <= maxDimension && height <= maxDimension && width * height <= maxPixels
    }

    static func images(of content: JSONValue) -> [ToolResultImage]? {
        guard case .array(let blocks) = content else { return nil }
        var images: [ToolResultImage] = []
        for block in blocks where block["type"]?.stringValue == "image" {
            guard images.count < ToolResultImage.maxCount else { break }
            if let thumbnail = thumbnail(ofBlock: block) { images.append(thumbnail) }
        }
        return images.isEmpty ? nil : images
    }

    /// The thumbnail of one `image` block, nil when it can't be shown (not base64, too big, undecodable).
    static func thumbnail(ofBlock block: JSONValue) -> ToolResultImage? {
        guard block["source"]?["type"]?.stringValue == "base64", let base64 = block["source"]?["data"]?.stringValue else { return nil }
        return thumbnail(base64: base64)
    }

    static func thumbnail(base64: String) -> ToolResultImage? {
        guard base64.utf8.count <= maxSourceBytes / 3 * 4 + 4, let data = Data(base64Encoded: base64) else { return nil }
        return thumbnail(data)
    }

    /// The picture in the file at `path`: only an absolute path to a regular file (never a link, pipe or device) of at
    /// most `maxSourceBytes`.
    static func thumbnail(atPath path: String) -> ToolResultImage? {
        guard path.hasPrefix("/"), let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              attributes[.type] as? FileAttributeType == .typeRegular, let size = attributes[.size] as? Int, size <= maxSourceBytes,
              let data = FileManager.default.contents(atPath: path) else { return nil }
        return thumbnail(data)
    }

    static func thumbnail(_ data: Data) -> ToolResultImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              isWithinPixelLimit(width: width, height: height) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: min(ToolResultImage.maxLongEdge, max(width, height)),
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, "public.jpeg" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.75] as CFDictionary)
        guard CGImageDestinationFinalize(destination), output.length <= ToolResultImage.maxBytes else { return nil }
        return ToolResultImage(mimeType: "image/jpeg", data: output as Data, width: image.width, height: image.height)
    }
}
