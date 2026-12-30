import Foundation
import ImageIO
import Observation
import PercolatorProtocol

/// A remote image ready to draw: upright, decoded off the main thread, an animated one's first frame.
struct PanelImagePicture: Sendable {
    let image: CGImage
    /// The picture's own size, upright.
    let pixels: CGSize
    let isAnimated: Bool

    /// Nil: not a picture ImageIO reads.
    @concurrent static func decode(_ data: Data) async -> PanelImagePicture? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        guard let width = properties?[kCGImagePropertyPixelWidth] as? Int, let height = properties?[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0 else { return nil }
        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: PanelImage.longEdge(width: width, height: height), kCGImageSourceShouldCacheImmediately: true,
        ] as [CFString: Any]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary), image.width > 0, image.height > 0 else { return nil }
        // The long edge is the picture's whichever way it is turned; its proportions are the upright frame's.
        let scale = max(1, Double(max(width, height)) / Double(max(image.width, image.height)))
        return PanelImagePicture(
            image: image, pixels: CGSize(width: Double(image.width) * scale, height: Double(image.height) * scale),
            isAnimated: CGImageSourceGetCount(source) > 1)
    }
}

/// Decoded remote images, for the ones that scroll back into view: bounded, never on disk.
@MainActor final class PanelImagePictures {
    static let shared = PanelImagePictures(maxBytes: 96 << 20)

    private final class Box {
        let picture: PanelImagePicture
        init(_ picture: PanelImagePicture) { self.picture = picture }
    }

    private let cache = NSCache<NSString, Box>()

    init(maxBytes: Int) { cache.totalCostLimit = maxBytes }

    func cached(_ key: String) -> PanelImagePicture? { cache.object(forKey: key as NSString)?.picture }

    func store(_ picture: PanelImagePicture, for key: String) {
        cache.setObject(Box(picture), forKey: key as NSString, cost: picture.image.bytesPerRow * picture.image.height)
    }
}

/// Plays an animated image, looping until stopped; its last frame stays.
@MainActor @Observable final class PanelImagePlayer {
    private(set) var frame: CGImage?
    private(set) var isPlaying = false
    /// Only the newest run draws: a stopped one ends at its next frame.
    @ObservationIgnored private var run = 0

    func play(_ data: Data) {
        guard !isPlaying else { return }
        run += 1
        let mine = run
        let options = [kCGImageAnimationLoopCount: kCFNumberPositiveInfinity as Any] as CFDictionary
        // Called on the main queue, per frame.
        let status = CGAnimateImageDataWithBlock(data as CFData, options) { [weak self] _, image, stop in
            let goes = MainActor.assumeIsolated {
                guard let self, self.isPlaying, self.run == mine else { return false }
                self.frame = image
                return true
            }
            if !goes { stop.pointee = true }
        }
        isPlaying = status == noErr
    }

    func stop() { isPlaying = false }

    /// Another picture's data comes next.
    func reset() {
        stop()
        frame = nil
    }
}
