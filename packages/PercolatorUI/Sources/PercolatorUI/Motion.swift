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
}
