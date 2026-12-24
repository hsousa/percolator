import AVFoundation
import Observation
import PercolatorClient

/// The player behind a media preview, shared by both hosts (#1572). It never starts by itself; a changed file is loaded in
/// place of the old one, at the time it showed and playing on if it was, also when the old one's reads failed first.
@MainActor @Observable
final class MediaPreviewModel {
    /// This device can't play the file, or its reads failed. Stays until a version plays: a file still being written must
    /// not flicker.
    private(set) var isUnplayable = false
    @ObservationIgnored let player = AVPlayer()
    @ObservationIgnored private var shown: MediaFile?
    @ObservationIgnored private var loader: MediaAssetLoader?
    @ObservationIgnored private var statusWatch: NSKeyValueObservation?
    /// Where playback goes on, from the moment a file goes until another one is there at that time.
    @ObservationIgnored private var resume: Position?
    /// The file whose newer version is being asked for.
    @ObservationIgnored private var rereading: MediaFile?
    /// A read found another version than this file: read it again; whether another one came (then `show` gets it).
    @ObservationIgnored var onChanged: (MediaFile) async -> Bool = { _ in false }

    private struct Position {
        let seconds: Double
        var playing: Bool
    }

    /// Loads `reader`'s file unless it is the one shown.
    func show(_ reader: MediaFileReader, name: String) async {
        guard reader.file != shown else { return }
        unload()
        shown = reader.file
        let loader = MediaAssetLoader(reader: reader, name: name) { [weak self] in self?.readFailed(of: reader.file) }
        self.loader = loader
        let asset = loader.asset()
        let loaded = try? await asset.load(.isPlayable, .duration)
        // Another file, or `stop`, came meanwhile.
        guard self.loader === loader else { return }
        // A cancelled load says nothing about the file: the next `show` loads it.
        guard !Task.isCancelled else {
            unload()
            shown = nil
            return
        }
        guard let (playable, duration) = loaded, playable else { return failed(reader.file) }
        #if os(iOS)
        // Sound with the ring switch on silent, like any video app; other apps' audio stops only once this plays.
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        #endif
        let item = AVPlayerItem(asset: asset)
        statusWatch = item.observe(\.status) { [weak self] item, _ in
            guard item.status == .failed else { return }
            Task { @MainActor in
                guard let self, item === self.player.currentItem else { return }
                self.failed(reader.file)
            }
        }
        isUnplayable = false
        player.replaceCurrentItem(with: item)
        let kept = FilePreviewPresentation.keptTime(resume?.seconds ?? 0, duration: duration.seconds)
        if kept > 0 { await player.seek(to: CMTime(seconds: kept, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) }
        guard self.loader === loader else { return }
        if resume?.playing == true { player.play() }
        resume = nil
    }

    /// Loads the file again (Retry).
    func retry(_ reader: MediaFileReader, name: String) async {
        shown = nil
        await show(reader, name: name)
    }

    /// The player is covered: no sound without its controls.
    func pause() {
        player.pause()
        resume?.playing = false
    }

    /// The view went: silence, and nothing read any more.
    func stop() {
        unload()
        shown = nil
        resume = nil
    }

    private func readFailed(of file: MediaFile) {
        // While the asset still loads, `show` sees the failure itself.
        guard file == shown, player.currentItem != nil else { return }
        failed(file)
    }

    /// A changed file is asked again and keeps its last picture until the new version comes; anything else, or no new
    /// version, can't play.
    private func failed(_ file: MediaFile) {
        guard loader?.sawChange == true else { return giveUp() }
        guard rereading != file else { return }
        rereading = file
        Task {
            let came = await onChanged(file)
            if rereading == file { rereading = nil }
            if !came, shown == file { giveUp() }
        }
    }

    private func giveUp() {
        isUnplayable = true
        unload()
    }

    /// Keeps where the item was, unless an earlier one's place is still waiting for its successor.
    private func unload() {
        if resume == nil, player.currentItem != nil {
            resume = Position(seconds: player.currentTime().seconds, playing: player.rate != 0)
        }
        player.pause()
        player.replaceCurrentItem(with: nil)
        statusWatch = nil
        loader?.stop()
        loader = nil
    }
}
