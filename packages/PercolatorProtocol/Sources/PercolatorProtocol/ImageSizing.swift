import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// How large an attached image is sent (#271): its long edge, never upscaled. The client resizes before upload; the daemon
/// resizes a simulator screenshot (`SimulatorScreenshotParams.imageSize`) or a stored image (`attachment.derive`) with
/// the same rule (`ImageResizer`). Wire and config value = raw value; an unknown one reads as `original`. Added in 82.
public enum ImageSizePreset: String, Codable, Hashable, Sendable, CaseIterable {
    case original, large, medium, small

    /// What a client uses with no setting of its own and no project override.
    public static let standard: ImageSizePreset = .large

    /// The long edge it fits an image into; nil keeps the image as it is.
    public var longEdge: Int? {
        switch self {
        case .original: nil
        case .large: 2048
        case .medium: 1568
        case .small: 1024
        }
    }

    public init(from decoder: any Decoder) throws {
        self = ImageSizePreset(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .original
    }

    /// A config or setting string: nil when it names no preset (an unset or malformed override).
    public init?(setting: String?) {
        guard let setting, let preset = ImageSizePreset(rawValue: setting) else { return nil }
        self = preset
    }
}

/// An image's bytes in memory or in a file.
public enum ImageInput: Sendable {
    case data(Data)
    case file(URL)
}

/// The resize rule both sides apply (#271). Pure and synchronous: callers run it off the main actor and off actors.
/// Stills only (frame count 1, not PDF); the long edge (EXIF orientation applied) is fitted to the preset's and never
/// grows; an image already within it is left alone. PNG stays PNG, JPEG stays JPEG (quality 0.85); any other format
/// becomes PNG when it has alpha, else JPEG. Metadata is kept, with the orientation reset to upright (it was applied).
public enum ImageResizer {
    public static let jpegQuality = 0.85
    /// Larger sources aren't decoded (bounds memory: 256 Mi pixels).
    public static let maxSourcePixels = 1 << 28

    /// An image as ImageIO reads it: upright pixel size and whether `ImageResizer` may resize it.
    public struct Probe: Hashable, Sendable {
        public var width: Int
        public var height: Int
        /// A still (one frame) within `maxSourcePixels`.
        public var resizable: Bool

        public init(width: Int, height: Int, resizable: Bool) {
            self.width = width
            self.height = height
            self.resizable = resizable
        }
    }

    /// A resized image.
    public struct Resized: Hashable, Sendable {
        public var data: Data
        public var mimeType: String
        public var width: Int
        public var height: Int

        public init(data: Data, mimeType: String, width: Int, height: Int) {
            self.data = data
            self.mimeType = mimeType
            self.width = width
            self.height = height
        }
    }

    /// nil when ImageIO can't read it as an image (or it is a PDF).
    public static func probe(_ input: ImageInput) -> Probe? {
        open(input).map { Probe(width: $0.width, height: $0.height, resizable: $0.resizable) }
    }

    /// `width` x `height` fitted to `longEdge`, never larger; each side at least 1.
    /// `name` with the extension of `mimeType` when its own names another type (a TIFF that became a JPEG).
    public static func fileName(_ name: String, for mimeType: String) -> String {
        guard let type = UTType(mimeType: mimeType), let ext = type.preferredFilenameExtension else { return name }
        let current = (name as NSString).pathExtension
        if let own = UTType(filenameExtension: current), own == type { return name }
        return (current.isEmpty ? name : (name as NSString).deletingPathExtension) + "." + ext
    }

    public static func fitted(width: Int, height: Int, longEdge: Int) -> (width: Int, height: Int) {
        let long = max(width, height)
        guard long > longEdge, long > 0 else { return (width, height) }
        let scale = Double(longEdge) / Double(long)
        return (max(1, Int((Double(width) * scale).rounded())), max(1, Int((Double(height) * scale).rounded())))
    }

    /// The image at `preset`, or nil when it stays as it is: `original`, not resizable, already within the edge, or
    /// the encode failed.
    public static func resize(_ input: ImageInput, to preset: ImageSizePreset) -> Resized? {
        resizeAll(input, presets: [preset])[preset]
    }

    /// `resize` off the caller's actor (decode and encode take a while).
    @concurrent public static func resized(_ input: ImageInput, to preset: ImageSizePreset) async -> Resized? {
        resize(input, to: preset)
    }

