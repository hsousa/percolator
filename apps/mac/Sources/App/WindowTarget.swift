import AppKit

/// Which existing window "bring a window forward" should use: the key one, else the main one, else any open window,
/// else a minimised one (which is deminiaturized). A closed window that is still around (`isVisible` false and not
/// minimised) and one that can't become main (Settings, panels) are skipped; nil means open a new window.
struct WindowCandidate: Equatable {
    var canBecomeMain: Bool
    var isKey: Bool
    var isMain: Bool
    var isVisible: Bool
    var isMiniaturized: Bool

    init(canBecomeMain: Bool = true, isKey: Bool = false, isMain: Bool = false, isVisible: Bool = true, isMiniaturized: Bool = false) {
        self.canBecomeMain = canBecomeMain
        self.isKey = isKey
        self.isMain = isMain
        self.isVisible = isVisible
        self.isMiniaturized = isMiniaturized
    }

    @MainActor
    init(_ window: NSWindow) {
        self.init(
            canBecomeMain: window.canBecomeMain, isKey: window.isKeyWindow, isMain: window.isMainWindow,
            isVisible: window.isVisible, isMiniaturized: window.isMiniaturized
        )
    }

    /// An open window: on screen or minimised to the Dock.
    var isOpen: Bool { isVisible || isMiniaturized }

    /// The index of the window to show, or nil when none qualifies.
    static func target(in candidates: [WindowCandidate]) -> Int? {
        let usable = candidates.indices.filter { candidates[$0].canBecomeMain && candidates[$0].isOpen }
        return usable.first { candidates[$0].isKey }
            ?? usable.first { candidates[$0].isMain }
            ?? usable.first { !candidates[$0].isMiniaturized }
            ?? usable.first
    }
}
