import CryptoKit
import Foundation
import ImageIO
import PercolatorProtocol
import UniformTypeIdentifiers

enum AttachmentFile {
    static let fallbackName = "attachment"
    static let fallbackMimeType = "application/octet-stream"

    /// The name as stored: path separators (`/`, `\`, `:`), NUL and other control characters removed, `[`/`]` turned into `(`/`)`, leading dots
    /// stripped, empty → `attachment`, at most `maxNameBytes` UTF-8 bytes (cut before the extension, which is kept when
    /// it is short). Idempotent, so an index entry whose name differs from its sanitised form was not written by us.
    static func sanitisedName(_ raw: String) -> String {
        // `[`/`]` become `(`/`)`: a `[File #n: <path>]` token ends at the first `]`, so a name may not hold one.
        var name = String(String.UnicodeScalarView(raw.unicodeScalars.filter { scalar in
            !["/", "\\", ":"].contains(scalar) && !CharacterSet.controlCharacters.contains(scalar)
        }.map { $0 == "[" ? "(" : $0 == "]" ? ")" : $0 }))
        while name.hasPrefix(".") { name.removeFirst() }
        guard !name.isEmpty else { return fallbackName }
        guard name.utf8.count > AttachmentLimits.maxNameBytes else { return name }
        let ext = (name as NSString).pathExtension
        let suffix = !ext.isEmpty && ext.utf8.count <= 16 ? "." + ext : ""
        // Byte arithmetic: `suffix.count` counts Characters, which differs from bytes (and from the name's own
        // Characters when a combining mark follows the dot).
        let stemEnd = name.utf8.index(name.utf8.endIndex, offsetBy: -suffix.utf8.count)
        var stem = suffix.isEmpty ? name : String(name[..<stemEnd])
        while stem.utf8.count + suffix.utf8.count > AttachmentLimits.maxNameBytes { stem.removeLast() }
        return stem.isEmpty ? fallbackName : stem + suffix
    }

    /// A printable-ASCII MIME type of at most `maxMimeTypeBytes`, else `application/octet-stream`.
    static func sanitisedMimeType(_ raw: String) -> String {
        guard !raw.isEmpty, raw.utf8.count <= AttachmentLimits.maxMimeTypeBytes,
              raw.utf8.allSatisfy({ $0 > 0x20 && $0 < 0x7F }) else { return fallbackMimeType }
        return raw
    }

    /// SHA-256 of the file, read 1 MiB at a time.
    static func digest(of url: URL) throws -> AttachmentID {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: AttachmentLimits.chunkBytes), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return AttachmentID(digest: hasher.finalize())
    }

    /// `image` only when ImageIO names an image type (not PDF), the first frame has a positive size and a small thumbnail
    /// actually decodes: header-like binary (a TGA-looking ramp) or a truncated file would reach the agent as an
    /// undecodable image block. PDF is read as a file.
    static func kind(of url: URL) -> AttachmentKind {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) >= 1,
              let identifier = CGImageSourceGetType(source) as String?,
              let type = UTType(identifier), type.conforms(to: .image), !type.conforms(to: .pdf),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue, width > 0,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue, height > 0 else { return .file }
        let thumbnail: [CFString: Any] = [kCGImageSourceThumbnailMaxPixelSize: 16, kCGImageSourceCreateThumbnailFromImageAlways: true]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnail as CFDictionary) == nil ? .file : .image
    }
}
