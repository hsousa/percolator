import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Provider-neutral image preparation (#130): formats agents read natively pass through (unless an EXIF rotation would be
/// lost); others become PNG; optional size limits (Claude's) downscale. An animated image over the limits becomes its
/// first frame. Synchronous; reads (and caches) files: callers run it through `BlockingIO`, never on an actor or the pool.
enum ImageNormalizer {
    static let nativeTypes: [String: String] = [
        UTType.png.identifier: "image/png", UTType.jpeg.identifier: "image/jpeg",
        UTType.gif.identifier: "image/gif", UTType.webP.identifier: "image/webp",
    ]
    /// Versioned: bump it when conversion settings (size cap, format) change so older siblings are not reused.
    static let convertedName = ".converted-v1.png"
    static let minLongEdge = 64

    struct Limits: Sendable {
        var maxEncodedBytes: Int
        var maxLongEdge: Int
        /// False: the result is always PNG (a downscale keeps shrinking instead of falling back to JPEG).
        var allowJPEG = true
    }

    struct Encoded: Equatable, Sendable {
        var mediaType: String
        var data: Data
    }

    /// What a decoded image is encoded from, and how it may be encoded.
    private struct Source {
        var source: CGImageSource
        var longEdge: Int
        var opaque: Bool
        var preferJPEG: Bool
    }

    /// The longest edge a conversion without limits decodes at (bounds decode memory).
    static let maxConvertedLongEdge = 8000

    /// An image file as opened: its ImageIO source, format, size and whether its EXIF orientation is 1 (upright).
    private struct Opened {
        var source: Source
        var type: String
        var upright: Bool
    }

    private static func open(_ url: URL) -> Opened? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) >= 1, let type = CGImageSourceGetType(source) as String?, type != UTType.pdf.identifier,
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int, let height = props[kCGImagePropertyPixelHeight] as? Int,
              max(width, height) > 0 else { return nil }
        // ImageIO omits `HasAlpha` for images without an alpha channel.
        let opaque = !((props[kCGImagePropertyHasAlpha] as? Bool) ?? false)
        return Opened(
            source: Source(source: source, longEdge: max(width, height), opaque: opaque, preferJPEG: opaque && type == UTType.jpeg.identifier),
            type: type,
            // Raw pixels are only passed through when nothing (an EXIF rotation) would be lost by not decoding them.
            upright: ((props[kCGImagePropertyOrientation] as? Int) ?? 1) == 1
        )
    }

    static func encode(_ url: URL, limits: Limits?) -> Encoded? {
        guard let opened = open(url) else { return nil }
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? .max
        let fits = limits.map { opened.source.longEdge <= $0.maxLongEdge && size <= $0.maxEncodedBytes } ?? true
        if let mediaType = nativeTypes[opened.type], fits, opened.upright, let data = try? Data(contentsOf: url) {
            return Encoded(mediaType: mediaType, data: data)
        }
        return downscaled(opened.source, limits: limits)
    }

    /// A file a provider that reads images by path can open: the image itself when its format is native and upright, else
    /// an upright PNG copy written next to it (`.converted.png`, 0600, at most `maxConvertedLongEdge` px; reused while it
    /// exists; removed with the store entry's directory).
    static func compatibleFile(for url: URL) -> URL? {
        guard let opened = open(url) else { return nil }
        if nativeTypes[opened.type] != nil, opened.upright { return url }
        let converted = url.deletingLastPathComponent().appending(path: convertedName, directoryHint: .notDirectory)
        if FileManager.default.fileExists(atPath: converted.path) { return converted }
        guard let encoded = downscaled(opened.source, limits: nil), (try? PrivateFile.write(encoded.data, to: converted)) != nil else { return nil }
        return converted
    }

    /// Decodes frame 0 once (ImageIO's thumbnail API, orientation applied) at the first target edge, then encodes it,
    /// shrinking that one decoded image by a quarter per step until the encoding is within `limits`. Without limits the
    /// decode is capped at `maxConvertedLongEdge` and encoded as PNG.
    private static func downscaled(_ input: Source, limits: Limits?) -> Encoded? {
        let first = min(input.longEdge, limits?.maxLongEdge ?? maxConvertedLongEdge)
        let floor = max(1, min(minLongEdge, input.longEdge))
        guard first >= floor else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: first,
            kCGImageSourceShouldCache: limits == nil ? false : true, kCGImageSourceShouldCacheImmediately: limits != nil,
        ]
        guard let decoded = CGImageSourceCreateThumbnailAtIndex(input.source, 0, options as CFDictionary) else { return nil }
        guard let limits else { return data(decoded, .png).map { Encoded(mediaType: "image/png", data: $0) } }
        var edge = first
        var image = decoded
        while edge >= floor {
            if let encoded = fitting(image, input, limits) { return encoded }
            edge = edge * 3 / 4
            guard edge >= floor, let smaller = resized(decoded, longEdge: edge) else { return nil }
            image = smaller
        }
        return nil
    }

    /// `image` as PNG, or as JPEG (q 0.85) when it is opaque and PNG is over the limit or the source was a JPEG.
    private static func fitting(_ image: CGImage, _ input: Source, _ limits: Limits) -> Encoded? {
        if limits.allowJPEG, input.preferJPEG, let jpeg = data(image, .jpeg, quality: 0.85), jpeg.count <= limits.maxEncodedBytes {
            return Encoded(mediaType: "image/jpeg", data: jpeg)
        }
        if let png = data(image, .png), png.count <= limits.maxEncodedBytes { return Encoded(mediaType: "image/png", data: png) }
        if limits.allowJPEG, input.opaque, let jpeg = data(image, .jpeg, quality: 0.85), jpeg.count <= limits.maxEncodedBytes {
            return Encoded(mediaType: "image/jpeg", data: jpeg)
        }
        return nil
    }

    private static func resized(_ image: CGImage, longEdge: Int) -> CGImage? {
        let scale = Double(longEdge) / Double(max(image.width, image.height))
        let width = max(1, Int((Double(image.width) * scale).rounded())), height = max(1, Int((Double(image.height) * scale).rounded()))
        let hasAlpha = ![CGImageAlphaInfo.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo)
        let info = hasAlpha ? CGImageAlphaInfo.premultipliedLast.rawValue : CGImageAlphaInfo.noneSkipLast.rawValue
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: image.colorSpace ?? CGColorSpaceCreateDeviceRGB(), bitmapInfo: info)
                ?? CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: info) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    private static func data(_ image: CGImage, _ type: UTType, quality: Double? = nil) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, quality.map { [kCGImageDestinationLossyCompressionQuality: $0] as CFDictionary })
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}
