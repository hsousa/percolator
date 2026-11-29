import Foundation
import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// A thumbnail's pixel size and the stored copy it was read from (none for a local original).
struct MeasuredPixels: Equatable {
    let info: AttachmentID?
    let size: PixelSize

    /// nil once the item's copy is another one (a resize).
    func size(for item: ComposerAttachments.Item) -> PixelSize? { info == item.info?.id ? size : nil }
}

/// What a strip tile's text says (#1074): the item's token name, then what it is.
struct AttachmentCardText: Equatable {
    /// The state symbol before the name; nil: none.
    let symbol: String?
    let title: String
    let detail: String

    init(item: ComposerAttachments.Item, style: AttachmentChip.Style, image: UploadImage?, thumbnail: PixelSize?) {
        symbol = switch style {
        case .plain: nil
        case .detached: AttachmentTile.warningSymbol
        case .error: "exclamationmark.circle.fill"
        }
        title = "\(item.kind == .image ? "Image" : "File") #\(item.number)"
        let bytes = Self.sentBytes(item: item, image: image)
        let what = item.kind == .image
            ? Self.sentPixels(item: item, image: image, thumbnail: thumbnail)?.label : item.info?.name ?? item.name
        detail = [what, bytes.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }]
            .compactMap { $0 }.joined(separator: " · ")
    }

    /// The pixels the item is sent at: the upload's measure of its preset (the thumbnail of a local original knows only the
    /// original), else the thumbnail's.
    static func sentPixels(item: ComposerAttachments.Item, image: UploadImage?, thumbnail: PixelSize?) -> PixelSize? {
        guard let image else { return thumbnail }
        let size = image.size(for: item.imageSize ?? .original)
        return PixelSize(width: size.width, height: size.height)
    }

    /// The bytes the item is sent as: the stored copy's; until then the preset's measure (nil while it isn't encoded),
    /// or the source's size when the preset leaves it as it is.
    static func sentBytes(item: ComposerAttachments.Item, image: UploadImage?) -> Int64? {
        if let size = item.info?.size { return size }
        if let preset = item.imageSize, let resized = image?.resized[preset] { return resized.bytes }
        return item.size
    }

    /// The remove badge: on hover, always where there is no pointer.
    static func showsRemove(hovering: Bool, hasPointer: Bool) -> Bool {
        hovering || !hasPointer
    }
}

/// A strip item's tile (#1074): thumbnail or type icon, then the token name over what it is. The strip adds the button,
/// tooltip, menu, remove badge and accessibility.
struct AttachmentCard: View {
    static let thumbnailSide: CGFloat = 44
    static let thumbnailRadius: CGFloat = 10
    static let inset: CGFloat = 6
    static let height = thumbnailSide + inset * 2
    /// Longer names truncate in the middle.
    static let maxTextWidth: CGFloat = 180
    /// The type icon is wider than the transcript chip's glyph: "SWIFT" fits.
    nonisolated static let extensionLimit = 5

    let agent: AgentID
    let item: ComposerAttachments.Item
    let style: AttachmentChip.Style
    let image: UploadImage?
    var previews: AttachmentPreviews?
    /// The picked file or pasted bytes, while the composer still has them.
    var source: UploadSource?
    var thumbnail: PixelSize?
    var onMissing: (() -> Void)?
    var onPixelSize: ((PixelSize) -> Void)?

    private var name: String { item.info?.name ?? item.name }
    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: Self.thumbnailRadius + Self.inset, style: .continuous)
    }

    var body: some View {
        let text = AttachmentCardText(item: item, style: style, image: image, thumbnail: thumbnail)
        HStack(spacing: Spacing.s) {
            picture
                .frame(width: Self.thumbnailSide, height: Self.thumbnailSide)
                .overlay {
                    if case .uploading(let progress) = item.state {
                        ProgressView(value: progress).progressViewStyle(.circular).controlSize(.small)
                    }
                }
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: Spacing.xs) {
                    if let symbol = text.symbol {
                        Image(systemName: symbol).foregroundStyle(style == .error ? Color.statusError : Color.statusWaiting)
                    }
                    Text(verbatim: text.title).fontWeight(.semibold)
                }
                Text(verbatim: text.detail).foregroundStyle(.secondary).truncationMode(.middle)
            }
            .font(.callout).monospacedDigit().lineLimit(1)
            .frame(maxWidth: Self.maxTextWidth, alignment: .leading)
        }
        .padding(Self.inset)
        .padding(.trailing, Spacing.s)
        .frame(height: Self.height)
        .background(.fill.quaternary, in: shape)
        .overlay {
            shape.strokeBorder(
                style == .error ? AnyShapeStyle(Color.statusError) : AnyShapeStyle(.separator),
                lineWidth: style == .error ? 2 : 1)
        }
        .opacity(style == .detached ? 0.45 : 1)
        .contentShape(shape)
    }

    @ViewBuilder private var picture: some View {
        let isMissing = item.state == .missing
        switch AttachmentTile.face(kind: item.kind, isMissing: isMissing, canLoad: true) {
        case .thumbnail:
            AttachmentThumbnail(
                agent: agent, info: item.info, side: Self.thumbnailSide, previews: previews, source: source, kind: item.kind,
                item: item.number, cornerRadius: Self.thumbnailRadius, onMissing: onMissing, onPixelSize: onPixelSize)
                // A light picture would melt into the card without an edge (#948).
                .overlay {
                    RoundedRectangle(cornerRadius: Self.thumbnailRadius, style: .continuous)
                        .strokeBorder(.separator, lineWidth: AttachmentTile.imageEdgeWidth)
                }
        case .placeholder(let symbol):
            icon { Image(systemName: symbol).font(.title2) }
        case .file(let symbol):
            icon {
                if symbol == AttachmentTile.warningSymbol {
                    Image(systemName: symbol).font(.title2)
                } else {
                    // The type: a document with the extension on it.
                    Image(systemName: symbol).font(.system(size: 30, weight: .ultraLight))
                        .overlay(alignment: .bottom) {
                            Text(verbatim: AttachmentTile.extensionLabel(for: name, limit: Self.extensionLimit))
                                .font(.system(size: 8, weight: .bold)).lineLimit(1).fixedSize().padding(.bottom, 6)
                        }
                }
            }
        }
    }

    private func icon(@ViewBuilder _ content: () -> some View) -> some View {
        RoundedRectangle(cornerRadius: Self.thumbnailRadius, style: .continuous).fill(.fill.tertiary)
            .overlay { content().foregroundStyle(.secondary) }
    }
}
