import PercolatorClient
import SwiftUI

/// Audio or video in the system player (#1572), or why it can't play. `MediaPlayerView` is the platform's player view.
struct MediaPreviewView: View {
    let preview: FilePreviewSession
    let file: MediaFile
    let label: String
    /// False while the Changes cover it.
    let isShown: Bool
    @State private var model = MediaPreviewModel()

    var body: some View {
        // The player's view stays under the placeholder: its dismantle ends the playback and forgets the time.
        ZStack {
            // The id on a container, not the player view: its accessibility tree doesn't show one.
            MediaPlayerView(model: model)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("preview-media")
                .accessibilityLabel(Text(verbatim: label))
                .opacity(model.isUnplayable ? 0 : 1)
                .allowsHitTesting(!model.isUnplayable)
                .accessibilityHidden(model.isUnplayable)
            if model.isUnplayable {
                PreviewPlaceholderView(placeholder: FilePreviewPresentation.unplayable(file)) {
                    Task { await model.retry(preview.mediaReader(for: file), name: label) }
                }
            }
        }
        .onChange(of: isShown) { _, shown in
            if !shown { model.pause() }
        }
        .task(id: file) {
            model.onChanged = { [preview] in await preview.rereadMedia(after: $0) }
            await model.show(preview.mediaReader(for: file), name: label)
        }
    }
}
