import SwiftUI

/// The app's one animation for showing, hiding and resizing things: interactive changes animate, and Reduce Motion
/// turns the animation off (the change still happens).
public enum Motion {
    public static func toggle(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : .snappy(duration: 0.25)
    }
}
