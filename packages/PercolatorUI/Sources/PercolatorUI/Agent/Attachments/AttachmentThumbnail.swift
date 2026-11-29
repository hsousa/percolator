import ImageIO
import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// An image's upright size in pixels (the stored original's, not the thumbnail's), for tiles and tooltips.
struct PixelSize: Equatable, Sendable {
    var width: Int
    var height: Int

    var label: String { "\(width) × \(height)" }

    /// Read from the image's header (ImageIO), without decoding it.
    nonisolated static func of(_ data: Data) -> PixelSize? {
        CGImageSourceCreateWithData(data as CFData, nil).flatMap(of)
    }

    nonisolated static func of(_ url: URL) -> PixelSize? {
        CGImageSourceCreateWithURL(url as CFURL, nil).flatMap(of)
    }

    private nonisolated static func of(_ source: CGImageSource) -> PixelSize? {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int
        else { return nil }
        // EXIF 5...8 are a quarter turn: the size is the upright picture's, as the thumbnail and the upload show it.
        let turned = (properties[kCGImagePropertyOrientation] as? Int).map { (5 ... 8).contains($0) } ?? false
        return turned ? PixelSize(width: height, height: width) : PixelSize(width: width, height: height)
    }
}

/// An attachment's thumbnail, decoded off the main actor from its local original while the composer has it, else from the
/// host's stored bytes (`AttachmentPreviews`), or its kind's icon. Shared by the composer's strip and the transcript.
struct AttachmentThumbnail: View {
    let agent: AgentID
    let info: AttachmentInfo?
    let side: CGFloat
    let previews: AttachmentPreviews?
    /// The picked file or pasted bytes, while the composer still has them (no download of what was just uploaded).
    var source: UploadSource?
    /// What the item is (the strip knows it before the upload's info).
    var kind: AttachmentKind?
    /// Which item this shows (the strip's item number, a transcript row's attachment): with what the origin is, the load's
    /// identity (never the bytes themselves).
    var item: Int?
    var cornerRadius: CGFloat = 8
    /// The host no longer has it (`attachment.read` → `attachmentNotFound`).
    var onMissing: (() -> Void)?
    /// The original's pixel size, once known.
    var onPixelSize: ((PixelSize) -> Void)?
    @State private var image: CGImage?

    enum Origin: Equatable {
        case local(UploadSource)
        case stored(AttachmentInfo)
        case icon
    }

    /// Where the thumbnail comes from: the local original first; the host's bytes only for a restored or remote-only image
    /// it can read (`maxReadBytes`); else the icon.
    nonisolated static func origin(kind: AttachmentKind, source: UploadSource?, info: AttachmentInfo?) -> Origin {
        guard kind == .image else { return .icon }
        if let source { return .local(source) }
        if let info, info.size <= AttachmentLimits.maxReadBytes { return .stored(info) }
        return .icon
    }

    private struct Decoded: @unchecked Sendable {
        // CGImage is immutable; handed once from the decoding task to the main actor.
        let image: CGImage?
        let pixels: PixelSize?
    }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).fill(.fill.tertiary)
            if let image {
                Image(decorative: image, scale: 1).resizable().scaledToFill()
            } else {
                Image(systemName: resolvedKind == .file ? "doc" : "photo").font(.title2).foregroundStyle(.secondary)
            }
        }
        .frame(width: side, height: side)
        .clipShape(.rect(cornerRadius: cornerRadius, style: .continuous))
        .task(id: LoadKey(item: item, kind: resolvedKind, hasSource: source != nil, info: info?.id)) {
            image = nil
            let pixels = Int(side * 3)
            switch Self.origin(kind: resolvedKind, source: source, info: info) {
            case .icon: return
            case .local(.file(let url)):
                show(await HighlightedText.cancellable { Decoded(image: Self.decode(url, maxPixels: pixels), pixels: PixelSize.of(url)) })
            case .local(.data(let bytes, _, _)):
                show(await HighlightedText.cancellable {
                    Decoded(image: FilePresentation.decodeImage(bytes, maxPixels: pixels), pixels: PixelSize.of(bytes))
                })
            case .stored(let info):
                guard let previews else { return }
                switch await previews.outcome(agent: agent, id: info.id) {
                case .data(let data):
                    let bytes = data.data
                    show(await HighlightedText.cancellable {
                        Decoded(image: FilePresentation.decodeImage(bytes, maxPixels: pixels), pixels: PixelSize.of(bytes))
                    })
                case .missing: onMissing?()
                case .tooLarge, .unavailable: break
                }
            }
        }
    }

    private var resolvedKind: AttachmentKind { kind ?? info?.kind ?? .image }

    /// What a thumbnail load depends on: the item, its kind, whether its local original is there, its stored id.
    struct LoadKey: Hashable {
        var item: Int?
        var kind: AttachmentKind
        var hasSource: Bool
        var info: AttachmentID?
    }

    private func show(_ decoded: Decoded?) {
        guard let decoded, !Task.isCancelled else { return }
        image = decoded.image
        if let size = decoded.pixels { onPixelSize?(size) }
    }

    /// A local image file's thumbnail, read by ImageIO straight from the file (never loaded whole).
    nonisolated static func decode(_ url: URL, maxPixels: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(source) > 0 else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}

/// A plain key rather than `@Entry` (see `TaskEnvironment.swift`).
private struct AttachmentPreviewsKey: EnvironmentKey {
    static var defaultValue: AttachmentPreviews? { nil }
}

extension EnvironmentValues {
    /// The host's attachment bytes (thumbnails in the transcript and the composer); nil: icons only.
    public var attachmentPreviews: AttachmentPreviews? {
        get { self[AttachmentPreviewsKey.self] }
        set { self[AttachmentPreviewsKey.self] = newValue }
    }
}
