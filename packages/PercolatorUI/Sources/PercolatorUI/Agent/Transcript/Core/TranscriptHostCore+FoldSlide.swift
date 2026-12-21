import Foundation

/// A turn fold's change played by the viewport (`TranscriptFoldSlide`, #1508), and ended here.
extension TranscriptHostCore {
    /// How long past its duration a slide may go on before it is ended here.
    static let foldSlideGrace = Duration.milliseconds(250)

    /// A turn fold's change (#1508) is about to be made: the first item it moves and where the rows end, for the view to
    /// play it. Nil: not one, or under Reduce Motion.
    func beginFoldSlide(_ diff: TranscriptItemDiff) -> (item: Int, end: Double)? {
        guard isTogglingFold, !diff.isFullReplace, let viewport else { return nil }
        endFoldSlide()
        guard !reduceMotion, let item = [diff.inserted.first, diff.removed.first].compactMap({ $0 }).min() else { return nil }
        viewport.beginFoldSlide(top: viewport.top(ofItem: item))
        return (item, rowsEnd)
    }

    /// The change is made and its rows are in their places: the view plays it and ends it when its animation completes.
    /// With the display off that completion never comes (#1520), so the clock ends it too, a little later.
    func runFoldSlide(from slide: (item: Int, end: Double)) {
        guard let viewport else { return }
        let duration = Motion.toggleDuration(reduceMotion: reduceMotion)
        viewport.runFoldSlide(top: viewport.top(ofItem: slide.item), growth: rowsEnd - slide.end, duration: duration)
        foldSlideEnd = Task { [weak self, clock = foldSlideClock] in
            do { try await clock.sleep(for: .seconds(duration) + Self.foldSlideGrace) } catch { return }
            self?.endFoldSlide()
        }
    }

    /// Ends the slide under way, if any (a new one, a jump, a retarget, the host going away): its rows show again.
    func endFoldSlide() {
        foldSlideEnd?.cancel()
        foldSlideEnd = nil
        viewport?.endFoldSlide()
    }
}
