import CoreGraphics
import MarkdownView
import SwiftUI

/// Draws `![caption](percolator-file:…)` images of one transcript row (`TranscriptFileLinks.rewrite`) as `InlineFileImage`.
struct InlineFileImageRenderer: MarkdownImageRenderer {
    let row: String

    @MainActor func makeBody(configuration: MarkdownImageRendererConfiguration) -> some View {
        InlineFileImage(path: TranscriptFileLinks.path(ofLink: configuration.url), caption: configuration.alternativeText, row: row)
    }
}

/// An agent's inline picture (#477): a fixed-height thumbnail read through the daemon (`TranscriptFiles.thumbnail`), a
/// click opens the viewer sheet. While it loads a same-height placeholder holds the row's height
/// (`InlineImageMetrics.thumbnailHeight`, also the estimator's); a picture that can't be read is a compact line.
struct InlineFileImage: View {
    let path: String?
    let caption: String?
    let row: String
    @Environment(\.transcriptFiles) private var files
    @State private var loaded: Loaded?

    private enum Loaded {
        case image(CGImage)
        case unavailable
    }

    private var name: String {
        if let caption, !caption.isEmpty { return caption }
        return path.map { ($0 as NSString).lastPathComponent } ?? ""
    }

    var body: some View {
        Group {
            switch loaded ?? cached.map(Loaded.image) {
            case .image(let image): thumbnail(image)
            case .unavailable: unavailable
            case nil: placeholder
            }
        }
        .task(id: path) { await load() }
    }

    /// A thumbnail already decoded (a re-hosted row), so it draws at once.
    private var cached: CGImage? {
        guard let path, let files else { return nil }
        return files.thumbnails.cached(.init(session: files.session, row: row, path: path))
    }

    private func load() async {
        guard let path, let files else {
            loaded = .unavailable
            return
        }
        let image = await files.thumbnail(row: row, path: path)
        guard !Task.isCancelled else { return }
        loaded = image.map(Loaded.image) ?? .unavailable
    }

    private func thumbnail(_ image: CGImage) -> some View {
        Button {
            if let path { files?.view(.file(path)) }
        } label: {
            Image(image, scale: 2, label: Text(verbatim: name))
                .resizable()
                .scaledToFit()
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .frame(maxWidth: .infinity, maxHeight: InlineImageMetrics.thumbnailHeight, alignment: .leading)
                .frame(height: InlineImageMetrics.thumbnailHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(Text(verbatim: path ?? name))
        .accessibilityLabel(Text(verbatim: name))
        .accessibilityIdentifier("inline-image-\(path ?? "")")
    }

    private var placeholder: some View {
        RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(.quaternary)
            .frame(width: InlineImageMetrics.thumbnailHeight * 4 / 3, height: InlineImageMetrics.thumbnailHeight)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityHidden(true)
    }

    private var unavailable: some View {
        Label {
            Text("Image unavailable", bundle: .module)
        } icon: {
            Image(systemName: "photo.badge.exclamationmark")
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .frame(minHeight: InlineImageMetrics.unavailableHeight)
        .frame(maxWidth: .infinity, alignment: .leading)
        .help(Text(verbatim: path ?? name))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("inline-image-unavailable")
    }
}
