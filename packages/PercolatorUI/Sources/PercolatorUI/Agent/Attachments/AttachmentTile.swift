import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// One attachment as a tile (#130): an image's thumbnail or a file chip, its `#n` badge, and the missing treatment. The
/// composer's strip (64 pt, with its states) and the transcript's prompt row (56 pt) both draw it; each adds its own
/// button, tooltip and accessibility.
struct AttachmentTile: View {
    /// What the tile's body shows.
    enum Face: Equatable {
        case thumbnail
        /// An image without a picture: its kind's icon, or the warning when the host no longer has it.
        case placeholder(String)
        /// A file chip with this leading symbol.
        case file(String)
    }

    nonisolated static let warningSymbol = "exclamationmark.triangle"

    nonisolated static func face(kind: AttachmentKind, isMissing: Bool, canLoad: Bool) -> Face {
        switch (kind, isMissing) {
        case (.image, true): .placeholder(warningSymbol)
        case (.file, true): .file(warningSymbol)
        case (.image, false): canLoad ? .thumbnail : .placeholder("photo")
        case (.file, false): .file("doc")
        }
    }

    /// A tile whose host bytes are gone can't be previewed.
    nonisolated static func isInteractive(isMissing: Bool, canPreview: Bool) -> Bool { canPreview && !isMissing }

