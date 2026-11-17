import CoreGraphics
import Foundation
import ImageIO
import PercolatorProtocol

/// A tool result's pictures (#318, `ToolResult.images`: the daemon's small thumbnails) as images for its tool row;
/// undecodable ones are skipped. Decoded once per picture: `ToolBody` re-evaluates on every render and row measurement,
/// so decodes live in a bounded cache keyed by the picture's slot, confirmed by its bytes.
@MainActor
enum ToolResultPictures {
    /// The bytes are kept to confirm a hit: the key can't tell two pictures of one slot apart (tool call ids repeat across
    /// sessions and hosts). They share the result's storage, so this costs no copy.
    private final class Box {
        let data: Data
        let image: CGImage?
        init(_ data: Data, _ image: CGImage?) { self.data = data; self.image = image }
    }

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
        (result.images ?? []).enumerated().compactMap { index, picture in
            cachedImage(picture, slot: "\(result.toolUseID)|\(index)").map { ($0, picture.data) }
        }
    }

    /// One picture of a result, by its slot (`<tool call>|<index>`): a drawn tool row's (`PictureSlot`).
    static func image(_ picture: ToolResultImage, slot: String) -> CGImage? { cachedImage(picture, slot: slot) }

    static func image(_ picture: ToolResultImage) -> CGImage? {
        decodeCount += 1
        guard let source = CGImageSourceCreateWithData(picture.data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    /// Keyed by the picture's slot (tool call id + index) and size; a hit is confirmed by comparing bytes, never by a
    /// full-content hash per body pass (#639). `Data.hashValue` samples a prefix, so it can't stand in.
    private static func cachedImage(_ picture: ToolResultImage, slot: String) -> CGImage? {
        let key = "\(slot)|\(picture.data.count)" as NSString
        if let box = cache.object(forKey: key) {
            if sharesStorage(box.data, picture.data) { return box.image }
            byteComparisons += 1
            if box.data == picture.data {
                // Equal bytes in new storage (a re-decoded event): hold the live buffer, so the old one is freed and
                // the next pass is a pointer check again.
                cache.setObject(Box(picture.data, box.image), forKey: key)
                return box.image
            }
        }
        let image = image(picture)
        cache.setObject(Box(picture.data, image), forKey: key)
        return image
    }

    /// Full byte comparisons performed (a hit in new storage); the test seam for "a pointer check per pass".
    private(set) static var byteComparisons = 0

    private static func sharesStorage(_ lhs: Data, _ rhs: Data) -> Bool {
        lhs.count == rhs.count && lhs.withUnsafeBytes { left in rhs.withUnsafeBytes { left.baseAddress == $0.baseAddress } }
    }
}
