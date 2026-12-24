#if os(iOS)
import AVKit
import SwiftUI

/// The UIKit twin of the macOS `MediaPlayerView` (#1572): the system player (`AVPlayerViewController`).
struct MediaPlayerView: UIViewControllerRepresentable {
    let model: MediaPreviewModel

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.allowsPictureInPicturePlayback = false
        controller.player = model.player
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {}

    func makeCoordinator() -> MediaPreviewModel { model }

    /// Not `onDisappear`: a stray one comes while the view stays (#1194).
    static func dismantleUIViewController(_ controller: AVPlayerViewController, coordinator: MediaPreviewModel) {
        controller.player = nil
        coordinator.stop()
    }
}
#endif