    let agent: AgentID?
    let kind: AttachmentKind
    let name: String
    let size: Int64?
    let info: AttachmentInfo?
    let side: CGFloat
    let badge: String
    var badgeStyle: AttachmentChip.Style = .plain
    var previews: AttachmentPreviews?
    /// The picked file or pasted bytes, while the composer still has them.
    var source: UploadSource?
    var item: Int?
    var isMissing = false
    /// A running upload's progress (the composer only).
    var uploadFraction: Double?
    var onMissing: (() -> Void)?
    var onPixelSize: ((PixelSize) -> Void)?

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            content
            // An image's badge sits over its corner; a file chip carries its badge in its own row.
            if case .file = face { EmptyView() } else { badgeView.padding(4) }
        }
        // An overlay takes the tile's size; a flexible ZStack sibling would grow the tile to the row's offer (#584).
        .overlay {
            if let uploadFraction {
                ProgressView(value: uploadFraction).progressViewStyle(.circular).controlSize(.small)
            }
        }
        .opacity(opacity)
        .overlay {
            if badgeStyle == .error {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).strokeBorder(Color.statusError, lineWidth: 2)
            }
        }
        .overlay {
            // A light picture would melt into the background without an edge (#948); the drawn tile strokes the same.
            if case .file = face { EmptyView() } else {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(.separator, lineWidth: Self.imageEdgeWidth)
            }
        }
        .contentShape(.rect(cornerRadius: cornerRadius, style: .continuous))
    }

    /// The image tiles' separator edge, shared with the drawn tile (`TranscriptAttachmentTileView`).
    static let imageEdgeWidth: CGFloat = 1

    private var opacity: Double {
        if badgeStyle == .detached { return 0.45 }
        return isMissing && badgeStyle == .plain ? 0.55 : 1
    }

    @ViewBuilder private var content: some View {
        switch face {
        case .thumbnail:
            if let agent {
                AttachmentThumbnail(
                    agent: agent, info: info, side: side, previews: previews, source: source, kind: kind, item: item,
                    onMissing: onMissing, onPixelSize: onPixelSize)
            }
        case .placeholder(let symbol):
            RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.fill.tertiary)
                .frame(width: side, height: side)
                .overlay { Image(systemName: symbol).font(.title2).foregroundStyle(.secondary) }
        case .file(let symbol):
            fileChip(symbol: symbol)
        }
    }

    private var face: Face { Self.face(kind: kind, isMissing: isMissing, canLoad: agent != nil) }

    /// The approved mockup's `.att.file`: a document glyph (with its extension) on the left, name over size, and the badge at
    /// the trailing end, in one row as tall as the tile.
    private func fileChip(symbol: String) -> some View {
        HStack(spacing: Spacing.s) {
            documentGlyph(symbol: symbol)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: name).font(.caption.weight(.medium)).lineLimit(1).truncationMode(.middle)
                    .reportFrame(.name)
                if let size {
                    Text(verbatim: ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                        .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                        .reportFrame(.size)
                }
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            badgeView.reportFrame(.badge)
        }
        .padding(.horizontal, 10)
        .frame(width: Self.fileChipWidth, height: side)
        .background(.fill.tertiary, in: .rect(cornerRadius: Self.chipCornerRadius, style: .continuous))
        .coordinateSpace(name: Self.space)
    }

    private func documentGlyph(symbol: String) -> some View {
        let label = Self.extensionLabel(for: name)
        return RoundedRectangle(cornerRadius: 4, style: .continuous)
            .fill(Color.platformTextBackground)
            .overlay { RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(.separator, lineWidth: 0.5) }
            .overlay {
                if symbol == Self.warningSymbol {
                    Image(systemName: symbol).font(.caption).foregroundStyle(.secondary)
                } else {
                    Text(verbatim: label).font(.system(size: 8, weight: .semibold)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .frame(width: 30, height: 38)
    }

    private var badgeView: some View {
        Text(verbatim: badge)
            .font(.caption2.weight(.semibold)).monospacedDigit()
            .padding(.horizontal, 4).padding(.vertical, 1)
            .foregroundStyle(badgeStyle == .plain ? Color.primary : Color.white)
            .background(badgeBackground, in: .capsule)
            .fixedSize()
    }

    /// The corner of a file chip's background, outline and hit area (image tiles keep the thumbnail's 8).
    static let chipCornerRadius: CGFloat = 10

    private var cornerRadius: CGFloat {
        if case .file = face { Self.chipCornerRadius } else { 8 }
    }

    /// The glyph's label: the name's extension (up to 4 letters), "FILE" without one.
    nonisolated static func extensionLabel(for name: String) -> String {
        let ext = (name as NSString).pathExtension
        return ext.isEmpty ? "FILE" : String(ext.prefix(4)).uppercased()
    }

    /// The file chip's width, as in the mockup (composer and transcript alike).
    nonisolated static let fileChipWidth: CGFloat = 184
    static let space = "attachment-tile"

    /// The parts of a file chip whose frames layout tests read.
    enum Part: Hashable { case name, size, badge }

    private var badgeBackground: Color {
        switch badgeStyle {
        case .plain: Color.platformWindowBackground.opacity(0.85)
        case .detached: .statusWaiting
        case .error: .statusError
        }
    }
}

/// Quick Look for an attachment, the one way the composer and the transcript open it: resolve a file, then show it.
enum AttachmentQuickLook {
    @MainActor static func show(_ url: Binding<URL?>, file: @escaping @MainActor () async -> URL?) {
        Task {
            if let resolved = await file() { url.wrappedValue = resolved }
        }
    }
}

/// A file chip part's frame in the tile's coordinate space, for layout tests (`AttachmentTile.Part`).
struct AttachmentTileFramesKey: PreferenceKey {
    static let defaultValue: [AttachmentTile.Part: CGRect] = [:]
    static func reduce(value: inout [AttachmentTile.Part: CGRect], nextValue: () -> [AttachmentTile.Part: CGRect]) {
        value.merge(nextValue()) { _, new in new }
    }
}

private struct AttachmentTileReportsFramesKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    /// Set by layout tests: file chips then report their parts' frames (`AttachmentTileFramesKey`). Off in the app, so no
    /// geometry readers are laid.
    var attachmentTileReportsFrames: Bool {
        get { self[AttachmentTileReportsFramesKey.self] }
        set { self[AttachmentTileReportsFramesKey.self] = newValue }
    }
}

private struct FrameReporter: ViewModifier {
    let part: AttachmentTile.Part
    @Environment(\.attachmentTileReportsFrames) private var reports

    func body(content: Content) -> some View {
        if reports {
            content.background {
                GeometryReader { proxy in
                    Color.clear.preference(key: AttachmentTileFramesKey.self, value: [part: proxy.frame(in: .named(AttachmentTile.space))])
                }
            }
        } else {
            content
        }
    }
}

private extension View {
    func reportFrame(_ part: AttachmentTile.Part) -> some View { modifier(FrameReporter(part: part)) }
}
