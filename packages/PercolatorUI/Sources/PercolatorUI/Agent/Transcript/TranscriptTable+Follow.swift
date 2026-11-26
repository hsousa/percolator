#if os(macOS)
import AppKit

/// The follow slide's frames (#233, `TranscriptHostCore+Follow`): a display link on the scroll view while it slides.
extension TranscriptTableCoordinator {
    @objc func followFrame(_ link: CADisplayLink) { core.stepFollow() }

    func stepFollow() { core.stepFollow() }
    func followIsLive() -> Bool { core.followIsLive() }
}
#endif
