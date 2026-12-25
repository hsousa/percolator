import SwiftUI

/// The app's one animation for showing, hiding and resizing things: interactive changes animate, and Reduce Motion
/// turns the animation off (the change still happens).
public enum Motion {
    /// How long a toggle animates, for AppKit animations that go with it (`NSAnimationContext`).
    public static let toggleDuration = 0.25

    public static func toggle(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : .snappy(duration: toggleDuration)
    }

    /// `toggleDuration`, or 0 under Reduce Motion.
    public static func toggleDuration(reduceMotion: Bool) -> Double {
        reduceMotion ? 0 : toggleDuration
    }

    /// What fingers let go of comes to rest, going on at their speed: `velocity` in distances left to go per second
    /// (towards the rest > 0). Never past it. Reduce Motion: a short fade's time.
    public static func settle(velocity: Double, reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeOut(duration: 0.15)
            : .interpolatingSpring(Spring(duration: 0.3, bounce: 0), initialVelocity: max(0, min(18, velocity)))
    }

    // Drop feedback (tab drag overlay, #265): quick fades, and a steep ease-out slide between drop zones.

    /// A drop overlay appearing: 0.18 s ease-in-out.
    public static func dropAppear(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : .easeInOut(duration: 0.18)
    }

    /// A drop overlay moving to another zone: 0.16 s, curve (0.16, 1, 0.3, 1). Reduce Motion snaps.
    public static func dropSlide(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : .timingCurve(0.16, 1, 0.3, 1, duration: 0.16)
    }

    /// Text arriving animates (#233), unless Reduce Motion: a streamed chunk fades in, the pinned transcript slides to
    /// follow it, an auto-renamed title types in.
    public static func animatesText(reduceMotion: Bool, textMotion: Bool) -> Bool { textMotion && !reduceMotion }

    /// A drop overlay leaving: 0.14 s ease-out.
    public static func dropDisappear(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : .easeOut(duration: 0.14)
    }
}

public extension EnvironmentValues {
    /// Text arriving animates (`Motion.animatesText`, #233): on by default; the Mac app turns it off under
    /// `-UITesting` (UI tests never wait on a fade, a slide or a title typing in).
    @Entry var textMotion = true
    /// A pane divider is being dragged: views it resizes treat its steps as a live resize (the transcript rewraps the
    /// rows in view each step, the rest once it ends). Set by the host while the drag lasts.
    @Entry var panesResizing = false
}