    /// The image as a JPEG with its long edge within `longEdge` (never larger) and at most `maxBytes`: lower quality
    /// first, then a smaller picture. nil when it can't be read or never fits.
    public static func jpeg(_ input: ImageInput, longEdge: Int, maxBytes: Int) -> Resized? {
        guard let opened = open(input), opened.resizable else { return nil }
        var edge = min(longEdge, max(opened.width, opened.height))
        while edge > 0 {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: edge, kCGImageSourceShouldCacheImmediately: true,
            ]
            guard let image = CGImageSourceCreateThumbnailAtIndex(opened.source, 0, options as CFDictionary) else { return nil }
            for quality in [jpegQuality, 0.6, 0.4] {
                let data = NSMutableData()
                guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
                    return nil
                }
                CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
                guard CGImageDestinationFinalize(destination) else { return nil }
                if data.length <= maxBytes {
                    return Resized(data: data as Data, mimeType: "image/jpeg", width: image.width, height: image.height)
                }
            }
            edge /= 2
        }
        return nil
    }

    /// Each of `presets` that changes the image, decoded once at the largest edge needed. A preset absent from the
    /// result leaves the image as it is.
    public static func resizeAll(_ input: ImageInput, presets: [ImageSizePreset] = ImageSizePreset.allCases) -> [ImageSizePreset: Resized] {
        guard let opened = open(input), opened.resizable else { return [:] }
        let wanted = presets.filter { preset in preset.longEdge.map { $0 < max(opened.width, opened.height) } ?? false }
        guard let largest = wanted.compactMap(\.longEdge).max() else { return [:] }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: largest, kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let decoded = CGImageSourceCreateThumbnailAtIndex(opened.source, 0, options as CFDictionary) else { return [:] }
        var out: [ImageSizePreset: Resized] = [:]
        for preset in wanted {
            guard let edge = preset.longEdge else { continue }
            let target = fitted(width: opened.width, height: opened.height, longEdge: edge)
            let image = max(decoded.width, decoded.height) <= edge ? decoded : scaled(decoded, to: target)
            guard let image, let data = encode(image, as: opened.output, properties: opened.properties) else { continue }
            out[preset] = Resized(data: data, mimeType: opened.output.preferredMIMEType ?? "application/octet-stream",
                                  width: image.width, height: image.height)
        }
        return out
    }

    private struct Opened {
        var source: CGImageSource
        var width: Int
        var height: Int
        var resizable: Bool
        var output: UTType
        var properties: [CFString: Any]
    }

    private static func open(_ input: ImageInput) -> Opened? {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        let made: CGImageSource? = switch input {
        case .data(let data): CGImageSourceCreateWithData(data as CFData, options)
        case .file(let url): CGImageSourceCreateWithURL(url as CFURL, options)
        }
        guard let source = made, CGImageSourceGetCount(source) >= 1, let typeID = CGImageSourceGetType(source) as String?,
              let type = UTType(typeID), type.conforms(to: .image), !type.conforms(to: .pdf),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let rawWidth = props[kCGImagePropertyPixelWidth] as? Int, let rawHeight = props[kCGImagePropertyPixelHeight] as? Int,
              rawWidth > 0, rawHeight > 0 else { return nil }
        // Orientations 5-8 turn the picture a quarter: the upright size swaps.
        let turned = ((props[kCGImagePropertyOrientation] as? Int) ?? 1) >= 5
        let hasAlpha = (props[kCGImagePropertyHasAlpha] as? Bool) ?? false
        let output: UTType = if type == .png { .png } else if type == .jpeg { .jpeg } else { hasAlpha ? .png : .jpeg }
        return Opened(
            source: source, width: turned ? rawHeight : rawWidth, height: turned ? rawWidth : rawHeight,
            resizable: CGImageSourceGetCount(source) == 1 && rawWidth * rawHeight <= maxSourcePixels,
            output: output, properties: props)
    }

    private static func scaled(_ image: CGImage, to size: (width: Int, height: Int)) -> CGImage? {
        let hasAlpha = ![CGImageAlphaInfo.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo)
        let info = hasAlpha ? CGImageAlphaInfo.premultipliedLast.rawValue : CGImageAlphaInfo.noneSkipLast.rawValue
        let space = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(data: nil, width: size.width, height: size.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: info) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: size.width, height: size.height))
        return context.makeImage()
    }

    /// `image` encoded as `type`, with the source's metadata: orientation upright (already applied) and the EXIF pixel
    /// size updated; ImageIO writes the new pixel size itself.
    private static func encode(_ image: CGImage, as type: UTType, properties: [CFString: Any]) -> Data? {
        var metadata = properties
        for key in [kCGImagePropertyPixelWidth, kCGImagePropertyPixelHeight, kCGImagePropertyDepth, kCGImagePropertyHasAlpha,
                    kCGImagePropertyColorModel, kCGImagePropertyProfileName] { metadata[key] = nil }
        metadata[kCGImagePropertyOrientation] = 1
        if var tiff = metadata[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            tiff[kCGImagePropertyTIFFOrientation] = 1
            metadata[kCGImagePropertyTIFFDictionary] = tiff
        }
        if var exif = metadata[kCGImagePropertyExifDictionary] as? [CFString: Any] {
            exif[kCGImagePropertyExifPixelXDimension] = image.width
            exif[kCGImagePropertyExifPixelYDimension] = image.height
            metadata[kCGImagePropertyExifDictionary] = exif
        }
        if type == .jpeg { metadata[kCGImageDestinationLossyCompressionQuality] = jpegQuality }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, metadata as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}
