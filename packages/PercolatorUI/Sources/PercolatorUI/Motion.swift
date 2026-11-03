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

    // Drop feedback (tab drag overlay, #265): quick fades, and a steep ease-out slide between drop zones.

    /// A drop overlay appearing: 0.18 s ease-in-out.
    public static func dropAppear(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : .easeInOut(duration: 0.18)
    }

    /// A drop overlay moving to another zone: 0.16 s, curve (0.16, 1, 0.3, 1). Reduce Motion snaps.
    public static func dropSlide(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : .timingCurve(0.16, 1, 0.3, 1, duration: 0.16)
    }

    /// A drop overlay leaving: 0.14 s ease-out.
    public static func dropDisappear(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : .easeOut(duration: 0.14)
    }
}
