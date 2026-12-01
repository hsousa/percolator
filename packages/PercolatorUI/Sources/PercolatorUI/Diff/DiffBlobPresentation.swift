import Foundation
import ImageIO
import PercolatorProtocol

/// What an image card and a binary row show (#1153), from the summary entry and `diff.blob` answers. Pure.
public enum DiffBlobPresentation {
    public enum SideState: Equatable, Sendable {
        case loading
        case image(Data, width: Int, height: Int, bytes: Int64)
        /// Over `DiffBlob.maxBytes`: the daemon sent the size only.
        case tooLarge(bytes: Int64)
        /// Bytes that aren't an image ImageIO can read.
        case notImage(bytes: Int64)
        /// The side doesn't exist (`notFound`).
        case missing
        case failed(String)
    }

    static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "heic", "heif"]

    /// A binary entry gets an image card when its extension says image; the bytes decide what each side then shows.
    public static func isImage(path: String) -> Bool {
        let name = path.split(separator: "/").last.map(String.init) ?? path
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return false }
        return imageExtensions.contains(name[name.index(after: dot)...].lowercased())
    }

    public static func sides(for status: DiffFileStatus) -> [DiffBlobSide] {
        switch status {
        case .added, .untracked: [.current]
        case .deleted: [.base]
        default: [.base, .current]
        }
    }

    public static func title(_ side: DiffBlobSide) -> String {
        switch side {
        case .base: String(localized: "Before", bundle: #bundle)
        case .current: String(localized: "After", bundle: #bundle)
        }
    }

    public static func state(for blob: DiffBlob?) -> SideState {
        guard let blob else { return .missing }
        guard let data = blob.data else { return .tooLarge(bytes: blob.size) }
        guard FilePreviewPresentation.kind(magic: data, type: "") == .image, let size = pixelSize(data) else {
            return .notImage(bytes: blob.size)
        }
        return .image(data, width: size.width, height: size.height, bytes: blob.size)
    }

    /// The first frame's pixel size, nil when ImageIO can't read it.
    static func pixelSize(_ data: Data) -> (width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0,
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int, width > 0, height > 0
        else { return nil }
        return (width, height)
    }

    public static func caption(_ state: SideState) -> String {
        switch state {
        case .loading: ""
        case let .image(_, width, height, bytes): "\(width) × \(height) · \(byteCount(bytes))"
        case let .tooLarge(bytes): String(localized: "Too large to preview · \(byteCount(bytes))", bundle: #bundle)
        case let .notImage(bytes): String(localized: "Can't show this image · \(byteCount(bytes))", bundle: #bundle)
        case .missing: String(localized: "Not in this version", bundle: #bundle)
        case let .failed(message): message
        }
    }

    public static func byteCount(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    /// A non-image binary row's size change once every side `status` has arrived; nil before (or when one failed), so a
    /// missing read never reads as New or Deleted.
    public static func sizeChange(for status: DiffFileStatus, sizes: [DiffBlobSide: Int64]) -> String? {
        guard sides(for: status).allSatisfy({ sizes[$0] != nil }) else { return nil }
        return sizeChange(base: sizes[.base], current: sizes[.current])
    }

    /// A non-image binary row's size change; nil while neither side's size is known.
    public static func sizeChange(base: Int64?, current: Int64?) -> String? {
        switch (base, current) {
        case let (base?, current?) where base == current:
            String(localized: "\(byteCount(base)), same size", bundle: #bundle)
        case let (base?, current?): "\(byteCount(base)) → \(byteCount(current))"
        case let (nil, current?): String(localized: "New · \(byteCount(current))", bundle: #bundle)
        case let (base?, nil): String(localized: "Deleted · \(byteCount(base))", bundle: #bundle)
        case (nil, nil): nil
        }
    }
}
