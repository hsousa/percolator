#if os(macOS)
import AVKit
import SwiftUI

/// The system player (`AVPlayerView`, #1572). iOS twin: `MediaPlayerView+iOS.swift`.
struct MediaPlayerView: NSViewRepresentable {
    let model: MediaPreviewModel

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .inline
        view.showsFullScreenToggleButton = true
        view.allowsPictureInPicturePlayback = false
        view.player = model.player
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {}

    func makeCoordinator() -> MediaPreviewModel { model }

    /// Not `onDisappear`: only a view that is gone for good ends the playback.
    static func dismantleNSView(_ view: AVPlayerView, coordinator: MediaPreviewModel) {
        view.player = nil
        coordinator.stop()
    }
}
#endif
