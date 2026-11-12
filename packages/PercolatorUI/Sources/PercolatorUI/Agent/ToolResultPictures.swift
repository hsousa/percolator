import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import PercolatorProtocol

/// A tool result's pictures (#318, `ToolResult.images`: the daemon's small thumbnails) as images for its tool row;
/// undecodable ones are skipped. Decoded once per picture: `ToolBody` re-evaluates on every render and row measurement,
/// so decodes live in a bounded cache keyed by the tool call id + full-content SHA-256.
@MainActor
enum ToolResultPictures {
    private final class Box { let image: CGImage?; init(_ image: CGImage?) { self.image = image } }

    private static let cache: NSCache<NSString, Box> = {
        let cache = NSCache<NSString, Box>()
        cache.countLimit = 64
        return cache
    }()

    /// Decodes performed (cache misses); the test seam for "decoded once".
    private(set) static var decodeCount = 0

    static func images(of result: ToolResult) -> [CGImage] {
        pictures(of: result).map(\.image)
    }

    /// The decodable pictures with the bytes they came from (the viewer sheet shows the bytes, #477).
    static func pictures(of result: ToolResult) -> [(image: CGImage, data: Data)] {
        (result.images ?? []).compactMap { picture in cachedImage(picture, toolUseID: result.toolUseID).map { ($0, picture.data) } }
    }

    static func image(_ picture: ToolResultImage) -> CGImage? {
        decodeCount += 1
        guard let source = CGImageSourceCreateWithData(picture.data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    private static func cachedImage(_ picture: ToolResultImage, toolUseID: String) -> CGImage? {
        // A full-content digest: `Data.hashValue` samples a prefix, so pictures sharing a header could collide.
        let digest = SHA256.hash(data: picture.data).map { String($0, radix: 16) }.joined(separator: ",")
        let key = "\(toolUseID)|\(picture.data.count)|\(digest)" as NSString
        if let box = cache.object(forKey: key) { return box.image }
        let image = image(picture)
        cache.setObject(Box(image), forKey: key)
        return image
    }
}
