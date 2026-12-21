import AVFoundation
import CoreGraphics
import ImageIO
import PercolatorClient

/// The video layer, with a browser page's still (#1521) as a sublayer that always covers it: placed by whoever places the
/// video (its zoom, its window), on both platforms.
final class StillHostLayer: AVSampleBufferDisplayLayer {
    /// Core Animation lays layers out on the thread that commits, so the layout below is not the main actor's.
    nonisolated(unsafe) let still = CALayer()

    /// Once, by the owner (Core Animation makes its own copies through the nonisolated inits).
    func addStill() {
        still.isHidden = true
        // The host layer has the video's aspect, and the still shows the same page: edge to edge.
        still.contentsGravity = .resize
        // A phone shows a page far below its pixels.
        still.minificationFilter = .trilinear
        still.isOpaque = true
        addSublayer(still)
    }

    override func layoutSublayers() {
        super.layoutSublayers()
        guard still.frame != bounds else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        still.frame = bounds
        CATransaction.commit()
    }

    func show(_ image: CGImage?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        still.frame = bounds
        still.contents = image
        still.isHidden = image == nil
        CATransaction.commit()
    }
}

/// A still's PNG into pixels.
enum StillImage {
    /// Over any page a Mac's screen holds: a small file can claim a picture that fills the memory.
    static let maxPixels = 40_000_000

    /// Decoded here, not at the first draw; its profile kept. nil: not a PNG, or not of the size said, or too large.
    static func decode(_ still: BrowserStill) -> CGImage? {
        guard still.width > 0, still.height > 0, still.width * still.height <= maxPixels,
              let source = CGImageSourceCreateWithData(still.png as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetType(source) as String? == "public.png",
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              properties[kCGImagePropertyPixelWidth] as? Int == still.width,
              properties[kCGImagePropertyPixelHeight] as? Int == still.height,
              CGImageSourceGetStatus(source) == .statusComplete else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }
}
