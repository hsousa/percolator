#if os(macOS)
import AppKit
import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// A project icon candidate's preview (the icon picker's Search grid, #133): the decoded image, aspect fit inside a
/// rounded rect; a spinner while the bytes load, a photo glyph when they don't decode or the fetch failed. Decoded once
/// per (project, path, token, pixels) through `ProjectIconImages`. `pixels` = the thumbnail size the bytes were asked at
/// (`ProjectIconCache.previewPixels`). Decorative: the host's button carries the label.
public struct ProjectIconPreview: View {
    public static let side: CGFloat = 56
    private let image: NSImage?
    private let isLoading: Bool

    @MainActor
    public init(
        project: ProjectID, path: String, token: String, pixels: Int = ProjectIconCache.previewPixels, state: ProjectIconCache.PreviewState
    ) {
        let data: Data? = if case .loaded(let bytes) = state { bytes } else { nil }
        image = Self.image(project: project, path: path, token: token, pixels: pixels, data: data)
        isLoading = Self.isLoading(state, hasImage: image != nil)
    }

    /// A spinner only while loading with nothing to show; a failed fetch shows the photo glyph.
    static func isLoading(_ state: ProjectIconCache.PreviewState, hasImage: Bool) -> Bool {
        !hasImage && state == .loading
    }

    /// The `ProjectIconImages` token of a preview: a candidate's path and token, never a tile's token alone (the pixel
    /// size is in it too, and in the `ProjectIconImages` key).
    static func imageToken(path: String, token: String, pixels: Int = ProjectIconCache.previewPixels) -> String {
        "preview\n\(pixels)\n\(path)\n\(token)"
    }

    /// The decoded image: from `data` on first use, else one already decoded for the key; nil when neither.
    @MainActor
    static func image(project: ProjectID, path: String, token: String, pixels: Int = ProjectIconCache.previewPixels, data: Data?) -> NSImage? {
        let key = imageToken(path: path, token: token, pixels: pixels)
        if let data { return ProjectIconImages.image(project: project, token: key, pixels: pixels, data: data) }
        return ProjectIconImages.cached(project: project, token: key, pixels: pixels)
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: SidebarMetrics.tileCornerRadius, style: .continuous)
        ZStack {
            shape.fill(.quaternary)
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
            } else if isLoading {
                ProgressView().controlSize(.small)
            } else {
                Image(systemName: "photo").foregroundStyle(.secondary)
            }
        }
        .frame(width: Self.side, height: Self.side)
        .clipShape(shape)
        .accessibilityHidden(true)
    }
}
#endif
